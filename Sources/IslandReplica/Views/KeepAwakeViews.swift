import SwiftUI

// MARK: - Header button

/// Cup in the Agents header. Opens the Keep Awake card inside the notch. Filled and orange while
/// the Mac is being kept awake; with a timer running it grows into a pill with the time left.
struct KeepAwakeButton: View {
    @Binding var open: Bool
    @ObservedObject private var awake = KeepAwake.shared

    var body: some View {
        Button { withAnimation(Theme.islandSpring) { open.toggle() } } label: {
            HStack(spacing: 5) {
                Image(systemName: awake.holding ? "cup.and.saucer.fill" : "cup.and.saucer")
                    .font(.system(size: 12, weight: .bold))
                if let end = awake.manualEnd {
                    TimelineView(.periodic(from: .now, by: 30)) { ctx in
                        Text(KeepAwakeText.short(end.timeIntervalSince(ctx.date)))
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .leading)))
                }
            }
            .foregroundStyle(awake.holding || open ? Theme.focusOrange : .white.opacity(awake.selection == .off ? 0.5 : 0.9))
            .padding(.horizontal, awake.manualEnd == nil ? 0 : 9)
            .frame(minWidth: 24, minHeight: 24)
        }
        // Neutral like its neighbours: header buttons share one glass group, so a tint would bleed into them.
        .buttonStyle(NookButtonStyle(role: .secondary, shape: .capsule, pressScale: 0.88))
        .animation(Theme.nookContent, value: awake.manualEnd)
        .help(awake.reason.map { "Keeping your Mac awake: \($0)" } ?? "Keep Awake")
        .accessibilityLabel("Keep Awake")
        .accessibilityValue(awake.holding ? (awake.reason ?? "On") : "Off")
    }
}

// MARK: - Card

/// Keep Awake, shown above the sessions when the cup is clicked: one choice, one lid switch.
struct KeepAwakePanel: View {
    var onClose: () -> Void
    @ObservedObject private var awake = KeepAwake.shared
    @ObservedObject private var helper = FanControl.shared

