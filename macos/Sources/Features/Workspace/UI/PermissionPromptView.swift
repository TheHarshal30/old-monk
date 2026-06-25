#if os(macOS)
import SwiftUI

/// opencode-style approval prompt, pinned above the composer. A warning-tinted
/// left-rail panel showing the tool and what it will do (a command or a diff),
/// with allow / deny actions.
struct PermissionPromptView: View {
    let request: ToolPermissionRequest
    /// `Bool` is the "remember for this session" flag.
    let onApprove: (Bool) -> Void
    let onDeny: () -> Void

    @State private var remember = false

    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(AgentTheme.warning).frame(width: 2)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("△").foregroundStyle(AgentTheme.warning)
                    Text("Allow \(request.tool)?")
                        .foregroundStyle(AgentTheme.text)
                    Spacer()
                }
                .font(AgentTheme.mono(13, weight: .bold))

                detail

                HStack(spacing: 12) {
                    if request.canRemember {
                        Toggle("Don't ask again this session", isOn: $remember)
                            .toggleStyle(.checkbox)
                            .font(AgentTheme.mono(11))
                            .foregroundStyle(AgentTheme.textMuted)
                            .tint(AgentTheme.primary)
                    }
                    Spacer()
                    Button("Deny") { onDeny() }
                        .keyboardShortcut(.cancelAction)
                        .tint(AgentTheme.textMuted)
                    Button("Allow") { onApprove(remember) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .tint(AgentTheme.primary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AgentTheme.backgroundPanel)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var detail: some View {
        if let diff = request.fileDiff {
            DiffView(diff: diff)
        } else if let cmd = request.commandText {
            codeBlock(cmd)
        } else if !request.summary.isEmpty {
            codeBlock(request.summary)
        }
    }

    private func codeBlock(_ text: String) -> some View {
        Text(text)
            .font(AgentTheme.mono(12))
            .foregroundStyle(AgentTheme.success)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(AgentTheme.backgroundElement)
            .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}
#endif
