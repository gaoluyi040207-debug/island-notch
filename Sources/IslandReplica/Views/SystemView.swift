import SwiftUI

/// The System section: how hard the Mac is working, in plain words first and numbers second.
/// Layout: one-sentence verdict, four gauges (processor, graphics, memory, fans), then what's using
/// the most, a few extra readings, and fan control.
struct SystemView: View {
    @ObservedObject private var m = SystemMonitor.shared
    @ObservedObject private var fans = FanControl.shared
    @ObservedObject private var settings = AppSettings.shared
    @State private var explain = UserDefaults.standard.bool(forKey: "systemExplain")

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                StatusBanner(verdict: verdict)
                Button { withAnimation(Theme.nookContent) { explain.toggle() }; UserDefaults.standard.set(explain, forKey: "systemExplain") } label: {
                    Label(explain ? "Hide tips" : "What do these mean?", systemImage: explain ? "lightbulb.fill" : "lightbulb")
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 10).frame(height: 26)
                }
                .buttonStyle(NookButtonStyle(role: explain ? .tinted(Theme.focusOrange) : .subtle, shape: .capsule))
                .help("Show a short explanation under every reading")
            }
            HStack(alignment: .top, spacing: 8) {
                cpuTile
                gpuTile
                memoryTile
                fanTile
            }
            .fixedSize(horizontal: false, vertical: true) // every tile in a row as tall as the tallest
            HStack(alignment: .top, spacing: 8) {
                TopAppsCard(apps: m.topApps, explain: explain).frame(width: 232)
                ExtrasCard(m: m, explain: explain).frame(width: 176)
                FanControlCard(fans: fans, hasFans: !m.fans.isEmpty, explain: explain)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 2)
        .padding(.bottom, 4)
        .animation(Theme.nookContent, value: explain)
        .onAppear { m.attach(); fans.refreshHelperState() }
        .onDisappear { m.detach() }
    }

    // MARK: tiles

    private var cpuTile: some View {
        GaugeTile(title: "Processor", icon: "cpu", value: m.cpu, valueText: pct(m.cpu),
                  word: Words.load(m.cpu), history: m.cpuHistory, tint: Theme.workBright,
                  footer: m.cpuTemp.map { "\(temp($0)) · \(Words.heat($0).text)" }, footerColor: m.cpuTemp.map { Words.heat($0).color },
                  tip: "How busy your Mac's brain is. Short spikes are normal. If it stays high, check \u{201C}Using the most\u{201D}.",
                  explain: explain)
    }

    private var gpuTile: some View {
        GaugeTile(title: "Graphics", icon: "rectangle.3.group", value: m.gpu ?? 0, valueText: m.gpu.map(pct) ?? "—",
                  word: m.gpu.map(Words.load) ?? ("Not available", Theme.tertiaryText), history: m.gpuHistory, tint: Theme.explore,
                  footer: m.gpuTemp.map { "\(temp($0)) · \(Words.heat($0).text)" }, footerColor: m.gpuTemp.map { Words.heat($0).color },
                  tip: "Draws your screen, video, games and some AI work. High while gaming or editing video is expected.",
                  explain: explain)
    }

    private var memoryTile: some View {
        let used = m.memTotal > 0 ? m.memUsed / m.memTotal : 0
        let w = Words.pressure(m.pressure)
        let swap = m.swapUsed > 512 * 1_048_576 ? "\(bytes(m.swapUsed)) borrowed from disk" : nil
        return GaugeTile(title: "Memory", icon: "memorychip", value: used, valueText: bytes(m.memUsed),
                         valueCaption: "of \(bytes(m.memTotal))", word: w, history: nil, tint: w.color,
                         footer: swap ?? "\(Int((used * 100).rounded()))% in use", footerColor: swap == nil ? nil : Theme.alertBright,
                         tip: "Space for open apps (RAM). A full bar is fine; macOS uses spare memory to speed things up. Only \u{201C}Getting tight\u{201D} or \u{201C}Running low\u{201D} means you should quit something.",
                         explain: explain)
    }

    private var fanTile: some View {
        let list = m.fans
        guard !list.isEmpty else {
            return GaugeTile(title: "Fans", icon: "fan", value: 0, valueText: "None",
                             word: ("Silent", Theme.idleBright), history: nil, tint: Theme.idleBright,
                             footer: "This Mac cools without fans", footerColor: nil,
                             tip: "Your Mac has no fans. When it gets hot it slows down slightly to cool off, which is normal.",
                             explain: explain)
        }
        let rpm = list.map(\.rpm).reduce(0, +) / Double(list.count)
        let level = list.map(\.level).reduce(0, +) / Double(list.count)
        let modeText: String = {
            switch fans.mode {
            case .auto: return "Controlled by macOS"
            case .max: return "Set to Max by you"
            case .custom(let l): return "Set to \(Int(l * 100))% by you"
            }
        }()
        return GaugeTile(title: list.count > 1 ? "Fans (\(list.count))" : "Fan", icon: "fan", value: level,
                         valueText: rpm < 1 ? "Off" : "\(Int(rpm).formatted())", valueCaption: rpm < 1 ? nil : "rpm",
                         word: Words.fan(level, spinning: rpm >= 1), history: nil, tint: Theme.question,
                         footer: modeText, footerColor: fans.mode == .auto ? nil : Theme.focusOrange,
                         tip: "Spin faster to cool your Mac. Off or slow is normal when it's cool. RPM means turns per minute.",
                         explain: explain)
    }

    // MARK: verdict

    private var verdict: (text: String, color: Color, icon: String) {
        let top = m.topApps.first?.name
        switch m.thermal {
        case .critical, .serious:
            return ("Your Mac is hot and is slowing itself down to cool off.", Theme.danger, "thermometer.high")
        default: break
        }
        if m.pressure == .critical { return ("Memory is running out. Quit apps or tabs you aren't using.", Theme.danger, "memorychip") }
        if m.pressure == .warning { return ("Memory is getting tight. Closing unused apps will help.", Theme.alertBright, "memorychip") }
        if m.cpu > 0.85 { return ("Your Mac is working hard\(top.map { ". \($0) is using the most" } ?? "").", Theme.alertBright, "flame") }
        if m.thermal == .fair { return ("Your Mac is warm but running at full speed.", Theme.alertBright, "thermometer.medium") }
        return ("All good. Your Mac is running smoothly.", Theme.idleBright, "checkmark.seal.fill")
    }

    // MARK: formatting

    private func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
    private func temp(_ c: Double) -> String {
        settings.useFahrenheit ? "\(Int((c * 9 / 5 + 32).rounded()))°F" : "\(Int(c.rounded()))°C"
    }
}

