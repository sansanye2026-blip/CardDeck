import AppKit
import SwiftUI

/// Design tokens tailored for genuine Apple Liquid Glass (macOS 26+ `NSGlassEffectView`)
/// with clean fallback to `NSVisualEffectView` on macOS 14–25.
enum DeckChrome {
    static let appIcon = Bundle.main.url(forResource: "CardDeck", withExtension: "icns").flatMap(NSImage.init(contentsOf:))

    static let hairline = Color(nsColor: NSColor(name: nil) { look in
        look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.14)
            : NSColor.black.withAlphaComponent(0.10)
    })

    static let accent = Color(nsColor: NSColor(name: nil) { look in
        look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.48, green: 0.74, blue: 1.00, alpha: 1)
            : NSColor(srgbRed: 0.08, green: 0.44, blue: 0.96, alpha: 1)
    })

    static let subtleFill = Color(nsColor: NSColor(name: nil) { look in
        look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.10)
            : NSColor.black.withAlphaComponent(0.06)
    })

    static let activeFill = Color(nsColor: NSColor(name: nil) { look in
        look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.18)
            : NSColor.black.withAlphaComponent(0.10)
    })

    /// Refined solid dock surface (iOS 26 WeChat bottom-bar style: solid clean tray + Liquid Glass sliding modules).
    static let solidRailSurface = Color(nsColor: NSColor(name: nil) { look in
        look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.105, green: 0.112, blue: 0.132, alpha: 1.0)
            : NSColor(srgbRed: 0.955, green: 0.960, blue: 0.972, alpha: 1.0)
    })

    static let solidRailObsidian = Color(red: 0.082, green: 0.088, blue: 0.108)

    static let solidRailBorder = Color(nsColor: NSColor(name: nil) { look in
        look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.11)
            : NSColor.black.withAlphaComponent(0.08)
    })

    static let recessedWell = Color(nsColor: NSColor(name: nil) { look in
        look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.055)
            : NSColor.black.withAlphaComponent(0.045)
    })

    /// Clean solid card elevation inside unified solid surfaces (Settings / Drafts / Add Card).
    static let cardSurface = Color(nsColor: NSColor(name: nil) { look in
        look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.135, green: 0.142, blue: 0.160, alpha: 1.0)
            : NSColor(srgbRed: 1.000, green: 1.000, blue: 1.000, alpha: 0.96)
    })
}

/// Per-app 1:1 calibrated solid rail palette so CardDeck blends seamlessly with whichever AI app is active.
struct AppRailTheme: Equatable {
    let lightSurface: Color
    let darkSurface: Color
    let lightAccent: Color
    let darkAccent: Color
    /// Optional explicit polarity override (e.g., live-sampled app window in Dark mode under macOS Light mode,
    /// or built-in dark CLI terminal cards).
    var forcedDark: Bool? = nil

    static let `default` = AppRailTheme(
        lightSurface: Color(red: 0.961, green: 0.961, blue: 0.961), // #F5F5F5
        darkSurface: Color(red: 0.098, green: 0.102, blue: 0.118),  // #191A1E
        lightAccent: Color(red: 0.08, green: 0.44, blue: 0.96),
        darkAccent: Color(red: 0.48, green: 0.74, blue: 1.00)
    )

    func surface(isDark: Bool) -> Color { (forcedDark ?? isDark) ? darkSurface : lightSurface }
    func accent(isDark: Bool) -> Color { (forcedDark ?? isDark) ? darkAccent : lightAccent }

    static func resolve(for card: CardItem?, sampled: SampledAppSurface? = nil) -> AppRailTheme {
        let base = calibratedBase(for: card)
        if let sampled {
            return AppRailTheme(
                lightSurface: sampled.color,
                darkSurface: sampled.color,
                lightAccent: base.lightAccent,
                darkAccent: base.darkAccent,
                forcedDark: sampled.isDark
            )
        }
        return base
    }