    private let choices: [(KeepAwake.Choice, String, String?)] = [
        (.off, "Off", nil),
        (.agents, "While agents work", "sparkles"),
        (.minutes(30), "30 min", nil),
        (.minutes(120), "2 hours", nil),
        (.always, "Always", "infinity"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            VStack(alignment: .leading, spacing: 7) {
                choiceRow
                Text(explanation)
                    .font(.system(size: 11)).foregroundStyle(Theme.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 4)
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
            lidRow
        }
        .padding(14)
        .glassSurface(RoundedRectangle(cornerRadius: 18, style: .continuous), fallback: Theme.tile)
        .animation(Theme.nookContent, value: awake.selection)
        .animation(Theme.nookContent, value: awake.holding)
    }

    // MARK: header

    private var header: some View {
        HStack(spacing: 12) {
            StatusOrb(active: awake.holding, paused: awake.pausedReason != nil)
            VStack(alignment: .leading, spacing: 2) {
                Text("Keep Awake").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.primaryText)
                TimelineView(.periodic(from: .now, by: awake.manualEnd != nil ? 1 : 30)) { ctx in
                    Text(status(at: ctx.date))
                        .font(.system(size: 11.5))
                        .foregroundStyle(awake.pausedReason != nil ? Theme.alertBright : (awake.holding ? Theme.focusOrange : Theme.secondaryText))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.tertiaryText)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(NookButtonStyle(role: .plain, shape: .circle, pressScale: 0.85))
            .help("Close")
        }
    }

    /// One plain sentence: is the Mac awake right now, and why.
    private func status(at now: Date) -> String {
        if let p = awake.pausedReason { return p }
        if let end = awake.manualEnd { return "Awake · \(KeepAwakeText.clock(end.timeIntervalSince(now))) left" }
        if awake.selection == .always { return "Awake until you turn it off" }
        if let r = awake.reason { return "Awake · \(r)" }
        return awake.selection == .agents ? "Sleeps normally until an agent starts working" : "Off · your Mac sleeps normally"
    }

    // MARK: choice

    /// Each chip has its own glass (no shared GlassGroup): in a group the selected chip's tint
    /// spreads to its neighbours, and the row must show exactly one choice.
    private var choiceRow: some View {
        HStack(spacing: 5) {
            ForEach(choices, id: \.1) { item in
                let (c, title, icon) = item
                let on = awake.selection == c
                Button { withAnimation(Theme.nookContent) { awake.choose(c) } } label: {
                    HStack(spacing: 4) {
                        if let icon { Image(systemName: icon).font(.system(size: 10, weight: .bold)) }
                        Text(title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).fixedSize()
                    }
                    .padding(.horizontal, 12)
                    // The long label keeps its natural width; the short ones share what's left.
                    .frame(maxWidth: c == .agents ? nil : .infinity)
                    .frame(height: 28)
                    .opacity(on ? 1 : 0.7)
                }
                .buttonStyle(NookButtonStyle(role: on ? .tinted(c == .off ? .white : Theme.focusOrange) : .subtle, shape: .capsule))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    private var explanation: String {
        let back = awake.base == .agents ? "While agents work" : "Off"
        switch awake.selection {
        case .off:
            return "Your Mac sleeps on its usual schedule."
        case .agents:
            return "Stays awake while Claude Code or Codex works, and \(Int(KeepAwake.grace / 60)) minutes after. The screen can still turn off."
        case .minutes:
            return "Your Mac and screen stay on, then it goes back to \(back)."
        case .always:
            return "Your Mac and screen stay on until you choose something else."
        }
    }

    // MARK: lid

    private var lidRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "laptopcomputer")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.focusOrange)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.focusOrange.opacity(0.14)))
            VStack(alignment: .leading, spacing: 1) {
                Text("Keep working with the lid closed").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.primaryText)
                Text(lidNote).font(.system(size: 11)).foregroundStyle(lidActiveNow ? Theme.focusOrange : Theme.tertiaryText).lineLimit(1)
            }
            Spacer(minLength: 8)
            NookSwitch(isOn: Binding(get: { awake.lidClosed }, set: { on in
                awake.lidClosed = on
                if on, helper.helper != .ready, helper.helper != .installing { helper.installHelper() }
            }), label: "Keep working with the lid closed")
        }
        .opacity(awake.selection == .off ? 0.5 : 1)
        .disabled(awake.selection == .off)
    }

    private var lidActiveNow: Bool { awake.lidClosed && awake.lidActive }

    private var lidNote: String {
        if awake.selection == .off { return "Choose a Keep Awake option first" }
        guard awake.lidClosed else { return "Only while plugged in. Closing the lid normally sleeps the Mac." }
        switch helper.helper {
        case .installing: return "Waiting for your password…"
        case .notInstalled, .outdated: return "Needs a one-time setup (asks for your password)"
        case .ready:
            if awake.lidActive { return "On now · safe to close the lid" }
            if !KeepAwake.powerState().onAC { return "Plug in to use it" }
            return awake.selection == .agents ? "Turns on while an agent works" : "Starting…"
        }
    }
}

// MARK: - Pieces

/// Cup in a circle that glows orange while the Mac is held awake.
private struct StatusOrb: View {
    var active: Bool
    var paused: Bool
    var body: some View {
        let tint = paused ? Theme.alertBright : Theme.focusOrange
        ZStack {
            Circle().fill(active ? tint.opacity(0.22) : Color.white.opacity(0.08))
            Circle().strokeBorder(active ? tint.opacity(0.55) : Color.white.opacity(0.12), lineWidth: 1)
            Image(systemName: active ? "cup.and.saucer.fill" : "cup.and.saucer")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(active ? tint : Theme.secondaryText)
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: 38, height: 38)
        .shadow(color: active ? tint.opacity(0.45) : .clear, radius: 8)
    }
}

enum KeepAwakeText {
    /// "1:59:12" / "4:05".
    static func clock(_ s: TimeInterval) -> String { TimeFormat.clock(max(0, s)) }
    /// "2h", "1h 20m", "45m".
    static func short(_ s: TimeInterval) -> String {
        let m = max(1, Int((s / 60).rounded(.up)))
        if m < 60 { return "\(m)m" }
        return m % 60 == 0 ? "\(m / 60)h" : "\(m / 60)h \(m % 60)m"
    }
}

/// Small cup on the closed notch while the Mac is being kept awake.
struct KeepAwakeWingGlyph: View {
    @ObservedObject private var awake = KeepAwake.shared
    var body: some View {
        if awake.holding {
            Image(systemName: "cup.and.saucer.fill")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(Theme.focusOrange.opacity(0.9))
                .help(awake.reason.map { "Keeping your Mac awake: \($0)" } ?? "Keeping your Mac awake")
                .transition(.scale(scale: 0.5).combined(with: .opacity))
        }
    }
}
