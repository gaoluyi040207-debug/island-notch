import AppKit
import SwiftUI

/// The Nook: NotchNook's home section, a row of widgets — media, volume & battery, Pomodoro, to-dos.
struct NookBoardView: View {
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            MediaWidget().frame(width: 236)
            HStack(spacing: 8) {
                VolumeTile()
                BatteryTile()
            }
            .frame(width: 132)
            PomodoroWidget().frame(width: 196)
            TodoWidget()
        }
        .frame(height: 118)
        .padding(.top, 2)
        .padding(.bottom, 4)
    }
}

// MARK: - Media

struct MediaWidget: View {
    @ObservedObject private var np = NowPlaying.shared

    var body: some View {
        HStack(spacing: 12) {
            AlbumArtView(image: np.artwork, source: np.track?.source, size: 86, corner: 16)
            VStack(alignment: .leading, spacing: 2) {
                if let t = np.track {
                    Text(t.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    Text(t.artist).font(.system(size: 12)).foregroundStyle(Theme.secondaryText).lineLimit(1)
                    Text(t.album).font(.system(size: 11)).foregroundStyle(Theme.quaternaryText).lineLimit(1)
                    Spacer(minLength: 4)
                    GlassGroup(spacing: 6) { HStack(spacing: 2) {
                        NookIconButton(system: "backward.fill", size: 26, iconSize: 11) { np.previous() }
                        NookIconButton(system: t.playing ? "pause.fill" : "play.fill", size: 26, iconSize: 13) { np.playPause() }
                        NookIconButton(system: "forward.fill", size: 26, iconSize: 11) { np.next() }
                    } }
                    .offset(x: -6)
                } else {
                    Text(np.permissionDenied ? "Music access needed" : "Nothing playing")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.primaryText)
                    Text(np.permissionDenied ? "Allow Island in Privacy → Automation" : "Play something in Music or Spotify")
                        .font(.system(size: 11)).foregroundStyle(Theme.tertiaryText).lineLimit(2)
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.vertical, 6)
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
    }
}

// MARK: - Volume & battery

/// Tall tile filled from the bottom like a level meter.
private struct LevelTile: View {
    var icon: String
    var level: Double
    var fill: Color
    var label: String

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .bottom) {
                Color.clear
                Rectangle()
                    .fill(LinearGradient(colors: [fill.opacity(0.55), fill.opacity(0.32)], startPoint: .top, endPoint: .bottom))
                    .frame(height: g.size.height * min(max(level, 0), 1))
                    .overlay(alignment: .top) { Rectangle().fill(fill.opacity(0.9)).frame(height: 1.5) }
                VStack(spacing: 3) {
                    Image(systemName: icon).font(.system(size: 11, weight: .bold))
                    Text(label).font(.system(size: 12, weight: .semibold).monospacedDigit())
                }
                .foregroundStyle(Theme.primaryText)
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, 10)
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            // The tile is a control (volume is a slider): interactive glass, or the flat tile on black.
            .glassSurface(RoundedRectangle(cornerRadius: 18, style: .continuous), interactive: true, fallback: Theme.tile)
            .animation(.spring(duration: 0.2, bounce: 0), value: level)
        }
    }
}

struct VolumeTile: View {
    @ObservedObject private var status = SystemStatus.shared
    @State private var dragStart: Float?

