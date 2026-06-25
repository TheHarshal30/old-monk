#if os(macOS)
import SwiftUI

/// opencode-style tool rendering. Compact tools are a single glyph-prefixed line
/// (`$ command`, `→ Read path`, `← Edit path`) that dims to muted gray once
/// complete. Output-heavy tools (diffs, todos, multi-line output) render as a
/// left-rail panel with a `# title` and a collapsible body.
struct ToolCallView: View {
    @ObservedObject var call: ToolCall

    private var isBlock: Bool {
        call.fileDiff != nil || call.todos != nil || resultLineCount > 1
    }
    private var resultLineCount: Int {
        guard let r = call.resultText, !r.isEmpty else { return 0 }
        return r.components(separatedBy: "\n").count
    }

    var body: some View {
        if isBlock { BlockToolView(call: call) } else { inline }
    }

    // MARK: - Inline

    private var inline: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(call.glyph).foregroundStyle(lineColor)
                Text(call.label)
                    .foregroundStyle(lineColor)
                    .strikethrough(call.status == .denied)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if call.status == .running || call.status == .awaitingApproval {
                    ProgressView().controlSize(.small).scaleEffect(0.6)
                }
            }
            .font(AgentTheme.mono(12))
            if let r = call.resultText, !r.isEmpty, let first = r.components(separatedBy: "\n").first {
                Text("↳ \(first)")
                    .font(AgentTheme.mono(11))
                    .foregroundStyle(call.isError ? AgentTheme.error : AgentTheme.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.leading, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var lineColor: Color {
        switch call.status {
        case .awaitingApproval: return AgentTheme.warning
        case .running: return AgentTheme.text
        case .denied: return AgentTheme.textMuted
        case .failed: return AgentTheme.error
        case .done: return AgentTheme.textMuted
        }
    }
}

// MARK: - Block tool (panel with title + body)

private struct BlockToolView: View {
    @ObservedObject var call: ToolCall
    @State private var expanded = false

    private let outputLimit = 10

    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(AgentTheme.borderSubtle).frame(width: 2)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(call.glyph).foregroundStyle(call.status == .failed ? AgentTheme.error : AgentTheme.textMuted)
                    Text(call.label).foregroundStyle(AgentTheme.textMuted).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if call.status == .running || call.status == .awaitingApproval {
                        ProgressView().controlSize(.small).scaleEffect(0.6)
                    }
                }
                .font(AgentTheme.mono(12))

                if let diff = call.fileDiff {
                    DiffView(diff: diff)
                } else if let todos = call.todos {
                    TodoListView(items: todos)
                } else if let result = call.resultText, !result.isEmpty {
                    output(result)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AgentTheme.backgroundPanel)
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    @ViewBuilder
    private func output(_ result: String) -> some View {
        let lines = result.components(separatedBy: "\n")
        let truncated = !expanded && lines.count > outputLimit
        let shown = truncated ? Array(lines.prefix(outputLimit)) : lines
        VStack(alignment: .leading, spacing: 3) {
            Text(shown.joined(separator: "\n"))
                .font(AgentTheme.mono(11))
                .foregroundStyle(call.isError ? AgentTheme.error : AgentTheme.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if lines.count > outputLimit {
                Button(expanded ? "Click to collapse" : "Click to expand") {
                    withAnimation { expanded.toggle() }
                }
                .buttonStyle(.plain)
                .font(AgentTheme.mono(10))
                .foregroundStyle(AgentTheme.textMuted)
            }
        }
    }
}

// MARK: - Diff (line-numbered, opencode colors)

/// A unified diff for `Edit`/`Write`. Removed lines tint red, added lines green,
/// with a line-number gutter — matching opencode's diff renderer.
struct DiffView: View {
    let diff: FileDiff
    @State private var expanded = false

    private let maxLines = 60

    private struct Row: Identifiable {
        let id = UUID()
        let number: String
        let sign: String
        let kind: Kind
        let text: String
        enum Kind { case add, remove, context }
    }

    var body: some View {
        let rows = buildRows()
        let shown = expanded ? rows : Array(rows.prefix(maxLines))
        VStack(alignment: .leading, spacing: 0) {
            ForEach(shown) { row in line(row) }
            if rows.count > maxLines {
                Button(expanded ? "Click to collapse" : "… \(rows.count - maxLines) more lines") {
                    withAnimation { expanded.toggle() }
                }
                .buttonStyle(.plain)
                .font(AgentTheme.mono(10))
                .foregroundStyle(AgentTheme.textMuted)
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }

    private func buildRows() -> [Row] {
        var rows: [Row] = []
        if let old = diff.oldText {
            for l in old.components(separatedBy: "\n") {
                rows.append(Row(number: "", sign: "-", kind: .remove, text: l))
            }
        }
        for (i, l) in diff.newText.components(separatedBy: "\n").enumerated() {
            rows.append(Row(number: "\(i + 1)", sign: "+", kind: .add, text: l))
        }
        return rows
    }

    private func line(_ row: Row) -> some View {
        HStack(spacing: 0) {
            Text(row.number)
                .frame(width: 32, alignment: .trailing)
                .foregroundStyle(AgentTheme.diffLineNumber)
            Text(row.sign)
                .frame(width: 14, alignment: .center)
                .foregroundStyle(signColor(row.kind))
            Text(row.text.isEmpty ? " " : row.text)
                .foregroundStyle(AgentTheme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(AgentTheme.mono(11))
        .padding(.vertical, 0.5)
        .background(bg(row.kind))
    }

    private func signColor(_ kind: Row.Kind) -> Color {
        switch kind {
        case .add: return AgentTheme.diffAddedSign
        case .remove: return AgentTheme.diffRemovedSign
        case .context: return AgentTheme.textMuted
        }
    }

    private func bg(_ kind: Row.Kind) -> Color {
        switch kind {
        case .add: return AgentTheme.diffAddedBg
        case .remove: return AgentTheme.diffRemovedBg
        case .context: return .clear
        }
    }
}

// MARK: - Todos

struct TodoListView: View {
    let items: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Text(item)
                    .font(AgentTheme.mono(12))
                    .foregroundStyle(color(for: item))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func color(for item: String) -> Color {
        if item.hasPrefix("→") { return AgentTheme.warning }   // in progress
        if item.hasPrefix("✓") { return AgentTheme.textMuted } // done
        return AgentTheme.text
    }
}
#endif
