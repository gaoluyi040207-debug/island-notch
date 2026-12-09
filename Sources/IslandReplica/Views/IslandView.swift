import SwiftUI

/// Notch silhouette: concave "ears" where it meets the menu bar, rounded bottom corners.
struct IslandShape: Shape {
    var earRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(earRadius, bottomRadius) }
        set { earRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        let e = min(earRadius, r.width / 4)
        let b = min(bottomRadius, (r.height - e) / 2, (r.width - 2 * e) / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + e, y: r.minY + e), control: CGPoint(x: r.minX + e, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + e, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + e + b, y: r.maxY), control: CGPoint(x: r.minX + e, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - e - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - e, y: r.maxY - b), control: CGPoint(x: r.maxX - e, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - e, y: r.minY + e))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - e, y: r.minY))
        p.closeSubpath()
        return p
    }
}

struct IslandRootView: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject var store: SessionStore
    /// Off for the debug snapshot: ImageRenderer can't draw a view with a drop destination.
    var acceptsDrops = true

    static let expandedEar: CGFloat = 14
    static let collapsedEar: CGFloat = 6

    private var ear: CGFloat { vm.isExpanded ? Self.expandedEar : Self.collapsedEar }
    private var bottom: CGFloat { vm.isExpanded ? 32 : 10 }
    private var shellAnimation: Animation { vm.isExpanded ? Theme.nookOpen : Theme.nookClose }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                IslandBody(earRadius: ear, bottomRadius: bottom, expanded: vm.isExpanded, glow: vm.glowColor)

                ZStack(alignment: .top) {
                    if vm.isExpanded {
                        ExpandedContent(vm: vm, store: store)
                            .transition(.layer)
                    } else {
                        CollapsedContent(vm: vm)
                            .transition(.layer)
                    }
                }
                .padding(.horizontal, ear)
                .frame(width: vm.currentSize.width + ear * 2, height: vm.currentSize.height, alignment: .top)
                .clipShape(IslandShape(earRadius: ear, bottomRadius: bottom))
            }
            .frame(width: vm.currentSize.width + ear * 2, height: vm.currentSize.height, alignment: .top)
            .contentShape(IslandShape(earRadius: ear, bottomRadius: bottom))
            // Pressing the closed notch gives it a little squash before it opens.
            .scaleEffect(x: vm.pressing && !vm.isExpanded ? 1.04 : 1, y: vm.pressing && !vm.isExpanded ? 1.08 : 1, anchor: .top)
            .animation(Theme.nookSquash, value: vm.pressing)
            .simultaneousGesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in if !vm.pressing && !vm.isExpanded { vm.pressing = true } }
                .onEnded { _ in vm.pressing = false },
                // Only on the closed notch, so it never competes with drags inside the open one.
                including: vm.isExpanded ? .subviews : .all)
            .hapticTap { vm.clickedIsland() }
            .contextMenu { IslandMenu(vm: vm) }
            .opacity(vm.islandVisible ? 1 : 0)
            .animation(shellAnimation, value: vm.currentSize)
            .animation(shellAnimation, value: vm.isExpanded)

            if vm.showsTabBar {
                NookTabBar(vm: vm)
                    .padding(.top, 10)
                    .transition(.nook)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // The whole panel is one file drop target. The window only takes the pointer over the island
        // (plus a margin while dragging), so this covers the island, its edges and the gaps between
        // drop zones instead of just the zone tiles.
        .contentShape(Rectangle())
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { vm.dropMidX = $0 / 2 }
        .modifier(FileDropTarget(enabled: acceptsDrops, delegate: IslandDropDelegate(vm: vm)))
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .resolvedIslandTheme()
    }
}

/// The notch body. Closed it is always black, so it blends with the camera housing. Open, the
/// Liquid Glass theme crossfades it into a native glass panel; the Dark theme stays solid black.
private struct IslandBody: View {
    var earRadius: CGFloat
    var bottomRadius: CGFloat
    var expanded: Bool
    var glow: Color?
    @Environment(\.islandTheme) private var theme

