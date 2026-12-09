import AppKit
import SwiftUI

// MARK: - Theme choice

/// The notch's look. Liquid Glass uses the system's native glass material (macOS 26+); Dark is the
/// classic opaque black notch.
enum AppTheme: String, CaseIterable, Identifiable {
    case black, glass

    var id: String { rawValue }
    var title: String { self == .black ? "Dark (Black)" : "Liquid Glass" }

    /// Native Liquid Glass exists on this Mac.
    static var glassSupported: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }

    static var defaultTheme: AppTheme { glassSupported ? .glass : .black }
}

private struct IslandThemeKey: EnvironmentKey {
    static let defaultValue: AppTheme = .black
}

extension EnvironmentValues {
    /// The theme actually in effect (the user's choice, resolved against OS support and Reduce Transparency).
    var islandTheme: AppTheme {
        get { self[IslandThemeKey.self] }
        set { self[IslandThemeKey.self] = newValue }
    }
}

/// Publishes the effective theme to every view below it. Liquid Glass falls back to black when the
/// OS has no native glass or the user turned on Reduce Transparency.
struct ResolvedTheme: ViewModifier {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let glass = settings.theme == .glass && AppTheme.glassSupported && !reduceTransparency
        content.environment(\.islandTheme, glass ? .glass : .black)
    }
}

extension View {
    func resolvedIslandTheme() -> some View { modifier(ResolvedTheme()) }
}

// MARK: - Surfaces

/// Native Liquid Glass in the glass theme; the given flat fill (or nothing) in the black theme.
struct GlassSurface<S: Shape>: ViewModifier {
    @Environment(\.islandTheme) private var theme
    var shape: S
    var tint: Color?
    var interactive: Bool
    var fallback: Color?
    var enabled = true

    func body(content: Content) -> some View {
        if !enabled {
            content
        } else if theme == .glass, #available(macOS 26, *) {
            content.glassEffect(glass, in: shape)
        } else if let fallback {
            content.background(shape.fill(fallback))
        } else {
            content
        }
    }

    @available(macOS 26, *)
    private var glass: Glass {
        var g = Glass.regular
        if let tint { g = g.tint(tint) }
        if interactive { g = g.interactive() }
        return g
    }
}

extension View {
    /// A floating surface: native glass (glass theme) or `fallback` fill (black theme).
    func glassSurface<S: Shape>(_ shape: S, tint: Color? = nil, interactive: Bool = false, fallback: Color? = nil) -> some View {
        modifier(GlassSurface(shape: shape, tint: tint, interactive: interactive, fallback: fallback))
    }
}

/// Groups nearby glass controls so they render and morph as one (GlassEffectContainer). A plain
/// pass-through in the black theme or on older systems.
struct GlassGroup<Content: View>: View {
    @Environment(\.islandTheme) private var theme
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content

