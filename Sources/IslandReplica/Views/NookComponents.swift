import AppKit
import SwiftUI

// MARK: - Tab bar

/// Floating black pill under the open notch. Only the selected section shows its label; a white
/// highlight slides between sections.
struct NookTabBar: View {
    @ObservedObject var vm: IslandViewModel
    @Namespace private var ns

    @Environment(\.islandTheme) private var theme

    var body: some View {
        HStack(spacing: 4) {
            ForEach(NookTab.allCases) { t in
                TabBarButton(tab: t, selected: vm.tab == t, badge: t == .agents && vm.hasAttention, ns: ns) {
                    vm.selectTab(t)
                }
            }
        }
        .padding(.horizontal, 4)
        .frame(height: 34)
        // Glass: one native glass capsule (the tab bar is the control layer). Black: the classic pill.
        .glassSurface(Capsule(), interactive: true, fallback: .black)
        .overlay { if theme == .black { Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 1) } }
        .shadow(color: .black.opacity(theme == .black ? 0.35 : 0), radius: 15, y: 8)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { vm.tabBarWidth = $0 }
        .animation(Theme.nookContent, value: vm.tab)
    }
}

private struct TabBarButton: View {
    let tab: NookTab
    let selected: Bool
    let badge: Bool
    let ns: Namespace.ID
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: tab.icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .frame(width: 14)
                if selected {
                    Text(tab.title)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .leading)))
                }
            }
            .foregroundStyle(.white.opacity(selected ? 1 : (hover ? 0.8 : 0.5)))
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background {
                if selected {
                    Capsule().fill(Color.white.opacity(0.16)).matchedGeometryEffect(id: "tabHighlight", in: ns)
                }
            }
            .overlay(alignment: .topTrailing) {
                if badge && !selected {
                    Circle().fill(Theme.alert).frame(width: 6, height: 6).offset(x: -5, y: 4)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(NookButtonStyle(role: .plain, shape: .capsule, pressScale: 0.88))
        .help(tab.title)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
        .help(tab.title)
    }
}

// MARK: - Buttons

/// Round icon button used by the media controls and widgets. Glass theme: a native glass circle;
/// black theme: a bare icon that lights up on hover. `filled` marks the main control (play/pause).
struct NookIconButton: View {
    var system: String
    var size: CGFloat = 28
    var iconSize: CGFloat = 13
    var filled = false
    /// Always on a neutral circle (the main transport control), not only in the glass theme.
    var circled = false
    var tint: Color = .white
    var action: () -> Void
    @Environment(\.islandTheme) private var theme

    var body: some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: iconSize, weight: .bold))
                .foregroundStyle(filled ? Color.black : tint.opacity(0.9))
                .frame(width: size, height: size)
        }
        .buttonStyle(NookButtonStyle(role: filled ? .solid(tint) : (theme == .glass || circled ? .secondary : .plain),
                                     shape: .circle, pressScale: 0.88))
    }
}

/// On/off switch in the notch's style: an orange track with a white knob that slides across.
struct NookSwitch: View {
    @Binding var isOn: Bool
    var tint: Color = Theme.focusOrange
    var label: String

    var body: some View {
        Capsule()
            .fill(isOn ? tint : Color.white.opacity(0.18))
            .overlay(Capsule().strokeBorder(Color.white.opacity(isOn ? 0 : 0.08)))
            .frame(width: 36, height: 21)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle().fill(.white)
                    .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
                    .padding(2.5)
            }
            .animation(Theme.nookPress, value: isOn)
            .contentShape(Capsule())
            .hapticTap { isOn.toggle() }
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(isOn ? "On" : "Off")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { isOn.toggle() }
    }
}

/// Segmented control in the notch's style, like the system one: one track with a thumb that
/// slides to the selected segment. A single surface, so the selection can't bleed into its
/// neighbours the way separately tinted glass chips in a GlassEffectContainer do.
struct NookSegmented<Value: Hashable, SegmentLabel: View>: View {
    var options: [Value]
    /// `nil` shows no thumb (e.g. the fan is on a custom speed, neither Auto nor Max).
    var selection: Value?
    var tint: (Value) -> Color = { _ in .white }
    var height: CGFloat = 26
    /// Segments share the full width equally.
    var expand = false
    var onSelect: (Value) -> Void
    @ViewBuilder var label: (Value, Bool) -> SegmentLabel