    private static func calibratedBase(for card: CardItem?) -> AppRailTheme {
        guard let card else { return .default }
        let key = ((card.bundleIdentifier ?? "") + " " + card.name + " " + (card.command ?? "") + " " + (card.urlString ?? "")).lowercased()

        // Built-in CLI terminals adapt to macOS Light/Dark (`NSColor.textBackgroundColor`), so match both modes cleanly.
        if card.kind == .terminal {
            let accentLight: Color
            let accentDark: Color
            if key.contains("claude") {
                accentLight = Color(red: 0.851, green: 0.467, blue: 0.341)
                accentDark = Color(red: 0.922, green: 0.580, blue: 0.447)
            } else if key.contains("codex") || key.contains("openai") {
                accentLight = Color(red: 0.063, green: 0.639, blue: 0.498)
                accentDark = Color(red: 0.157, green: 0.788, blue: 0.569)
            } else if key.contains("gemini") {
                accentLight = Color(red: 0.306, green: 0.486, blue: 0.965)
                accentDark = Color(red: 0.529, green: 0.678, blue: 1.000)
            } else {
                accentLight = Color(red: 0.220, green: 0.486, blue: 0.965)
                accentDark = Color(red: 0.431, green: 0.678, blue: 1.000)
            }
            return AppRailTheme(
                lightSurface: Color(red: 0.961, green: 0.961, blue: 0.961), // #F5F5F5
                darkSurface: Color(red: 0.090, green: 0.090, blue: 0.114),  // #17171D
                lightAccent: accentLight,
                darkAccent: accentDark
            )
        }

        // Anthropic Claude — authentic warm alabaster (#F5F4EF) / warm espresso charcoal (#262624)
        if key.contains("claude") || key.contains("anthropic") {
            return AppRailTheme(
                lightSurface: Color(red: 0.961, green: 0.957, blue: 0.937), // #F5F4EF
                darkSurface: Color(red: 0.149, green: 0.149, blue: 0.141),  // #262624
                lightAccent: Color(red: 0.851, green: 0.467, blue: 0.341),  // #D97757
                darkAccent: Color(red: 0.922, green: 0.580, blue: 0.447)
            )
        }
        // Google Antigravity / Antigravity IDE — exact 1:1 sampled sidebar (#F5F5F5 light / #17171D dark)
        if key.contains("antigravity") {
            return AppRailTheme(
                lightSurface: Color(red: 0.961, green: 0.961, blue: 0.961), // #F5F5F5
                darkSurface: Color(red: 0.090, green: 0.090, blue: 0.114),  // #17171D
                lightAccent: Color(red: 0.220, green: 0.486, blue: 0.965),  // #387CF6
                darkAccent: Color(red: 0.431, green: 0.678, blue: 1.000)
            )
        }
        // OpenAI Codex / ChatGPT — exact OpenAI sidebar (#F9F9F9 light / #171717 dark)
        if key.contains("codex") || key.contains("chatgpt") || key.contains("openai") {
            return AppRailTheme(
                lightSurface: Color(red: 0.976, green: 0.976, blue: 0.976), // #F9F9F9
                darkSurface: Color(red: 0.090, green: 0.090, blue: 0.090),  // #171717
                lightAccent: Color(red: 0.063, green: 0.639, blue: 0.498),  // #10A37F
                darkAccent: Color(red: 0.157, green: 0.788, blue: 0.569)
            )
        }
        // MiniMax Code — clean matte neutral (#F6F6F7 light / #16171C dark)
        if key.contains("minimax") {
            return AppRailTheme(
                lightSurface: Color(red: 0.965, green: 0.965, blue: 0.969), // #F6F6F7
                darkSurface: Color(red: 0.086, green: 0.090, blue: 0.110),  // #16171C
                lightAccent: Color(red: 0.357, green: 0.361, blue: 0.902),  // #5B5CE6
                darkAccent: Color(red: 0.545, green: 0.557, blue: 1.000)
            )
        }
        // Google Gemini — exact Google Gemini sidebar (#F0F4F9 light / #1E1F20 dark)
        if key.contains("gemini") {
            return AppRailTheme(
                lightSurface: Color(red: 0.941, green: 0.957, blue: 0.976), // #F0F4F9
                darkSurface: Color(red: 0.118, green: 0.122, blue: 0.125),  // #1E1F20
                lightAccent: Color(red: 0.306, green: 0.486, blue: 0.965),  // #4E7CF6
                darkAccent: Color(red: 0.529, green: 0.678, blue: 1.000)
            )
        }
        // xAI Grok Bot — stark monochrome (#F7F7F7 light / #111113 dark)
        if key.contains("grok") || key.contains("anysphere.sand") {
            return AppRailTheme(
                lightSurface: Color(red: 0.969, green: 0.969, blue: 0.969), // #F7F7F7
                darkSurface: Color(red: 0.067, green: 0.067, blue: 0.075),  // #111113
                lightAccent: Color(red: 0.165, green: 0.176, blue: 0.204),  // #2A2D34
                darkAccent: Color(red: 0.878, green: 0.890, blue: 0.914)
            )
        }
        // Cherry Studio — clean neutral sidebar (#F6F6F6 light / #18181A dark)
        if key.contains("cherry") {
            return AppRailTheme(
                lightSurface: Color(red: 0.965, green: 0.965, blue: 0.965), // #F6F6F6
                darkSurface: Color(red: 0.094, green: 0.094, blue: 0.102),  // #18181A
                lightAccent: Color(red: 0.910, green: 0.365, blue: 0.408),  // #E85D68
                darkAccent: Color(red: 0.969, green: 0.478, blue: 0.514)
            )
        }
        // WorkBuddy — clean neutral slate (#F5F6F8 light / #16181A dark)
        if key.contains("workbuddy") {
            return AppRailTheme(
                lightSurface: Color(red: 0.961, green: 0.965, blue: 0.973), // #F5F6F8
                darkSurface: Color(red: 0.086, green: 0.094, blue: 0.102),  // #16181A
                lightAccent: Color(red: 0.086, green: 0.725, blue: 0.506),  // #16B981
                darkAccent: Color(red: 0.235, green: 0.847, blue: 0.620)
            )
        }
        // OpenCode — crisp neutral studio gray (#F4F4F5 light / #131417 dark)
        if key.contains("opencode") {
            return AppRailTheme(
                lightSurface: Color(red: 0.957, green: 0.957, blue: 0.961), // #F4F4F5
                darkSurface: Color(red: 0.075, green: 0.078, blue: 0.090),  // #131417
                lightAccent: Color(red: 0.180, green: 0.420, blue: 0.941),  // #2E6BF0
                darkAccent: Color(red: 0.376, green: 0.659, blue: 0.980)
            )
        }
        // Flova (AI 创作平台) — sleek studio neutral (#F5F5F7 light / #141518 dark)
        if key.contains("flova") {
            return AppRailTheme(
                lightSurface: Color(red: 0.961, green: 0.961, blue: 0.969), // #F5F5F7
                darkSurface: Color(red: 0.078, green: 0.082, blue: 0.094),  // #141518
                lightAccent: Color(red: 0.440, green: 0.340, blue: 0.960),
                darkAccent: Color(red: 0.620, green: 0.540, blue: 1.000)
            )
        }
        // Clash Verge / ClashX / FlClash / Mihomo — calibrated sidebar (#F5F5F5 light / #18191D dark)
        if key.contains("clash") || key.contains("mihomo") {
            return AppRailTheme(
                lightSurface: Color(red: 0.961, green: 0.961, blue: 0.961), // #F5F5F5
                darkSurface: Color(red: 0.094, green: 0.098, blue: 0.114),  // #18191D
                lightAccent: Color(red: 0.165, green: 0.459, blue: 0.961),  // #2A75F5
                darkAccent: Color(red: 0.380, green: 0.655, blue: 1.000)
            )
        }
        // CatBox / 二猫云 / Stash / Surge — clean neutral proxy rail (#F5F6F8 light / #17181C dark)
        if key.contains("catbox") || key.contains("cbox") || key.contains("二猫云") || key.contains("tcatcloud") || key.contains("stash") || key.contains("surge") {
            return AppRailTheme(
                lightSurface: Color(red: 0.961, green: 0.965, blue: 0.973), // #F5F6F8
                darkSurface: Color(red: 0.090, green: 0.094, blue: 0.110),  // #17181C
                lightAccent: Color(red: 0.220, green: 0.520, blue: 0.960),
                darkAccent: Color(red: 0.440, green: 0.700, blue: 1.000)
            )
        }
        // Custom card with accentHex — keep surface clean neutral and use accentHex for indicators
        if let hex = card.accentHex?.trimmingCharacters(in: CharacterSet(charactersIn: "# ")),
           let value = Int(hex, radix: 16) {
            let r = Double((value >> 16) & 255) / 255.0
            let g = Double((value >> 8) & 255) / 255.0
            let b = Double(value & 255) / 255.0
            return AppRailTheme(
                lightSurface: Color(red: 0.961, green: 0.961, blue: 0.961),
                darkSurface: Color(red: 0.098, green: 0.102, blue: 0.118),
                lightAccent: Color(red: r, green: g, blue: b),
                darkAccent: Color(red: min(1, r * 1.18 + 0.12), green: min(1, g * 1.18 + 0.12), blue: min(1, b * 1.18 + 0.12))
            )
        }
        return .default
    }
}

