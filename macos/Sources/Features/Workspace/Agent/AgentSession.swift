#if os(macOS)
import Foundation
import Combine

/// Drives one Claude Code chat session by spawning the Node sidecar
/// (`agent-sidecar.mjs`) and exchanging NDJSON over its stdin/stdout. Decodes
/// the sidecar's events into an observable `transcript` that `AgentChatView`
/// renders, and surfaces tool-approval prompts via `pendingPermission`.
@MainActor
final class AgentSession: ObservableObject {
    /// The workspace session id (NOT Claude's session id).
    let sessionID: UUID

    @Published private(set) var transcript: [TranscriptItem] = []
    @Published private(set) var status: AgentStatus = .launching
    @Published var pendingPermission: ToolPermissionRequest?
    @Published private(set) var lastCost: Double?
    @Published private(set) var lastDurationMs: Int?
    @Published private(set) var model: String?

    /// Claude's resumable session id, learned from the `ready`/`result` events.
    private(set) var claudeSessionID: String?

    /// The working directory the agent runs in (for the footer).
    private(set) var workingDirectory: String = ""

    /// Called when Claude's session id is first known, so it can be persisted
    /// for `--resume` after relaunch.
    private let onClaudeSessionID: (String) -> Void

    private var process: Process?
    private var stdin: FileHandle?
    private var reader: NDJSONReader?
    private var stderrTail = ""

    /// The currently-open streamed assistant block, if any.
    private var currentAssistant: AssistantMessage?

    init(sessionID: UUID, onClaudeSessionID: @escaping (String) -> Void) {
        self.sessionID = sessionID
        self.onClaudeSessionID = onClaudeSessionID
    }

    var isLive: Bool { process != nil }

    // MARK: - Lifecycle