    var body: some View {
        if theme == .glass, #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// Background for code, diff and preview boxes inside the notch: opaque dark gray on black, a
/// translucent darkening on glass so the box doesn't punch a hole in the material.
struct InsetFill: View {
    var header = false
    @Environment(\.islandTheme) private var theme
    var body: some View {
        if theme == .glass {
            Color.black.opacity(header ? 0.38 : 0.28)
        } else {
            header ? Theme.insetHeader : Theme.insetBackground
        }
    }
}

// MARK: - Buttons

/// The one button style for everything in the notch. Glass theme: native interactive Liquid Glass
/// (its own press response). Black theme: the classic flat fills with a small press scale.
/// Both: a haptic on every press.
struct NookButtonStyle: ButtonStyle {
    enum Role {
        /// No surface: icon-only and inline text buttons.
        case plain
        /// Neutral control.
        case secondary
        /// Faint neutral (unselected segments).
        case subtle
        /// The main action of a view (white).
        case primary
        /// Destructive / risky action.
        case danger
        /// Coloured, semantic state (selected segment, phase, "Add a task").
        case tinted(Color)
        /// Strong coloured action ("Start Timer"-like prominent, "Join").
        case solid(Color)
    }

    enum Shape { case capsule, circle, rounded(CGFloat) }

    var role: Role = .secondary
    var shape: Shape = .capsule
    /// Stretch to the available width (approval buttons).
    var expand = false
    /// Press scale in the black theme.
    var pressScale: CGFloat = 0.94
    /// Minimum control height (inside the surface).
    var minHeight: CGFloat? = nil

    func makeBody(configuration: Configuration) -> some View {
        NookButtonBody(configuration: configuration, style: self)
    }
}

private struct NookButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let style: NookButtonStyle
    @Environment(\.islandTheme) private var theme
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false

    var body: some View {
        let pressed = configuration.isPressed
        configuration.label
            .foregroundStyle(foreground)
            .frame(maxWidth: style.expand ? .infinity : nil, minHeight: style.minHeight)
            .modifier(surface(pressed: pressed))
            // Surface-less buttons only get a hover highlight, in both themes.
            .background { if isPlain && hover { anyShape.fill(Color.white.opacity(0.1)) } }
            .contentShape(anyShape)
            .scaleEffect(theme == .black && pressed ? style.pressScale : 1)
            .animation(Theme.nookPress, value: pressed)
            .opacity(enabled ? 1 : 0.4)
            .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
            .onChange(of: pressed) { _, down in if down { Haptics.tap() } }
    }

    private var anyShape: AnyShape {
        switch style.shape {
        case .capsule: return AnyShape(Capsule())
        case .circle: return AnyShape(Circle())
        case .rounded(let r): return AnyShape(RoundedRectangle(cornerRadius: r, style: .continuous))
        }
    }

    private var isPlain: Bool { if case .plain = style.role { return true }; return false }

    /// Plain buttons have no surface at all (no glass bubble per tab item / checkbox / ✕).
    private func surface(pressed: Bool) -> GlassSurface<AnyShape> {
        isPlain
            ? GlassSurface(shape: anyShape, tint: nil, interactive: false, fallback: nil, enabled: false)
            : GlassSurface(shape: anyShape, tint: glassTint, interactive: true, fallback: blackFill(pressed: pressed))
    }

    private var foreground: Color {
        switch style.role {
        case .plain, .secondary, .subtle: return .white
        case .primary: return .black
        case .danger: return .white
        // On glass the coloured tint already carries the meaning; coloured text on it washes out.
        case .tinted(let c): return theme == .glass ? .white : c
        case .solid: return .black
        }
    }

    /// Glass tint carries meaning only: primary, danger, selected/semantic colour.
    private var glassTint: Color? {
        switch style.role {
        case .plain, .secondary, .subtle: return nil
        case .primary: return .white.opacity(0.85)
        case .danger: return Theme.bypassRed.opacity(0.85)
        // A white "tint" is a neutral control: plain glass, so white text stays readable.
        case .tinted(let c): return c == .white ? nil : c.opacity(0.55)
        case .solid(let c): return c.opacity(0.9)
        }
    }

    private func blackFill(pressed: Bool) -> Color? {
        let dim = pressed ? 0.75 : 1
        switch style.role {
        case .plain: return nil
        case .secondary: return Color.white.opacity((hover ? 0.2 : 0.14) * dim)
        case .subtle: return Color.white.opacity(hover ? 0.1 : 0.06)
        case .primary: return Color.white.opacity(0.9 * dim)
        case .danger: return Theme.bypassRed.opacity(dim)
        case .tinted(let c): return c.opacity((hover ? 0.26 : 0.18) * dim)
        case .solid(let c): return c.opacity(dim)
        }
    }
}

/// Text input surface: a glass rounded rect (glass theme) or the dark inset field with a hairline (black).
struct NookFieldStyle: ViewModifier {
    @Environment(\.islandTheme) private var theme
    func body(content: Content) -> some View {
        content
            .glassSurface(RoundedRectangle(cornerRadius: 10, style: .continuous), fallback: Theme.insetBackground)
            .overlay {
                if theme == .black {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.1))
                }
            }
    }
}

extension View {
    func nookField() -> some View { modifier(NookFieldStyle()) }

    /// Haptic on a plain tap gesture (rows and cards that aren't Buttons).
    func hapticTap(count: Int = 1, perform action: @escaping () -> Void) -> some View {
        onTapGesture(count: count) { Haptics.tap(); action() }
    }
}
