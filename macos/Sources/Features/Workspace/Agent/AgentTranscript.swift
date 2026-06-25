#if os(macOS)
import Foundation
import Combine

// MARK: - JSONValue

/// A minimal JSON value used to carry the agent's heterogeneous tool inputs
/// (and decode the sidecar's NDJSON events) without bespoke structs per shape.
enum JSONValue: Codable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? c.decode(Double.self) {
            self = .number(n)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([JSONValue].self) {
            self = .array(a)
        } else if let o = try? c.decode([String: JSONValue].self) {
            self = .object(o)
        } else {
            self = .null
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .null: try c.encodeNil()
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    // Convenience accessors.
    var stringValue: String? { if case .string(let s) = self { return s }; return nil }
    var doubleValue: Double? { if case .number(let n) = self { return n }; return nil }
    var boolValue: Bool? { if case .bool(let b) = self { return b }; return nil }
    var arrayValue: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    var objectValue: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
    var isEmpty: Bool {
        switch self {
        case .null: return true
        case .array(let a): return a.isEmpty
        case .object(let o): return o.isEmpty
        case .string(let s): return s.isEmpty
        default: return false
        }
    }

    subscript(key: String) -> JSONValue? { objectValue?[key] }

    /// A compact one-line display string for arbitrary values.
    var displayString: String {
        switch self {
        case .string(let s): return s
        case .number(let n): return n == n.rounded() ? String(Int(n)) : String(n)
        case .bool(let b): return b ? "true" : "false"
        case .null: return "null"
        case .array, .object:
            let data = (try? JSONEncoder().encode(self)) ?? Data()
            return String(data: data, encoding: .utf8) ?? ""
        }
    }
}

// MARK: - File diff

/// A file change derived from an `Edit`/`Write`/`MultiEdit` tool input, rendered
/// as a native diff in the chat.
struct FileDiff: Equatable {
    let path: String
    /// The prior text. `nil` for a brand-new file (`Write`).
    let oldText: String?
    let newText: String
}

// MARK: - Tool call

enum ToolStatus: Equatable {
    case running          // tool emitted, no approval needed (or not yet prompted)
    case awaitingApproval // a permission prompt is open for this call
    case denied           // user denied
    case done             // completed successfully
    case failed           // completed with an error result
}

/// One tool invocation by the agent. A reference type so the chat card can
/// observe in-place status/result updates as events arrive.
final class ToolCall: ObservableObject, Identifiable {
    let id: String                 // the tool_use id
    let name: String
    let input: [String: JSONValue]

    @Published var status: ToolStatus
    @Published var resultText: String?
    @Published var isError: Bool

    /// The sidecar permission id, set while an approval prompt is open.
    var permissionID: String?

    init(id: String, name: String, input: [String: JSONValue], status: ToolStatus = .running) {
        self.id = id
        self.name = name
        self.input = input
        self.status = status
        self.isError = false
    }

    /// A diff to render, for file-mutating tools.
    var fileDiff: FileDiff? {
        let path = input["file_path"]?.stringValue ?? input["path"]?.stringValue
        switch name {
        case "Write":
            guard let path, let content = input["content"]?.stringValue else { return nil }
            return FileDiff(path: path, oldText: nil, newText: content)
        case "Edit":
            guard let path,
                  let old = input["old_string"]?.stringValue,
                  let new = input["new_string"]?.stringValue else { return nil }
            return FileDiff(path: path, oldText: old, newText: new)
        default:
            return nil
        }
    }

    /// `TodoWrite` items, when present.
    var todos: [String]? {
        guard name == "TodoWrite", let items = input["todos"]?.arrayValue else { return nil }
        return items.map { item in
            let content = item["content"]?.stringValue ?? item.displayString
            let state = item["status"]?.stringValue
            switch state {
            case "completed": return "✓ \(content)"
            case "in_progress": return "→ \(content)"
            default: return "• \(content)"
            }
        }
    }

    /// A short, human-readable summary of what this call does.
    var summary: String {
        switch name {
        case "Bash": return input["command"]?.stringValue ?? ""
        case "Read", "Write", "Edit", "MultiEdit":
            return input["file_path"]?.stringValue ?? input["path"]?.stringValue ?? ""
        case "Glob", "Grep": return input["pattern"]?.stringValue ?? ""
        case "WebFetch": return input["url"]?.stringValue ?? ""
        case "Task": return input["description"]?.stringValue ?? ""
        case "TodoWrite": return "\(todos?.count ?? 0) items"
        default:
            // Fall back to the first scalar field.
            return input.first(where: { $0.value.stringValue != nil })?.value.stringValue ?? ""
        }
    }

    /// The opencode-style leading glyph for the tool's inline line.
    var glyph: String {
        switch name {
        case "Bash": return "$"
        case "Read": return "→"
        case "Write", "Edit", "MultiEdit": return "←"
        case "Glob", "Grep": return "✱"
        case "WebFetch": return "%"
        case "WebSearch": return "◈"
        case "Task": return "│"
        case "TodoWrite": return "⚙"
        default: return "⚙"
        }
    }

    /// The opencode-style one-line label, e.g. `Read path`, `$ command`,
    /// `Glob "pattern"`.
    var label: String {
        switch name {
        case "Bash":
            return summary
        case "Read", "Write", "Edit", "MultiEdit":
            return "\(name) \(summary)"
        case "Glob", "Grep":
            return "\(name) \"\(summary)\""
        case "WebFetch", "WebSearch":
            return "\(name) \(summary)"
        case "TodoWrite":
            return "Todos"
        case "Task":
            return summary.isEmpty ? "Task" : summary
        default:
            return summary.isEmpty ? name : "\(name) \(summary)"
        }
    }
}

// MARK: - Assistant message

/// A streamed assistant text block. A reference type so token deltas append in
/// place without rebuilding the whole transcript.
final class AssistantMessage: ObservableObject, Identifiable {
    let id = UUID()
    @Published var text: String
    init(text: String) { self.text = text }
}

// MARK: - Transcript item

enum NoticeKind { case info, error }

enum TranscriptItem: Identifiable {
    case user(id: UUID, text: String)
    case assistant(AssistantMessage)
    case tool(ToolCall)
    case notice(id: UUID, text: String, kind: NoticeKind)

    var id: String {
        switch self {
        case .user(let id, _): return "u-\(id)"
        case .assistant(let m): return "a-\(m.id)"
        case .tool(let t): return "t-\(t.id)"
        case .notice(let id, _, _): return "n-\(id)"
        }
    }
}

// MARK: - Permission request

/// An open tool-approval prompt awaiting the user's decision.
struct ToolPermissionRequest: Identifiable, Equatable {
    let id: String                 // sidecar permission id
    let tool: String
    let input: [String: JSONValue]
    /// Whether the SDK offered a persistable "remember" suggestion.
    let canRemember: Bool

    var fileDiff: FileDiff? {
        ToolCall(id: id, name: tool, input: input).fileDiff
    }
    var commandText: String? {
        tool == "Bash" ? input["command"]?.stringValue : nil
    }
    var summary: String {
        ToolCall(id: id, name: tool, input: input).summary
    }
}

// MARK: - Status

enum AgentStatus: Equatable {
    case launching
    case idle
    case thinking
    case awaitingApproval
    case exited
    case error(String)
}
#endif