/// Hosts the rail & panel backing: pure solid surface matched 1:1 to the active AI app's sidebar color
/// (never shifts whole-rail background color during tasks — task status lives cleanly on each card icon & hover HUD).
struct GlassContentBacking: View {
    @Environment(\.colorScheme) private var scheme
    let style: GlassStyle
    var forReadingSurface: Bool = false
    var theme: AppRailTheme = .default

    var body: some View {
        let radius: CGFloat = forReadingSurface ? WorkspaceWindows.stageCornerRadius : WorkspaceWindows.railCornerRadius
        let effectiveDark = (style == .obsidianGlass) || (theme.forcedDark ?? (scheme == .dark))
        let neutralBorder = effectiveDark ? Color.white.opacity(0.085) : Color.black.opacity(0.06)

        switch style {
        case .liquidRegular:
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(theme.surface(isDark: scheme == .dark))
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(neutralBorder, lineWidth: 0.75)
                }
                .allowsHitTesting(false)
        case .obsidianGlass:
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(theme.darkSurface)
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
                }
                .allowsHitTesting(false)
        case .liquidClear:
            if forReadingSurface {
                (scheme == .dark ? Color.black.opacity(0.26) : Color.white.opacity(0.14))
                    .allowsHitTesting(false)
            } else {
                Color.clear
            }
        }
    }
}

