import SwiftUI

private struct ListHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct ExpandedContent: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject var store: SessionStore
    @ObservedObject private var usage = UsageReader.shared
    @State private var listHeight: CGFloat = 80
    @State private var showAll = false

    private let horizontalPadding: CGFloat = 20
    private let bottomPadding: CGFloat = 14
    private let visibleLimit = 6

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(height: vm.notchHeight + 6)
            let available = CGFloat(vm.settings.maxPanelHeight) - vm.notchHeight - 6 - bottomPadding
            let measured = tabBody
                .fixedSize(horizontal: false, vertical: true)
                .background(GeometryReader { g in
                    Color.clear
                        .onAppear { updateHeight(g.size.height) }
                        .onChange(of: g.size.height) { _, h in updateHeight(h) }
                })
            Group {
                if listHeight > available {
                    ScrollView(.vertical, showsIndicators: false) { measured }
                        .frame(height: available)
                } else {
                    measured
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, horizontalPadding - 8)
    }

    private func updateHeight(_ h: CGFloat) {
        guard abs(h - listHeight) > 0.5 || abs(vm.contentHeight - (h + vm.notchHeight + 6 + bottomPadding)) > 0.5 else { return }
        DispatchQueue.main.async {
            listHeight = h
            vm.contentHeight = h + vm.notchHeight + 6 + bottomPadding
        }
    }

    // MARK: sections

    /// The current section, or the drop zones while a file is dragged over the notch.
    @ViewBuilder private var tabBody: some View {
        let key = vm.fileDragActive ? "drop" : vm.tab.rawValue
        ZStack(alignment: .top) {
            Group {
                if vm.fileDragActive {
                    DropZonesView(vm: vm).padding(.horizontal, 8)
                } else {
                    switch vm.tab {
                    case .agents: list
                    case .nook: NookBoardView().padding(.horizontal, 8)
                    case .music: MusicView().padding(.horizontal, 8)
                    case .calendar: CalendarView().padding(.horizontal, 8)
                    case .tray: TrayView(vm: vm).padding(.horizontal, 8)
                    case .system: SystemView().padding(.horizontal, 8)
                    case .clipboard: ClipboardView().padding(.horizontal, 8)
                    case .windows: WindowsView().padding(.horizontal, 8)
                    }
                }
            }
            .id(key)
            .transition(.nook)
        }
    }

    // MARK: header

    private var header: some View {
        HStack(spacing: 10) {
            if vm.settings.showUsage && vm.tab == .agents && !vm.fileDragActive {
                UsageLine(snapshot: usage.snapshot, mode: vm.settings.usageValueMode,
                          bridgeConnected: usage.bridgeConnected, onConnect: { vm.openSettings?() })
            }
            Spacer(minLength: vm.notchWidth + 20)
            GlassGroup(spacing: 6) {
                HStack(spacing: 6) {
                    if vm.tab == .agents && !vm.fileDragActive {
                        KeepAwakeButton(open: $vm.showKeepAwake)
                        HeaderIcon(system: vm.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                   label: vm.muted ? "Unmute Sounds" : "Mute Sounds") { vm.muted.toggle() }
                    }
                    HeaderIcon(system: "gearshape.fill", label: "Settings") { vm.openSettings?() }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 2)
    }

    // MARK: list

    @ViewBuilder private var list: some View {
        let sessions: [AgentSession] = {
            var list = vm.sessions
            if case .completion(let id) = vm.reason, let i = list.firstIndex(where: { $0.id == id }) {
                list.insert(list.remove(at: i), at: 0)
            }
            return list
        }()
        VStack(alignment: .leading, spacing: 2) {
            if vm.showKeepAwake {
                KeepAwakePanel { withAnimation(Theme.islandSpring) { vm.showKeepAwake = false } }
                    .padding(.bottom, 8)
                    .transition(.opacity.combined(with: .move(edge: .top)).combined(with: .scale(scale: 0.97, anchor: .top)))
            }
            if sessions.isEmpty {
                EmptyStateView()
            } else {
                let shown = showAll ? sessions : Array(sessions.prefix(visibleLimit))
                let shared = SharedTags(shown)
                ForEach(Array(shown.enumerated()), id: \.element.id) { idx, s in
                    SessionCardView(
                        session: s,
                        interaction: store.pendingFor(s.id),
                        isTop: idx == 0,
                        isSelected: vm.selectedIndex == idx,
                        showCompletion: vm.reason == .completion(s.id),
                        shared: shared,
                        vm: vm)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if sessions.count > visibleLimit && !showAll {
                    Button { withAnimation(Theme.islandSpring) { showAll = true } } label: {
                        Text("Show all \(sessions.count) sessions")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.tertiaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(NookButtonStyle(role: .plain, shape: .rounded(10)))
                }
            }
        }
        .animation(Theme.islandSpring, value: sessions.map(\.id))
        .animation(Theme.islandSpring, value: vm.showKeepAwake)
        .padding(.bottom, 2)
    }
}

struct HeaderIcon: View {
    var system: String
    var label: String
    var action: () -> Void
    var body: some View {
        NookIconButton(system: system, size: 24, iconSize: 12.5, tint: .white.opacity(0.9), action: action)
            .help(label)
            .accessibilityLabel(label)
    }
}

struct EmptyStateView: View {
    var body: some View {
        VStack(spacing: 8) {
            PixelPet(mood: .ended, cell: 3, showGlyph: false, glow: false)
            Text("The island awaits")
                .font(Theme.pixelFont(14))
                .foregroundStyle(Theme.primaryText)
            Text("Restart your terminal or start a new session")
                .font(.system(size: 12))
                .foregroundStyle(Theme.tertiaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
    }
}

// MARK: - Usage header

struct ClaudeMark: View {
    var size: CGFloat = 14
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.25, style: .continuous).fill(Theme.claudeMark)
            SparkleShape().fill(.white).padding(size * 0.2)
        }
        .frame(width: size, height: size)
    }
}

/// Four-point sparkle (24-unit path, as used in the usage header).
struct SparkleShape: Shape {
    func path(in r: CGRect) -> Path {
        let s = min(r.width, r.height) / 24
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * s, y: r.minY + y * s) }
        var path = Path()
        path.move(to: p(12, 0))
        path.addQuadCurve(to: p(24, 12), control: p(13.5, 10.5))
        path.addQuadCurve(to: p(12, 24), control: p(13.5, 13.5))
        path.addQuadCurve(to: p(0, 12), control: p(10.5, 13.5))
        path.addQuadCurve(to: p(12, 0), control: p(10.5, 10.5))
        path.closeSubpath()
        return path
    }
}