func bytes(_ b: Double) -> String {
    let gb = b / 1_073_741_824
    if gb >= 100 { return "\(Int(gb.rounded())) GB" }
    if gb >= 1 { return String(format: "%.1f GB", gb) }
    return "\(Int((b / 1_048_576).rounded())) MB"
}

func rate(_ bps: Double) -> String {
    if bps >= 1_048_576 { return String(format: "%.1f MB/s", bps / 1_048_576) }
    if bps >= 1024 { return "\(Int(bps / 1024)) KB/s" }
    return "\(Int(bps)) B/s"
}

/// Plain-language labels for the numbers.
enum Words {
    static func load(_ v: Double) -> (text: String, color: Color) {
        switch v {
        case ..<0.25: return ("Relaxed", Theme.idleBright)
        case ..<0.6: return ("Busy", Theme.workBright)
        case ..<0.9: return ("Working hard", Theme.alertBright)
        default: return ("Maxed out", Theme.danger)
        }
    }

    /// Apple Silicon chips routinely sit at 90–100 °C under heavy load; only past that is it worth a warning.
    static func heat(_ c: Double) -> (text: String, color: Color) {
        switch c {
        case ..<50: return ("Cool", Theme.idleBright)
        case ..<75: return ("Warm", Theme.secondaryText)
        case ..<95: return ("Hot (normal under load)", Theme.alertBright)
        default: return ("Very hot", Theme.danger)
        }
    }

    static func pressure(_ p: SystemMonitor.Pressure) -> (text: String, color: Color) {
        switch p {
        case .normal: return ("Plenty free", Theme.idleBright)
        case .warning: return ("Getting tight", Theme.alertBright)
        case .critical: return ("Running low", Theme.danger)
        }
    }

    static func fan(_ level: Double, spinning: Bool) -> (text: String, color: Color) {
        guard spinning else { return ("Off", Theme.idleBright) }
        switch level {
        // Apple Silicon fans idle around a quarter of their range, so that still counts as quiet.
        case ..<0.35: return ("Quiet", Theme.idleBright)
        case ..<0.65: return ("Audible", Theme.questionBright)
        case ..<0.9: return ("Loud", Theme.alertBright)
        default: return ("Full speed", Theme.alertBright)
        }
    }
}

// MARK: - Pieces

private struct StatusBanner: View {
    var verdict: (text: String, color: Color, icon: String)
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: verdict.icon).font(.system(size: 12, weight: .bold)).foregroundStyle(verdict.color)
            Text(verdict.text)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Theme.primaryText)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .frame(maxWidth: .infinity)
        .glassSurface(Capsule(), tint: verdict.color.opacity(0.18), fallback: verdict.color.opacity(0.12))
    }
}

