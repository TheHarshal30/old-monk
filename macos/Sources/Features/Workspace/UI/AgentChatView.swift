#if os(macOS)
import SwiftUI

/// An opencode-style transcript for a Claude Code session: a flat, full-width,
/// left-aligned log (no chat bubbles). User turns get a colored left rail over a
/// panel tint; assistant prose is indented monospace markdown; tool calls are
/// glyph-prefixed lines that dim once complete. A left-rail composer and a slim
/// footer sit pinned at the bottom.
struct AgentChatView: View {
    @ObservedObject var session: AgentSession
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 0) {
            transcript
            composer
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AgentTheme.background)
    }

    // MARK: - Transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if session.transcript.isEmpty { emptyState }
                    ForEach(session.transcript) { item in
                        row(for: item)
                    }
                    if session.status == .thinking { workingIndicator }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: session.transcript.count) { _ in
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: session.status) { _ in proxy.scrollTo("bottom", anchor: .bottom) }
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
        }
        // Claim all remaining vertical space so the composer + footer stay
        // pinned to the bottom even when the transcript is short.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func row(for item: TranscriptItem) -> some View {
        switch item {
        case .user(_, let text):
            UserMessageView(text: text)
        case .assistant(let message):
            AssistantMessageView(message: message)
        case .tool(let call):
            VStack(alignment: .leading, spacing: 6) {
                ToolCallView(call: call)
                if call.status == .awaitingApproval, let req = session.pendingPermission {
                    InlineApprovalView(
                        canRemember: req.canRemember,
                        onAllow: { remember in session.respond(to: req, allow: true, remember: remember) },
                        onDeny: { session.respond(to: req, allow: false) })
                }
            }
        case .notice(_, let text, let kind):
            NoticeView(text: text, kind: kind)
        }
    }

    private var emptyState: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkle").font(.system(size: 12)).foregroundStyle(AgentTheme.textMuted)
            Text("Ask Claude anything about this project.")
                .font(AgentTheme.mono(12))
                .foregroundStyle(AgentTheme.textMuted)
        }
        .padding(.leading, 3)
        .padding(.vertical, 8)
    }

    private var workingIndicator: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).scaleEffect(0.7)
            Text("Working…").font(AgentTheme.mono(12)).foregroundStyle(AgentTheme.textMuted)
        }
        .padding(.leading, 3)
    }

    // MARK: - Composer

    private var composer: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(railColor)
                .frame(width: 2)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("Ask anything…", text: $draft, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(AgentTheme.mono(13))
                        .foregroundStyle(AgentTheme.text)
                        .tint(AgentTheme.primary)
                        .lineLimit(1...10)
                        .disabled(!canSend && !isThinking)
                        .onSubmit(send)
                    trailingControl
                }
                metadataRow
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AgentTheme.backgroundElement)
        }
        // Hug content height so the composer doesn't absorb the transcript's
        // flexible space (the rail Rectangle is otherwise greedy vertically).
        .fixedSize(horizontal: false, vertical: true)
    }

    private var metadataRow: some View {
        HStack(spacing: 0) {
            Text("Claude").foregroundStyle(AgentTheme.primary)
            if let model = session.model {
                Text(" · \(model)").foregroundStyle(AgentTheme.textMuted)
            }
            Spacer()
        }
        .font(AgentTheme.mono(10))
    }

    @ViewBuilder
    private var trailingControl: some View {
        if isThinking {
            Button(action: { session.interrupt() }) {
                Image(systemName: "stop.fill").font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundStyle(AgentTheme.warning)
            .help("Stop")
        } else {
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 18))
            }
            .buttonStyle(.plain)
            .foregroundStyle(canSend && !draft.trimmed.isEmpty ? AgentTheme.primary : AgentTheme.border)
            .disabled(!canSend || draft.trimmed.isEmpty)
        }
    }

    private var railColor: Color {
        switch session.status {
        case .awaitingApproval: return AgentTheme.warning
        case .error: return AgentTheme.error
        default: return AgentTheme.primary
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Text(footerDir)
                .font(AgentTheme.mono(10))
                .foregroundStyle(AgentTheme.textMuted)
                .lineLimit(1)
                .truncationMode(.head)
            Spacer()
            statusText
            if let cost = session.lastCost {
                Text("▣ \(costAndDuration(cost))")
                    .font(AgentTheme.mono(10))
                    .foregroundStyle(AgentTheme.textMuted)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(AgentTheme.background)
    }

    private var footerDir: String {
        let path = session.workingDirectory
        guard !path.isEmpty else { return "" }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    private func costAndDuration(_ cost: Double) -> String {
        var s = String(format: "$%.4f", cost)
        if let ms = session.lastDurationMs { s += String(format: " · %.1fs", Double(ms) / 1000) }
        return s
    }

    @ViewBuilder
    private var statusText: some View {
        switch session.status {
        case .launching:
            label("starting", AgentTheme.textMuted)
        case .idle:
            EmptyView()
        case .thinking:
            label("working", AgentTheme.primary)
        case .awaitingApproval:
            label("△ approval needed", AgentTheme.warning)
        case .exited:
            label("ended", AgentTheme.textMuted)
        case .error(let msg):
            label("error: \(msg)", AgentTheme.error)
        }
    }

    private func label(_ text: String, _ color: Color) -> some View {
        Text(text).font(AgentTheme.mono(10)).foregroundStyle(color).lineLimit(1)
    }

    // MARK: - Send

    private var isThinking: Bool { session.status == .thinking }
    private var canSend: Bool { session.isLive && session.status == .idle }

    private func send() {
        let text = draft
        guard canSend, !text.trimmed.isEmpty else { return }
        draft = ""
        session.send(text)
    }
}

// MARK: - User message (left rail + panel tint)

private struct UserMessageView: View {
    let text: String
    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(AgentTheme.primary).frame(width: 2)
            Text(text)
                .font(AgentTheme.mono(13))
                .foregroundStyle(AgentTheme.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(AgentTheme.backgroundPanel)
        }
    }
}

// MARK: - Assistant message (indented monospace markdown)

private struct AssistantMessageView: View {
    @ObservedObject var message: AssistantMessage
    var body: some View {
        AssistantMarkdown(text: message.text)
            .textSelection(.enabled)
            .padding(.leading, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Monospace, theme-colored markdown rendering reusing `MarkdownPreview.parse`.
struct AssistantMarkdown: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(MarkdownContent.parse(text).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func view(for block: MarkdownContent.Block) -> some View {
        switch block {
        case .heading(_, let content):
            Text(inline(content))
                .font(AgentTheme.mono(13, weight: .bold))
                .foregroundStyle(AgentTheme.accent)
        case .bullet(let content):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•").foregroundStyle(AgentTheme.primary)
                Text(inline(content)).foregroundStyle(AgentTheme.text)
            }
            .font(AgentTheme.mono(13))
        case .code(let content):
            Text(content)
                .font(AgentTheme.mono(12))
                .foregroundStyle(AgentTheme.success)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(AgentTheme.backgroundPanel)
                .clipShape(RoundedRectangle(cornerRadius: 4))
        case .paragraph(let content):
            Text(inline(content))
                .font(AgentTheme.mono(13))
                .foregroundStyle(AgentTheme.text)
        case .blank:
            EmptyView()
        }
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(
            markdown: s,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

// MARK: - Inline approval

/// Allow/Deny shown directly under the tool awaiting approval, where the user is
/// already looking — rather than pinned at the bottom of the window.
private struct InlineApprovalView: View {
    let canRemember: Bool
    let onAllow: (Bool) -> Void   // remember-for-session flag
    let onDeny: () -> Void
    @State private var remember = false

    var body: some View {
        HStack(spacing: 10) {
            Text("Run this?")
                .font(AgentTheme.mono(11))
                .foregroundStyle(AgentTheme.warning)
            Button("Allow") { onAllow(remember) }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .tint(AgentTheme.primary)
                .controlSize(.small)
            Button("Deny") { onDeny() }
                .keyboardShortcut(.cancelAction)
                .controlSize(.small)
            if canRemember {
                Toggle("don't ask again", isOn: $remember)
                    .toggleStyle(.checkbox)
                    .font(AgentTheme.mono(10))
                    .foregroundStyle(AgentTheme.textMuted)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 3)
        .padding(.vertical, 2)
    }
}

// MARK: - Notice

private struct NoticeView: View {
    let text: String
    let kind: NoticeKind
    var body: some View {
        Text(text)
            .font(AgentTheme.mono(12))
            .foregroundStyle(kind == .error ? AgentTheme.error : AgentTheme.textMuted)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 3)
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
#endif