/// Wraps sliding Liquid Glass modules in macOS 26's native `GlassEffectContainer` for authentic optical morphing.
struct LiquidGlassLensContainer<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

/// Genuine Apple Liquid Glass sliding droplet backdrop (sits BEHIND the icons so app icons remain 100% razor sharp,
/// never blurred into a blob, while rendering native macOS 26 `.glassEffect(.regular.interactive())` + 3D liquid specular depth).
struct LiquidGlassOverlayDroplet: View {
    @Environment(\.colorScheme) private var scheme
    var cornerRadius: CGFloat = 15
    /// 0.0 = resting behind active card, 1.0 = actively pressed/scrubbing/gliding across icons.
    var motionIntensity: CGFloat = 0
    var accent: Color = DeckChrome.accent
    var forceDark: Bool = false

    private var isDark: Bool { forceDark || scheme == .dark }

    @ViewBuilder
    private var glassBody: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let active = Double(min(1, max(0, motionIntensity)))
        if #available(macOS 26.0, *) {
            shape
                .fill(
                    isDark
                        ? Color.white.opacity(0.08 + 0.06 * active)
                        : Color.white.opacity(0.45 + 0.18 * active)
                )
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: cornerRadius))
        } else {
            shape
                .fill(.ultraThinMaterial)
                .overlay(shape.fill(isDark ? Color.white.opacity(0.08) : Color.white.opacity(0.38)))
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let active = Double(min(1, max(0, motionIntensity)))
        ZStack {
            glassBody

            // Delicate top-leading convex glass sheen
            shape
                .fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(isDark ? (0.20 + 0.16 * active) : (0.62 + 0.20 * active)),
                            accent.opacity(isDark ? (0.10 + 0.08 * active) : (0.06 + 0.05 * active)),
                            Color.clear
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            // Prismatic chromatic edge shimmer during active motion
            if active > 0.02 {
                shape
                    .strokeBorder(
                        AngularGradient(
                            colors: [
                                Color.white.opacity(0.65 * active),
                                accent.opacity(0.55 * active),
                                Color.white.opacity(0.22 * active),
                                Color(red: 0.72, green: 0.56, blue: 1.0).opacity(0.38 * active),
                                Color.white.opacity(0.65 * active)
                            ],
                            center: .center
                        ),
                        lineWidth: 1.3
                    )
            }

            // Crisp specular catchlight bevel rim
            shape
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(isDark ? (0.38 + 0.22 * active) : (0.90 + 0.08 * active)),
                            Color.white.opacity(isDark ? 0.08 : 0.24),
                            accent.opacity(isDark ? (0.28 + 0.16 * active) : (0.24 + 0.16 * active))
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.95 + 0.25 * active
                )
        }
        .shadow(
            color: Color.black.opacity(isDark ? (0.42 + 0.16 * active) : (0.10 + 0.08 * active)),
            radius: 5 + 7 * active,
            x: 0,
            y: 2 + 3 * active
        )
        .allowsHitTesting(false)
    }
}