private struct GaugeTile: View {
    var title: String
    var icon: String
    var value: Double
    var valueText: String
    var valueCaption: String? = nil
    var word: (text: String, color: Color)
    var history: [Double]?
    var tint: Color
    var footer: String?
    var footerColor: Color?
    var tip: String
    var explain: Bool

    var body: some View {
        NookTile(padding: 11) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: icon).font(.system(size: 11, weight: .bold)).foregroundStyle(tint).frame(width: 14)
                    Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.secondaryText)
                    Spacer(minLength: 0)
                    Text(word.text).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(word.color).lineLimit(1)
                }
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(valueText)
                        .font(.system(size: 22, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.primaryText)
                    if let valueCaption {
                        Text(valueCaption).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.tertiaryText)
                    }
                }
                Group {
                    if let history, history.count > 1 {
                        Sparkline(values: history, color: tint).frame(height: 24)
                    } else {
                        LevelBar(value: value, color: tint).frame(height: 6).padding(.vertical, 9)
                    }
                }
                if let footer {
                    Text(footer).font(.system(size: 10.5, weight: .medium)).foregroundStyle(footerColor ?? Theme.tertiaryText).lineLimit(1)
                }
                if explain {
                    Text(tip).font(.system(size: 10.5)).foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .help(tip)
        .accessibilityElement(children: .combine)
    }
}

private struct LevelBar: View {
    var value: Double
    var color: Color
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.1))
                Capsule().fill(color).frame(width: max(4, g.size.width * min(max(value, 0), 1)))
            }
        }
    }
}

/// Last minute of samples, newest on the right.
private struct Sparkline: View {
    var values: [Double]
    var color: Color
    private let slots = 60