    /// Spawn the sidecar. `resume` is Claude's session id to continue a prior
    /// conversation; `nil` starts fresh.
    func start(cwd: String, resume: String?) {
        guard process == nil else { return }
        workingDirectory = cwd
        status = .launching
        do {
            let launch = try AgentToolchain.resolve()

            let p = Process()
            p.executableURL = launch.node
            var args = [launch.sidecar.path, "--cwd", cwd, "--claude", launch.claude.path]
            if let resume { args += ["--resume", resume] }
            p.arguments = args
            p.environment = launch.environment
            if FileManager.default.fileExists(atPath: cwd) {
                p.currentDirectoryURL = URL(fileURLWithPath: cwd)
            }

            let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
            p.standardInput = inPipe
            p.standardOutput = outPipe
            p.standardError = errPipe
            p.terminationHandler = { [weak self] _ in
                DispatchQueue.main.async { self?.handleTermination() }
            }

            stdin = inPipe.fileHandleForWriting
            reader = NDJSONReader(
                handle: outPipe.fileHandleForReading,
                onLine: { [weak self] line in self?.handleLine(line) })

            errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
                let d = h.availableData
                guard !d.isEmpty, let s = String(data: d, encoding: .utf8) else { return }
                DispatchQueue.main.async { self?.appendStderr(s) }
            }

            try p.run()
            process = p
            status = .idle
        } catch {
            status = .error(error.localizedDescription)
            appendNotice(error.localizedDescription, kind: .error)
        }
    }

    /// Stop the session's process. Idempotent.
    func terminate() {
        reader?.invalidate()
        reader = nil
        try? stdin?.close()
        stdin = nil
        if let p = process {
            p.terminationHandler = nil
            p.terminate()
        }
        process = nil
        pendingPermission = nil
        status = .exited
    }

    // MARK: - User actions

    /// Send a user turn.
    func send(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, process != nil else { return }
        transcript.append(.user(id: UUID(), text: trimmed))
        currentAssistant = nil
        status = .thinking
        writeLine(["type": "user", "text": trimmed])
    }

    /// Answer an open tool-approval prompt.
    func respond(to request: ToolPermissionRequest, allow: Bool, remember: Bool = false) {
        var obj: [String: Any] = [
            "type": "permission_response",
            "id": request.id,
            "decision": allow ? "allow" : "deny",
        ]
        if allow && remember { obj["remember"] = true }
        if !allow { obj["message"] = "Denied by user" }
        writeLine(obj)

        if let tc = toolCall(forPermission: request.id) {
            tc.status = allow ? .running : .denied
            tc.permissionID = nil
        }
        pendingPermission = nil
        status = .thinking
    }

    /// Interrupt the current turn (the agent stops and a result is emitted).
    func interrupt() {
        guard process != nil else { return }
        writeLine(["type": "interrupt"])
    }

    // MARK: - Event handling

    private func handleLine(_ line: String) {
        guard let data = line.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data),
              let obj = value.objectValue,
              let type = obj["type"]?.stringValue else { return }

        switch type {
        case "ready":
            if let sid = obj["session_id"]?.stringValue { rememberClaudeSession(sid) }
            if let m = obj["model"]?.stringValue { model = m }

        case "assistant":
            let text = obj["text"]?.stringValue ?? ""
            if !text.isEmpty { appendAssistantText(text) }

        case "assistant_delta":
            if let t = obj["text"]?.stringValue { appendAssistantDelta(t) }

        case "tool_use":
            let id = obj["id"]?.stringValue ?? UUID().uuidString
            let name = obj["name"]?.stringValue ?? "tool"
            let input = obj["input"]?.objectValue ?? [:]
            currentAssistant = nil
            transcript.append(.tool(ToolCall(id: id, name: name, input: input, status: .running)))

        case "permission_request":
            let req = ToolPermissionRequest(
                id: obj["id"]?.stringValue ?? "",
                tool: obj["tool"]?.stringValue ?? "tool",
                input: obj["input"]?.objectValue ?? [:],
                canRemember: !(obj["suggestions"]?.arrayValue?.isEmpty ?? true))
            if let tc = matchToolCall(tool: req.tool, input: req.input) {
                tc.permissionID = req.id
                tc.status = .awaitingApproval
            }
            pendingPermission = req
            status = .awaitingApproval

        case "tool_result":
            if let tid = obj["tool_use_id"]?.stringValue, let tc = toolCall(id: tid) {
                tc.resultText = obj["content"]?.stringValue ?? ""
                tc.isError = obj["is_error"]?.boolValue ?? false
                tc.status = tc.isError ? .failed : .done
            }

        case "result":
            lastCost = obj["cost_usd"]?.doubleValue
            lastDurationMs = obj["duration_ms"]?.doubleValue.map(Int.init)
            if let sid = obj["session_id"]?.stringValue { rememberClaudeSession(sid) }
            currentAssistant = nil
            if case .error = status {} else { status = .idle }

        case "error":
            let msg = obj["message"]?.stringValue ?? "Unknown error"
            appendNotice(msg, kind: .error)
            status = .error(msg)

        case "exit":
            break // the process terminationHandler finalizes state

        default:
            break
        }
    }

    private func handleTermination() {
        reader?.invalidate()
        reader = nil
        process = nil
        pendingPermission = nil
        if case .error = status { return }
        // A clean exit with no result is unusual; surface the stderr tail.
        if status == .thinking || status == .launching, !stderrTail.isEmpty {
            appendNotice("The agent process exited unexpectedly.\n\(stderrTail)", kind: .error)
            status = .error("Process exited")
        } else {
            status = .exited
        }
    }

    // MARK: - Transcript mutation

    private func appendAssistantText(_ text: String) {
        if let cur = currentAssistant {
            cur.text = text // finalize a streamed block
            currentAssistant = nil
        } else {
            transcript.append(.assistant(AssistantMessage(text: text)))
        }
    }

    private func appendAssistantDelta(_ delta: String) {
        if let cur = currentAssistant {
            cur.text += delta
        } else {
            let m = AssistantMessage(text: delta)
            currentAssistant = m
            transcript.append(.assistant(m))
        }
    }

    private func appendNotice(_ text: String, kind: NoticeKind) {
        transcript.append(.notice(id: UUID(), text: text, kind: kind))
    }

    private func rememberClaudeSession(_ sid: String) {
        guard claudeSessionID != sid else { return }
        claudeSessionID = sid
        onClaudeSessionID(sid)
    }

    private func appendStderr(_ s: String) {
        stderrTail += s
        if stderrTail.count > 8000 { stderrTail = String(stderrTail.suffix(8000)) }
    }

    // MARK: - Lookups

    private func toolCall(id: String) -> ToolCall? {
        for item in transcript.reversed() {
            if case .tool(let t) = item, t.id == id { return t }
        }
        return nil
    }

    private func toolCall(forPermission pid: String) -> ToolCall? {
        for item in transcript.reversed() {
            if case .tool(let t) = item, t.permissionID == pid { return t }
        }
        return nil
    }

    /// The most recent unresolved tool call to attach an approval prompt to.
    /// Prefers an exact input match, then the latest running call of that name.
    private func matchToolCall(tool: String, input: [String: JSONValue]) -> ToolCall? {
        var fallback: ToolCall?
        for item in transcript.reversed() {
            guard case .tool(let t) = item, t.name == tool, t.status == .running, t.permissionID == nil else { continue }
            if t.input == input { return t }
            if fallback == nil { fallback = t }
        }
        return fallback
    }

    // MARK: - I/O

    private func writeLine(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              var line = String(data: data, encoding: .utf8) else { return }
        line += "\n"
        guard let out = line.data(using: .utf8) else { return }
        try? stdin?.write(contentsOf: out)
    }
}

// MARK: - NDJSON stdout reader

/// Reads a pipe and invokes `onLine` (on the main queue) for each complete
/// newline-delimited line. Buffering happens on the handle's serial read queue.
private final class NDJSONReader {
    private let handle: FileHandle
    private var buffer = Data()
    private let onLine: (String) -> Void

    init(handle: FileHandle, onLine: @escaping (String) -> Void) {
        self.handle = handle
        self.onLine = onLine
        handle.readabilityHandler = { [weak self] h in
            guard let self else { return }
            let data = h.availableData
            if data.isEmpty {
                h.readabilityHandler = nil
                return
            }
            self.buffer.append(data)
            self.drain()
        }
    }

    private func drain() {
        let newline = UInt8(0x0A)
        while let idx = buffer.firstIndex(of: newline) {
            let lineData = buffer.subdata(in: buffer.startIndex..<idx)
            buffer.removeSubrange(buffer.startIndex...idx)
            guard let line = String(data: lineData, encoding: .utf8) else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            DispatchQueue.main.async { self.onLine(trimmed) }
        }
    }

    func invalidate() {
        handle.readabilityHandler = nil
    }
}
#endif