    var body: some View {
        let shape = IslandShape(earRadius: earRadius, bottomRadius: bottomRadius)
        let glassOpen = theme == .glass && expanded
        ZStack {
            if theme == .glass {
                // Dark-tinted so white text stays legible over bright wallpapers.
                Color.clear.glassSurface(shape, tint: .black.opacity(0.4))
            }
            shape.fill(Color.black).opacity(glassOpen ? 0 : 1)
        }
        .shadow(color: .black.opacity(expanded && theme == .black ? 0.6 : 0), radius: 4, y: 2)
        .shadow(color: .black.opacity(expanded && theme == .black ? 0.3 : 0), radius: 12, y: 8)
        .shadow(color: (glow ?? .clear).opacity(0.55), radius: glow == nil ? 0 : 12)
    }
}

/// Blur + scale + fade layer swap used for every island content change.
struct LayerModifier: ViewModifier {
    var active: Bool
    func body(content: Content) -> some View {
        content
            .opacity(active ? 0 : 1)
            .blur(radius: active ? 6 : 0)
            .scaleEffect(active ? 0.96 : 1, anchor: .top)
    }
}

extension AnyTransition {
    static var layer: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: LayerModifier(active: true), identity: LayerModifier(active: false))
                .animation(Theme.layerIn),
            removal: .modifier(active: LayerModifier(active: true), identity: LayerModifier(active: false))
                .animation(Theme.layerOut))
    }
}

struct IslandMenu: View {
    @ObservedObject var vm: IslandViewModel
    var body: some View {
        Button("Settings…") { vm.openSettings?() }
        Menu("Layout") {
            ForEach(IslandLayout.allCases) { l in
                Button { vm.settings.layout = l } label: {
                    if vm.settings.layout == l { Label(l.title, systemImage: "checkmark") } else { Text(l.title) }
                }
            }
        }
        Button(vm.muted ? "Unmute Sounds" : "Mute Sounds") { vm.muted.toggle() }
        Divider()
        Button("Quit Island") { NSApp.terminate(nil) }
    }
}

// MARK: - Collapsed

struct CollapsedContent: View {
    @ObservedObject var vm: IslandViewModel

    var body: some View {
        let activity = vm.liveActivity
        HStack(spacing: 0) {
            Group {
                switch activity {
                case .agents?: leftWing
                case .music?: MusicWingArt(size: max(16, vm.notchHeight - 12))
                case .timer?: TimerWingGlyph()
                case nil: EmptyView()
                }
            }
            .id(activity)
            .transition(.wing)
            .padding(.leading, activity == .agents ? 9 : 8)
            .frame(width: vm.wingWidth, alignment: .leading)
            Spacer(minLength: 0)
            Group {
                switch activity {
                case .agents?: rightWing
                case .music?: MusicWingBars()
                case .timer?: TimerWingTime()
                case nil: EmptyView()
                }
            }
            .id(activity)
            .transition(.wing)
            .padding(.trailing, activity == .agents ? 10 : 9)
            .frame(width: vm.wingWidth, alignment: .trailing)
        }
        .frame(height: vm.notchHeight)
        .opacity(activity == nil ? 0 : 1)
    }

