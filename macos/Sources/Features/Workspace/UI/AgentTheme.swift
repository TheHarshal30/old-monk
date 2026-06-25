#if os(macOS)
import SwiftUI

/// The opencode-inspired dark palette and shared metrics for the agent chat.
/// Colors mirror opencode's default `opencode` dark theme so the surface reads
/// like opencode rather than a generic chat UI.
enum AgentTheme {
    private static func c(_ hex: UInt32) -> Color {
        Color(.sRGB,
              red: Double((hex >> 16) & 0xFF) / 255,
              green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255,
              opacity: 1)
    }

    // Grayscale steps
    static let background = c(0x0A0A0A)
    static let backgroundPanel = c(0x141414)
    static let backgroundElement = c(0x1E1E1E)
    static let backgroundMenu = c(0x282828)
    static let borderSubtle = c(0x3C3C3C)
    static let border = c(0x484848)
    static let textMuted = c(0x808080)
    static let text = c(0xEEEEEE)

    // Brand / semantic
    static let primary = c(0xFAB283)   // warm peach — the signature accent / left rail
    static let accent = c(0x9D7CD8)    // purple — markdown headings
    static let secondary = c(0x5C9CF5) // blue
    static let error = c(0xE06C75)
    static let warning = c(0xF5A742)
    static let success = c(0x7FD88F)
    static let info = c(0x56B6C2)

    // Diff
    static let diffAddedBg = c(0x20303B)
    static let diffAddedSign = c(0xB8DB87)
    static let diffRemovedBg = c(0x37222C)
    static let diffRemovedSign = c(0xE26A75)
    static let diffLineNumber = c(0x8F8F8F)

    /// Monospace body font used throughout the transcript.
    static func mono(_ size: CGFloat = 12, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}
#endif