    var body: some View {
        GeometryReader { g in
            let step = g.size.width / CGFloat(slots - 1)
            let start = CGFloat(slots - values.count) * step
            let pts = values.enumerated().map { i, v in
                CGPoint(x: start + CGFloat(i) * step, y: g.size.height * (1 - CGFloat(min(max(v, 0), 1))) )
            }
            ZStack {
                Path { p in
                    guard let first = pts.first, let last = pts.last else { return }
                    p.move(to: CGPoint(x: first.x, y: g.size.height))
                    pts.forEach { p.addLine(to: $0) }
                    p.addLine(to: CGPoint(x: last.x, y: g.size.height))
                    p.closeSubpath()
                }
                .fill(LinearGradient(colors: [color.opacity(0.35), color.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                Path { p in p.addLines(pts) }
                    .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
        }
    }
}

private struct TopAppsCard: View {
    var apps: [SystemMonitor.AppUsage]
    var explain: Bool
    var body: some View {
        NookTile(padding: 11) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Using the most").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.secondaryText)
                if apps.isEmpty {
                    Text("Nothing is busy right now.").font(.system(size: 11.5)).foregroundStyle(Theme.tertiaryText)
                        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                } else {
                    ForEach(apps) { a in
                        HStack(spacing: 6) {
                            AppIcon(pid: a.id)
                            Text(a.name).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.primaryText).lineLimit(1)
                            Spacer(minLength: 4)
                            Text("\(Int(a.cpu.rounded()))%").font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(a.cpu >= 90 ? Theme.alertBright : Theme.secondaryText)
                        }
                        .help("\(a.name) is using \(Int(a.cpu.rounded()))% of the processor. 100% is one full core.")
                    }
                }
                if explain {
                    Text("Apps using the processor right now. 100% means one full core; your Mac has \(ProcessInfo.processInfo.activeProcessorCount) cores.")
                        .font(.system(size: 10.5)).foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct AppIcon: View {
    var pid: pid_t
    var body: some View {
        Group {
            if let icon = SystemMonitor.appIcon(pid) {
                Image(nsImage: icon).resizable()
            } else {
                Image(systemName: "gearshape.fill").font(.system(size: 9)).foregroundStyle(Theme.tertiaryText)
            }
        }
        .frame(width: 15, height: 15)
    }
}

private struct ExtrasCard: View {
    @ObservedObject var m: SystemMonitor
    var explain: Bool
    var body: some View {
        NookTile(padding: 11) {
            VStack(alignment: .leading, spacing: 7) {
                row("bolt.fill", "Power", m.power.map { String(format: "%.1f W", $0) } ?? "—",
                    tip: "How much electricity your Mac is using right now, in watts. Lower means longer battery life.")
                row("arrow.up.arrow.down", "Network", "↓ \(rate(m.netDown))  ↑ \(rate(m.netUp))",
                    tip: "Download (↓) and upload (↑) speed right now.")
                row("internaldrive.fill", "Storage", m.diskFree.map { "\(bytes($0)) free" } ?? "—",
                    tip: "Free space on your main disk. Keep at least 10–20 GB free so macOS can update and run smoothly.")
                if explain {
                    Text("Hover any reading for more detail.").font(.system(size: 10.5)).foregroundStyle(Theme.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ icon: String, _ title: String, _ value: String, tip: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Image(systemName: icon).frame(width: 14)
                Text(title)
            }
            .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.tertiaryText)
            Text(value).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.primaryText).lineLimit(1)
        }
        .help(tip)
    }
}

private struct FanControlCard: View {
    @ObservedObject var fans: FanControl
    var hasFans: Bool
    var explain: Bool
    @State private var custom: Double = 0.5

    var body: some View {
        NookTile(padding: 11) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Fan control").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.secondaryText)
                    Spacer()
                    if fans.helper == .installing { ProgressView().controlSize(.mini) }
                }
                if !hasFans {
                    Text("This Mac has no fans to control.").font(.system(size: 11.5)).foregroundStyle(Theme.tertiaryText)
                } else {
                    NookSegmented(options: [FanControl.Mode.auto, .max], selection: isCustom ? nil : fans.mode,
                                  tint: { $0 == .auto ? Theme.idle : Theme.focusOrange }, height: 32, expand: true,
                                  onSelect: { fans.set($0) }) { mode, _ in
                        Label(mode == .auto ? "Auto" : "Max", systemImage: mode == .auto ? "a.circle.fill" : "wind")
                            .font(.system(size: 12, weight: .semibold))
                            .help(mode == .auto ? "Let macOS balance noise and heat."
                                                : "One click: every fan at full speed for the most cooling. Louder.")
                    }
                    .disabled(fans.helper == .installing)
                    HStack(spacing: 8) {
                        Image(systemName: "fan").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.tertiaryText)
                        SpeedBar(value: $custom, active: isCustom) { fans.set(.custom($0)) }
                            .frame(height: 18)
                        Text("\(Int(custom * 100))%").font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(isCustom ? Theme.primaryText : Theme.tertiaryText).frame(width: 34, alignment: .trailing)
                    }
                    .help("Drag to pick your own fan speed. 0% is the slowest safe speed, 100% is full speed.")
                    Text(status).font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(fans.problem == nil ? Theme.tertiaryText : Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                    if explain {
                        Text("Auto lets macOS balance noise and heat, which is right for most people. Max helps during long exports, games or on a hot day.")
                            .font(.system(size: 10.5)).foregroundStyle(Theme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { if case .custom(let l) = fans.mode { custom = l } }
    }

    private var isCustom: Bool { if case .custom = fans.mode { return true }; return false }

    private var status: String {
        if let p = fans.problem { return p }
        switch fans.helper {
        case .installing: return "Waiting for your password…"
        case .notInstalled: return "First time: macOS asks for your password once to let Island change fan speed."
        case .outdated: return "Island was updated. Pick a mode to refresh fan control (asks for your password)."
        case .ready:
            switch fans.mode {
            case .auto: return "macOS is in charge (recommended)."
            case .max: return "Full speed. Back to Auto when Island quits."
            case .custom: return "Your speed. Back to Auto when Island quits."
            }
        }
    }
}

/// Drag (or click) to pick a fan speed; applies when the finger lifts. Ticks every 10%.
private struct SpeedBar: View {
    @Binding var value: Double
    var active: Bool
    var onCommit: (Double) -> Void
    @State private var dragging = false

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.1)).frame(height: 6)
                Capsule().fill(active || dragging ? Theme.focusOrange : Color.white.opacity(0.35))
                    .frame(width: max(6, w * value), height: 6)
                Circle().fill(.white).frame(width: 14, height: 14)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .offset(x: (w - 14) * value)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                if !dragging { dragging = true; Haptics.tap() }
                let next = min(max(v.location.x / max(w, 1), 0), 1)
                if Int(next * 10) != Int(value * 10) { Haptics.tick() }
                value = (next * 100).rounded() / 100
            }.onEnded { _ in
                dragging = false
                onCommit(value)
            })
        }
        .accessibilityElement()
        .accessibilityLabel("Fan speed")
        .accessibilityValue("\(Int(value * 100)) percent")
        .accessibilityAdjustableAction { dir in
            value = min(max(value + (dir == .increment ? 0.1 : -0.1), 0), 1)
            onCommit(value)
        }
    }
}