    var body: some View {
        GeometryReader { g in
            LevelTile(icon: volumeIcon, level: status.muted ? 0 : Double(status.volume), fill: .white,
                      label: "\(Int((status.muted ? 0 : status.volume) * 100))%")
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    if dragStart == nil { Haptics.tap() } // touch-down
                    // Muted shows 0%, so a drag starts from 0 rather than the hidden pre-mute level.
                    let start = dragStart ?? (status.muted ? 0 : status.volume)
                    dragStart = start
                    let next = start - Float(v.translation.height / g.size.height)
                    let stepped = (next * 100).rounded() / 100
                    if Int(stepped * 100) % 10 == 0 && Int(stepped * 100) != Int(status.volume * 100) { Haptics.tick() }
                    status.setVolume(stepped)
                }.onEnded { _ in dragStart = nil })
        }
        .help("Drag to change the volume")
        .onAppear { status.attach() }
        .onDisappear { status.detach() }
    }

    private var volumeIcon: String {
        if status.muted || status.volume == 0 { return "speaker.slash.fill" }
        return status.volume < 0.34 ? "speaker.wave.1.fill" : status.volume < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

struct BatteryTile: View {
    @ObservedObject private var status = SystemStatus.shared

    var body: some View {
        let pct = status.batteryPercent
        let color: Color = status.charging ? Theme.idleBright : (pct ?? 100) <= 20 ? Theme.danger : Color(hex: 0xE8D9A8)
        LevelTile(icon: status.charging ? "battery.100.bolt" : batteryIcon(pct), level: Double(pct ?? 0) / 100,
                  fill: color, label: pct.map { "\($0)%" } ?? "—")
    }

    private func batteryIcon(_ p: Int?) -> String {
        guard let p else { return "powerplug.fill" }
        switch p {
        case ..<13: return "battery.0"
        case ..<38: return "battery.25"
        case ..<63: return "battery.50"
        case ..<88: return "battery.75"
        default: return "battery.100"
        }
    }
}

// MARK: - Pomodoro

struct PomodoroWidget: View {
    @ObservedObject private var timer = Pomodoro.shared

    /// "0m", "25m", "1h 25m".
    static func focusTotal(_ seconds: TimeInterval) -> String {
        let m = Int(seconds / 60)
        return m < 60 ? "\(m)m" : "\(m / 60)h \(m % 60)m"
    }

    var body: some View {
        VStack(spacing: 6) {
            NookSegmented(options: Pomodoro.Phase.allCases, selection: timer.phase, tint: { $0.color }, height: 28,
                          onSelect: { p in withAnimation(Theme.nookContent) { timer.select(p) } }) { p, _ in
                Text(p.title).font(.system(size: 12, weight: .semibold))
            }
            TimerRuler(minutes: timer.selectedMinutes, range: timer.phase.range, color: timer.phase.color,
                       locked: timer.isRunning || timer.isPaused) { timer.setMinutes($0) }
                .frame(height: 32)
            HStack(spacing: 6) {
                NookPillButton(title: timer.isRunning ? "Pause" : (timer.isPaused ? "Resume" : "Start Timer"),
                               tint: timer.phase.color) { timer.toggle() }
                if timer.isRunning || timer.isPaused {
                    NookIconButton(system: "arrow.counterclockwise", size: 26, iconSize: 11, tint: timer.phase.color) { timer.reset() }
                        .transition(.scale.combined(with: .opacity))
                }
                Spacer(minLength: 0)
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(TimeFormat.clock(timer.remaining(at: ctx.date)))
                        .font(.system(size: 20, weight: .semibold).monospacedDigit())
                        .foregroundStyle(timer.isRunning ? timer.phase.color : .white)
                        .contentTransition(.numericText(countsDown: true))
                }
            }
            TimelineView(.periodic(from: .now, by: 30)) { ctx in
                HStack {
                    Text("Hours focused today").foregroundStyle(Theme.tertiaryText)
                    Spacer(minLength: 4)
                    Text(Self.focusTotal(timer.focusedToday(at: ctx.date))).foregroundStyle(Theme.secondaryText)
                }
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .lineLimit(1)
            }
        }
        .animation(Theme.nookContent, value: timer.isRunning || timer.isPaused)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// Horizontal minute ruler: 11 pt per minute, numbers every 5; drag or scroll to pick.
struct TimerRuler: View {
    var minutes: Int
    var range: ClosedRange<Int>
    var color: Color
    var locked: Bool
    var onChange: (Int) -> Void

    @State private var dragBase: Int?
    private let step: CGFloat = 11

    var body: some View {
        Canvas { ctx, size in
            let mid = size.width / 2
            let lo = range.lowerBound, hi = range.upperBound
            for m in (minutes - 20)...(minutes + 20) where m >= lo - 1 && m <= hi {
                let x = mid + CGFloat(m - minutes) * step
                guard x > -step, x < size.width + step else { continue }
                let major = m % 5 == 0
                let fade = 1 - min(abs(x - mid) / mid, 1) * 0.85
                let h: CGFloat = major ? 11 : 6
                let rect = CGRect(x: x - 0.75, y: size.height - h - 2, width: 1.5, height: h)
                ctx.fill(Path(roundedRect: rect, cornerRadius: 0.75), with: .color(.white.opacity((major ? 0.55 : 0.28) * fade)))
                if major && m >= 0 {
                    ctx.draw(Text("\(m)").font(.system(size: 9, weight: .medium)).foregroundColor(.white.opacity(0.45 * fade)),
                             at: CGPoint(x: x, y: 5))
                }
            }
            let marker = CGRect(x: mid - 1.25, y: size.height - 17, width: 2.5, height: 15)
            ctx.fill(Path(roundedRect: marker, cornerRadius: 1.25), with: .color(color))
        }
        .opacity(locked ? 0.45 : 1)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 1).onChanged { v in
            guard !locked else { return }
            if dragBase == nil { Haptics.tap() } // touch-down
            let base = dragBase ?? minutes
            dragBase = base
            let next = min(max(base - Int((v.translation.width / step).rounded()), range.lowerBound), range.upperBound)
            if next != minutes { Haptics.tick(); onChange(next) }
        }.onEnded { _ in dragBase = nil })
        .animation(.spring(duration: 0.3, bounce: 0.2), value: minutes)
        .help(locked ? "Reset the timer to change its length" : "Drag to set minutes")
    }
}