    @Namespace private var ns
    @Environment(\.islandTheme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { v in
                let on = v == selection
                Button { if !on { onSelect(v) } } label: {
                    label(v, on)
                        .foregroundStyle(textColor(v, on: on))
                        .padding(.horizontal, 10)
                        .frame(maxWidth: expand ? .infinity : nil)
                        .frame(height: height - 4)
                        .background {
                            if on { Capsule().fill(thumb(v)).matchedGeometryEffect(id: "thumb", in: ns) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(NookButtonStyle(role: .plain, shape: .capsule, pressScale: 0.94))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .glassSurface(Capsule(), fallback: Color.white.opacity(0.06))
        .animation(Theme.nookContent, value: selection)
    }

    /// Glass: white text on a tinted thumb. Black: the classic tinted text on a faint tint.
    private func thumb(_ v: Value) -> Color {
        let c = tint(v)
        if c == .white { return .white.opacity(0.18) }
        return c.opacity(theme == .glass ? 0.6 : 0.24)
    }

    private func textColor(_ v: Value, on: Bool) -> Color {
        guard on else { return .white.opacity(0.6) }
        let c = tint(v)
        return theme == .glass || c == .white ? .white : c
    }
}

/// Capsule text button ("Start Timer", "Join", "Add a task").
struct NookPillButton: View {
    var title: String
    var system: String?
    var tint: Color = .white
    var prominent = false
    var height: CGFloat = 28
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let system { Image(systemName: system).font(.system(size: 10.5, weight: .bold)) }
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            }
            .padding(.horizontal, 12)
            .frame(height: height)
        }
        .buttonStyle(NookButtonStyle(role: prominent ? .solid(tint) : .tinted(tint), shape: .capsule))
    }
}

// MARK: - Tiles & art

/// Rounded tile behind each Nook widget.
struct NookTile<Content: View>: View {
    var padding: CGFloat = 12
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .frame(maxHeight: .infinity, alignment: .top)
            .glassSurface(RoundedRectangle(cornerRadius: 18, style: .continuous), fallback: Theme.tile)
    }
}

/// Album art with the player's app icon tucked into the corner.
struct AlbumArtView: View {
    var image: NSImage?
    var source: NowPlaying.Source?
    var size: CGFloat
    var corner: CGFloat
    var showsBadge = true

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: corner, style: .continuous).fill(Color.white.opacity(0.08))
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.36, weight: .semibold))
                    .foregroundStyle(Theme.tertiaryText)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            if showsBadge, let icon = source?.appIcon {
                Image(nsImage: icon).resizable().frame(width: size * 0.36, height: size * 0.36)
                    .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
                    .offset(x: size * 0.08, y: size * 0.08)
            }
        }
        .animation(.easeOut(duration: 0.25), value: image)
    }
}

/// Bouncing bars shown while music plays. NotchNook analyses the real audio; this is a stylised
/// stand-in tinted by the artwork, frozen while paused.
struct MusicBars: View {
    var playing: Bool
    var color: Color = .white
    var barWidth: CGFloat = 2.4
    var height: CGFloat = 14
    private let seeds: [Double] = [0.0, 1.7, 0.9, 2.6]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !playing)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: barWidth * 0.9) {
                ForEach(seeds.indices, id: \.self) { i in
                    let phase = t * (5.5 + Double(i) * 1.3) + seeds[i]
                    let level = playing ? 0.35 + 0.65 * abs(sin(phase) * cos(phase * 0.53)) : 0.25
                    Capsule().fill(color)
                        .frame(width: barWidth, height: max(barWidth, height * level))
                }
            }
            .frame(height: height)
        }
    }
}

/// Average colour of an image, used to tint the visualizer like the album art.
enum ArtTint {
    static func color(of image: NSImage?) -> Color {
        guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return .white }
        var px = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .white }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        // Lift dark artwork so the bars stay visible on black.
        var c = NSColor(red: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
        if c.brightnessComponent < 0.6 {
            c = NSColor(hue: c.hueComponent, saturation: min(c.saturationComponent, 0.7), brightness: 0.85, alpha: 1)
        }
        return Color(nsColor: c)
    }
}

// MARK: - Content transition

/// Section swap: the outgoing layer blurs and fades; the incoming one grows in from the top.
struct NookLayerModifier: ViewModifier {
    var active: Bool
    func body(content: Content) -> some View {
        content
            .opacity(active ? 0 : 1)
            .blur(radius: active ? 6 : 0)
            .scaleEffect(active ? 0.92 : 1, anchor: UnitPoint(x: 0.5, y: -0.25))
    }
}

extension AnyTransition {
    static var nook: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: NookLayerModifier(active: true), identity: NookLayerModifier(active: false))
                .animation(Theme.nookContent.delay(0.06)),
            removal: .modifier(active: NookLayerModifier(active: true), identity: NookLayerModifier(active: false))
                .animation(.easeOut(duration: 0.15)))
    }

    /// Wing items: grow from 0.3 with blur, pop out after the notch starts to widen.
    static var wing: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: WingModifier(active: true), identity: WingModifier(active: false))
                .animation(Theme.nookWing),
            removal: .modifier(active: WingModifier(active: true), identity: WingModifier(active: false))
                .animation(.easeOut(duration: 0.15)))
    }
}

private struct WingModifier: ViewModifier {
    var active: Bool
    func body(content: Content) -> some View {
        content
            .opacity(active ? 0 : 1)
            .blur(radius: active ? 6 : 0)
            .scaleEffect(active ? 0.3 : 1)
    }
}

// MARK: - Haptics

enum Haptics {
    static func tick() { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
    static func tap() { NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now) }
}

// MARK: - Formatting

enum TimeFormat {
    static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