/// Zero-blur optical specular rim placed gently over the card track so the crystal bezel glint feels 3D without blurring icons.
struct LiquidGlassRimGlint: View {
    @Environment(\.colorScheme) private var scheme
    var cornerRadius: CGFloat = 15
    var motionIntensity: CGFloat = 0
    var forceDark: Bool = false

    private var isDark: Bool { forceDark || scheme == .dark }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let active = Double(min(1, max(0, motionIntensity)))
        shape
            .strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(isDark ? (0.26 + 0.26 * active) : (0.72 + 0.24 * active)),
                        Color.clear,
                        Color.white.opacity(isDark ? (0.12 + 0.14 * active) : (0.34 + 0.20 * active))
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 0.85 + 0.3 * active
            )
            .allowsHitTesting(false)
    }
}

/// Reliably hides native macOS `NSScrollView` scrollbars even when System Settings -> "Show scroll bars: Always" is enabled.
struct ScrollbarHider: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { hideEnclosingScroller(from: v) }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { hideEnclosingScroller(from: nsView) }
    }
    private func hideEnclosingScroller(from view: NSView) {
        var cursor: NSView? = view
        while let current = cursor {
            if let scroll = current as? NSScrollView {
                scroll.hasVerticalScroller = false
                scroll.hasHorizontalScroller = false
                scroll.autohidesScrollers = true
                return
            }
            cursor = current.superview
        }
    }
}

struct ChromeButtonStyle: ButtonStyle {
    var selected = false
    var destructive = false
    var cornerRadius: CGFloat = 10

    func makeBody(configuration: Configuration) -> some View {
        HoverButton(configuration: configuration, selected: selected, destructive: destructive, cornerRadius: cornerRadius)
    }

    private struct HoverButton: View {
        let configuration: ButtonStyle.Configuration
        let selected: Bool
        let destructive: Bool
        let cornerRadius: CGFloat
        @State private var hovering = false

        private var foreground: Color {
            if destructive && (hovering || configuration.isPressed) {
                return Color(red: 1.0, green: 0.27, blue: 0.23)
            }
            if selected { return DeckChrome.accent }
            return Color.primary.opacity(hovering ? 0.98 : 0.84)
        }

        private var background: Color {
            if destructive && (hovering || configuration.isPressed) {
                return Color(red: 1.0, green: 0.27, blue: 0.23).opacity(configuration.isPressed ? 0.24 : 0.14)
            }
            if selected { return DeckChrome.accent.opacity(0.18) }
            if configuration.isPressed { return DeckChrome.activeFill }
            if hovering { return DeckChrome.subtleFill }
            return Color.clear
        }

        var body: some View {
            configuration.label
                .foregroundStyle(foreground)
                .background {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(background)
                }
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .scaleEffect(configuration.isPressed ? 0.94 : (hovering ? 1.05 : 1.0))
                .animation(.spring(response: 0.22, dampingFraction: 0.76), value: hovering)
                .animation(.spring(response: 0.16, dampingFraction: 0.72), value: configuration.isPressed)
                .onHover { hovering = $0 }
        }
    }
}

struct ChromeTool: View {
    let symbol: String
    let name: String
    var selected = false
    var destructive = false
    var size: CGFloat = 32
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: min(13.5, size * 0.46), weight: .medium))
                .frame(width: size, height: size)
                .contentShape(Rectangle())
        }
        .buttonStyle(ChromeButtonStyle(selected: selected, destructive: destructive, cornerRadius: 9))
        .accessibilityLabel(name)
        .help(name)
    }
}