// MARK: - To-dos

struct TodoWidget: View {
    @ObservedObject private var store = TodoStore.shared
    @State private var adding = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("To-dos").font(.system(size: 12, weight: .semibold)).frame(height: 24).foregroundStyle(Theme.secondaryText)
                Spacer()
                if store.openCount > 0 {
                    Text("\(store.openCount)").font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.tertiaryText)
                }
            }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(store.items) { item in TodoRow(item: item) }
                    if adding {
                        TextField("New task", text: $draft)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .focused($focused)
                            .onSubmit { store.add(draft); draft = ""; adding = false }
                            .onExitCommand { draft = ""; adding = false }
                            .padding(.leading, 22)
                    }
                }
            }
            .frame(maxHeight: .infinity)
            if !adding {
                NookPillButton(title: "Add a task", system: "plus", tint: Theme.focusOrange, height: 22) {
                    adding = true
                    // Typing needs the non-activating notch panel to be key; it hands focus back on close.
                    NSApp.windows.first { $0 is NotchPanel }?.makeKey()
                    DispatchQueue.main.async { focused = true }
                }
            }
        }
        .animation(Theme.nookContent, value: store.items)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct TodoRow: View {
    let item: TodoItem
    @State private var hover = false

    var body: some View {
        HStack(spacing: 7) {
            Button { withAnimation(Theme.nookPress) { TodoStore.shared.toggle(item) } } label: {
                ZStack {
                    Circle().strokeBorder(item.done ? Theme.focusOrange : .white.opacity(0.4), lineWidth: 1.5)
                    if item.done {
                        Circle().fill(Theme.focusOrange).padding(3).transition(.scale)
                    }
                }
                .frame(width: 14, height: 14)
            }
            .buttonStyle(NookButtonStyle(role: .plain, shape: .circle, pressScale: 0.8))
            Text(item.text)
                .font(.system(size: 12))
                .strikethrough(item.done, color: .white.opacity(0.4))
                .foregroundStyle(item.done ? Theme.quaternaryText : Theme.primaryText)
                .lineLimit(1)
            Spacer(minLength: 0)
            if hover {
                Button { TodoStore.shared.remove(item) } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.tertiaryText)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(NookButtonStyle(role: .plain, shape: .circle, pressScale: 0.8))
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}
