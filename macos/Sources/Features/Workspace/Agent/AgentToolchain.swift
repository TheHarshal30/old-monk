#if os(macOS)
import Foundation

/// Resolves the external tools the Claude chat sidecar needs: the `node`
/// runtime, the system `claude` binary, and the bundled sidecar script. A GUI
/// app launched from Finder does not inherit the user's shell `PATH`, so we
/// resolve via a login shell (cached) and fall back to common install paths.
@MainActor
enum AgentToolchain {
    struct Launch {
        let node: URL
        let claude: URL
        let sidecar: URL
        let environment: [String: String]
    }

    enum ToolchainError: LocalizedError {
        case nodeNotFound
        case claudeNotFound
        case sidecarNotFound

        var errorDescription: String? {
            switch self {
            case .nodeNotFound:
                return "Couldn't find `node`. Install Node.js, or set its path in the WorkspaceNodePath default."
            case .claudeNotFound:
                return "Couldn't find the `claude` CLI. Install Claude Code (and log in), or set WorkspaceClaudePath."
            case .sidecarNotFound:
                return "The agent sidecar wasn't found in the app bundle. See macos/Resources/agent-sidecar/README.md."
            }
        }
    }

    private static var cachedNode: URL?
    private static var cachedClaude: URL?

    /// Resolve everything needed to spawn the sidecar, or throw a descriptive error.
    static func resolve() throws -> Launch {
        guard let node = nodeURL() else { throw ToolchainError.nodeNotFound }
        guard let claude = claudeURL() else { throw ToolchainError.claudeNotFound }
        guard let sidecar = sidecarURL() else { throw ToolchainError.sidecarNotFound }
        return Launch(node: node, claude: claude, sidecar: sidecar, environment: environment(nodeDir: node.deletingLastPathComponent()))
    }

    // MARK: - Resolution

    static func nodeURL() -> URL? {
        if let cachedNode { return cachedNode }
        let url = resolveBinary(
            name: "node",
            override: UserDefaults.standard.string(forKey: "WorkspaceNodePath"),
            commonPaths: [
                "/opt/homebrew/bin/node",
                "/usr/local/bin/node",
                "\(NSHomeDirectory())/.volta/bin/node",
                "\(NSHomeDirectory())/Library/pnpm/bin/node",
                "\(NSHomeDirectory())/.local/bin/node",
            ])
        cachedNode = url
        return url
    }

    static func claudeURL() -> URL? {
        if let cachedClaude { return cachedClaude }
        let url = resolveBinary(
            name: "claude",
            override: UserDefaults.standard.string(forKey: "WorkspaceClaudePath"),
            commonPaths: [
                "/opt/homebrew/bin/claude",
                "/usr/local/bin/claude",
                "\(NSHomeDirectory())/.local/bin/claude",
                "\(NSHomeDirectory())/.claude/local/claude",
            ])
        cachedClaude = url
        return url
    }

    /// The sidecar entry script: bundled into the app first, then a dev override.
    static func sidecarURL() -> URL? {
        if let url = Bundle.main.url(forResource: "agent-sidecar", withExtension: "mjs", subdirectory: "agent-sidecar"),
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        if let url = Bundle.main.url(forResource: "agent-sidecar", withExtension: "mjs"),
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        if let dev = ProcessInfo.processInfo.environment["WORKSPACE_SIDECAR_PATH"],
           FileManager.default.fileExists(atPath: dev) {
            return URL(fileURLWithPath: dev)
        }
        return nil
    }

    // MARK: - Helpers

    private static func resolveBinary(name: String, override: String?, commonPaths: [String]) -> URL? {
        let fm = FileManager.default
        if let override, fm.isExecutableFile(atPath: override) {
            return URL(fileURLWithPath: override)
        }
        if let viaShell = loginShellPath(of: name), fm.isExecutableFile(atPath: viaShell) {
            return URL(fileURLWithPath: viaShell)
        }
        for path in commonPaths where fm.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    /// `zsh -lc 'command -v <name>'` — resolves through the user's login PATH.
    private static func loginShellPath(of name: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "command -v \(name)"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        let s = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (s?.isEmpty == false) ? s : nil
    }

    /// Child-process environment: inherit ours (so ANTHROPIC_API_KEY and the
    /// user's claude login flow through) and ensure `node`'s dir plus common
    /// bins are on PATH for any tools the agent shells out to.
    private static func environment(nodeDir: URL) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let extra = [
            nodeDir.path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "\(NSHomeDirectory())/.local/bin",
        ]
        let existing = env["PATH"].map { $0.split(separator: ":").map(String.init) } ?? []
        var seen = Set<String>()
        let merged = (extra + existing).filter { seen.insert($0).inserted }
        env["PATH"] = merged.joined(separator: ":")
        // Opt-in sidecar debug log: set WorkspaceSidecarLog (a file path) to enable.
        if let logPath = UserDefaults.standard.string(forKey: "WorkspaceSidecarLog") {
            env["WORKSPACE_SIDECAR_LOG"] = logPath
        }
        return env
    }
}
#endif