struct UsageLine: View {
    var snapshot: UsageSnapshot?
    var mode: UsageValueMode
    var bridgeConnected = true
    var onConnect: (() -> Void)?

    var body: some View {
        HStack(spacing: 5) {
            ClaudeMark(size: 14)
            if let snap = snapshot, !snap.windows.isEmpty {
                ForEach(Array(snap.windows.enumerated()), id: \.offset) { i, w in
                    if i > 0 { Text("|").foregroundStyle(.white.opacity(0.22)) }
                    Text(w.label).fontWeight(.bold).foregroundStyle(Theme.primaryText)
                    Text("\(mode == .used ? w.usedPercent : 100 - w.usedPercent)%")
                        .fontWeight(.bold)
                        .foregroundStyle(color(w.usedPercent))
                    if let r = w.resetsIn { Text(r).foregroundStyle(Theme.tertiaryText) }
                }
            } else if !bridgeConnected {
                // Claude Code only reports limits to its status line; until Island's bridge wraps it,
                // there is nothing to show. Say so instead of showing blank dashes.
                Button { onConnect?() } label: {
                    Text("Connect usage →").foregroundStyle(Theme.secondaryText).padding(.horizontal, 6).padding(.vertical, 2)
                }
                .buttonStyle(NookButtonStyle(role: .plain, shape: .capsule))
                .help("Usage limits come from Claude Code's status line. Open Settings → Integrations → Connect usage.")
            } else {
                Text("5h").fontWeight(.bold).foregroundStyle(Theme.primaryText)
                Text("—").foregroundStyle(Theme.tertiaryText)
                Text("|").foregroundStyle(.white.opacity(0.22))
                Text("7d").fontWeight(.bold).foregroundStyle(Theme.primaryText)
                Text("—").foregroundStyle(Theme.tertiaryText)
            }
        }
        .font(Theme.mono(12, .medium))
        .lineLimit(1)
        .fixedSize()
    }

    private func color(_ used: Int) -> Color {
        used >= 90 ? Color(hex: 0xEF4444) : used >= 70 ? Theme.alertBright : Theme.usageGreen
    }
}