    @ViewBuilder private var leftWing: some View {
        if let top = vm.topSession {
            HStack(spacing: 7) {
                PixelPet(mood: vm.aggregateMood, cell: 2)
                if vm.settings.layout == .detailed {
                    Text(statusText(top))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.primaryText)
                        .lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder private var rightWing: some View {
        HStack(spacing: 5) {
            if let u = vm.collapsedUsage { CollapsedUsage(window: u, mode: vm.settings.usageValueMode).padding(.trailing, 4) }
            if vm.hasAttention {
                ZStack {
                    Circle().fill(Theme.alert.opacity(0.25))
                    Image(systemName: "bell.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.alert)
                }
                .frame(width: 17, height: 17)
                .modifier(Pulse())
            } else {
                KeepAwakeWingGlyph()
            }
            Text("\(vm.sessions.count)")
                .font(Theme.mono(12, .bold))
                .foregroundStyle(.white)
            if vm.settings.layout == .detailed {
                Text(vm.sessions.count == 1 ? "session" : "sessions")
                    .font(Theme.mono(10, .medium))
                    .foregroundStyle(Theme.secondaryText)
            }
        }
    }

    private func statusText(_ s: AgentSession) -> String {
        switch s.status {
        case .runningTool: return ToolDescriber.gerund(s.activityVerb)
        case .thinking: return "Thinking"
        case .waitingForApproval: return "Needs approval"
        case .question: return "Waiting for answer"
        case .compacting: return "Compacting"
        case .waitingForInput: return "Waiting for input"
        case .ended: return "Ended"
        case .idle: return s.unreadCompletion ? (s.errored ? "Failed" : "Done") : s.headline(showProject: false)
        }
    }
}

// MARK: - Collapsed live activities

private struct MusicWingArt: View {
    @ObservedObject private var np = NowPlaying.shared
    var size: CGFloat
    var body: some View {
        AlbumArtView(image: np.artwork, source: np.track?.source, size: size, corner: size * 0.24, showsBadge: false)
    }
}

private struct MusicWingBars: View {
    @ObservedObject private var np = NowPlaying.shared
    var body: some View {
        MusicBars(playing: np.track?.playing == true, color: ArtTint.color(of: np.artwork), barWidth: 2.4, height: 13)
    }
}

/// Ring that empties as the Pomodoro runs, in the phase colour.
private struct TimerWingGlyph: View {
    @ObservedObject private var timer = Pomodoro.shared
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let total = Double(timer.selectedMinutes * 60)
            let frac = total > 0 ? timer.remaining(at: ctx.date) / total : 0
            ZStack {
                Circle().stroke(timer.phase.color.opacity(0.25), lineWidth: 2.5)
                Circle().trim(from: 0, to: frac).stroke(timer.phase.color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: timer.isPaused ? "pause.fill" : (timer.phase == .focus ? "brain.head.profile" : "cup.and.saucer.fill"))
                    .font(.system(size: 7, weight: .bold)).foregroundStyle(timer.phase.color)
            }
            .frame(width: 16, height: 16)
            .animation(.linear(duration: 1), value: frac)
        }
    }
}

private struct TimerWingTime: View {
    @ObservedObject private var timer = Pomodoro.shared
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            Text(TimeFormat.clock(timer.remaining(at: ctx.date)))
                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(timer.phase.color.opacity(timer.isPaused ? 0.6 : 1))
                .contentTransition(.numericText(countsDown: true))
                .fixedSize()
        }
    }
}

/// "5h 42%": the limit closest to running out. Orange from 80% used, red from 95%.
struct CollapsedUsage: View {
    let window: UsageWindow
    let mode: UsageValueMode
    var body: some View {
        let used = window.usedPercent
        let shown = mode == .used ? used : max(0, 100 - used)
        let color: Color = used >= 95 ? Color(hex: 0xEF4444) : used >= 80 ? Theme.alert : .white.opacity(0.85)
        HStack(spacing: 3) {
            Text(window.label).font(Theme.mono(10, .medium)).foregroundStyle(Theme.tertiaryText)
            Text("\(shown)%").font(Theme.mono(11, .bold)).foregroundStyle(color)
        }
        .fixedSize()
        .help("\(window.label) limit: \(used)% used\(window.resetsIn.map { ", resets in \($0)" } ?? "")")
    }
}

struct Pulse: ViewModifier {
    @State private var on = false
    func body(content: Content) -> some View {
        content
            .opacity(on ? 0.45 : 1)
            .onAppear { withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) { on = true } }
    }
}

private struct FileDropTarget: ViewModifier {
    var enabled: Bool
    var delegate: IslandDropDelegate
    func body(content: Content) -> some View {
        if enabled { content.onDrop(of: TrayStore.acceptedTypes, delegate: delegate) } else { content }
    }
}
