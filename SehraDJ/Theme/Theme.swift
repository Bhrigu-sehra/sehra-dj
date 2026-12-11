import SwiftUI

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }
}

enum ThemeKind: String, CaseIterable, Identifiable {
    case darkBlue, whiteLavender, aurora, dusk, midnight

    var id: String { rawValue }

    var label: String {
        switch self {
        case .darkBlue: return "Dark and Blue"
        case .whiteLavender: return "White and Lavender"
        case .aurora: return "Gradient: Aurora"
        case .dusk: return "Gradient: Dusk"
        case .midnight: return "Gradient: Midnight"
        }
    }
}

/// One set of colours drives every screen, so adding a theme later is cheap.
struct Theme {
    let kind: ThemeKind
    let backgroundColors: [Color]
    let card: Color
    let cardStrong: Color
    let text: Color
    let subtext: Color
    let accent: Color
    let onAccent: Color
    let line: Color
    let isDark: Bool

    var background: LinearGradient {
        LinearGradient(colors: backgroundColors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var colorScheme: ColorScheme { isDark ? .dark : .light }

    static func make(_ kind: ThemeKind) -> Theme {
        let glassCard = Color.white.opacity(0.13)
        let glassStrong = Color(hex: 0x0F1230, alpha: 0.55)
        switch kind {
        case .darkBlue:
            return Theme(kind: kind, backgroundColors: [Color(hex: 0x0A0F1E), Color(hex: 0x0A0F1E)],
                         card: Color(hex: 0x16203A), cardStrong: Color(hex: 0x1C2747),
                         text: Color(hex: 0xEEF2FF), subtext: Color(hex: 0xA3AED0),
                         accent: Color(hex: 0x4D8DFF), onAccent: Color(hex: 0x06101F),
                         line: Color.white.opacity(0.12), isDark: true)
        case .whiteLavender:
            return Theme(kind: kind, backgroundColors: [Color.white, Color.white],
                         card: Color(hex: 0xF1EBFD), cardStrong: Color(hex: 0xE6DCFB),
                         text: Color(hex: 0x1C1530), subtext: Color(hex: 0x5F5675),
                         accent: Color(hex: 0x7C3AED), onAccent: .white,
                         line: Color(hex: 0x1C1530, alpha: 0.12), isDark: false)
        case .aurora:
            return Theme(kind: kind, backgroundColors: [Color(hex: 0x2B0F63), Color(hex: 0x1D3A8F), Color(hex: 0x0E7C74)],
                         card: glassCard, cardStrong: glassStrong,
                         text: .white, subtext: Color.white.opacity(0.8),
                         accent: Color(hex: 0x7AF2DE), onAccent: Color(hex: 0x0B1026),
                         line: Color.white.opacity(0.2), isDark: true)
        case .dusk:
            return Theme(kind: kind, backgroundColors: [Color(hex: 0x2E0A5E), Color(hex: 0x7A1E6C), Color(hex: 0xC9513A)],
                         card: glassCard, cardStrong: glassStrong,
                         text: .white, subtext: Color.white.opacity(0.8),
                         accent: Color(hex: 0xFFC98A), onAccent: Color(hex: 0x0B1026),
                         line: Color.white.opacity(0.2), isDark: true)
        case .midnight:
            return Theme(kind: kind, backgroundColors: [Color(hex: 0x070B24), Color(hex: 0x1B2F86), Color(hex: 0x178FB0)],
                         card: glassCard, cardStrong: glassStrong,
                         text: .white, subtext: Color.white.opacity(0.8),
                         accent: Color(hex: 0x8BE6FF), onAccent: Color(hex: 0x0B1026),
                         line: Color.white.opacity(0.2), isDark: true)
        }
    }
}

private struct ThemeKey: EnvironmentKey {
    static let defaultValue = Theme.make(.aurora)
}

extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

/// Paints the theme background behind a screen.
struct ThemedBackground: ViewModifier {
    @Environment(\.theme) private var theme
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(theme.background.ignoresSafeArea())
    }
}

extension View {
    func themedBackground() -> some View { modifier(ThemedBackground()) }
}

func formatTime(_ t: TimeInterval) -> String {
    guard t.isFinite, t >= 0 else { return "0:00" }
    let s = Int(t.rounded(.down))
    return String(format: "%d:%02d", s / 60, s % 60)
}
