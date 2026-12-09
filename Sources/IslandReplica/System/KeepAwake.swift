import Combine
import Foundation
import IOKit.ps
import IOKit.pwr_mgt

/// Keeps the Mac from sleeping. One choice is active at a time, so what you pick is exactly what
/// happens:
///
/// - **Off**: the Mac sleeps normally.
/// - **While agents work**: no idle sleep while Claude Code or Codex works, plus a short grace
///   period after. The screen can still turn off.
/// - **30 min / 2 hours / Always**: the Mac and the screen stay on. A timer then returns to Off or
///   While agents work, whichever was chosen before.
///
/// **With the lid closed** applies to whichever choice is keeping the Mac awake, only on power. It
/// goes through the root helper (`pmset disablesleep`), which turns lid sleep back on if Island quits.
final class KeepAwake: ObservableObject {
    static let shared = KeepAwake()

    /// What the user picked.
    enum Choice: Hashable {
        case off
        case agents
        case minutes(Int)
        case always
    }

    /// The lasting choice (Off or While agents work), remembered across launches. Timers and
    /// Always sit on top of it and fall back to it.
    @Published private(set) var base: Choice
    /// A timer or Always, if one is running.
    @Published private(set) var manual: Choice?
    /// When the running timer ends.
    @Published private(set) var manualEnd: Date?
    /// Keep working with the lid closed (on power) while awake.
    @Published var lidClosed: Bool { didSet { UserDefaults.standard.set(lidClosed, forKey: "keepAwakeLidClosed"); evaluate() } }

    /// Island currently holds the Mac awake.
    @Published private(set) var holding = false
    /// Why, in a few words ("Claude is working", "29:48 left").
    @Published private(set) var reason: String?
    /// Lid-closed mode is in effect right now (on power, helper running).
    @Published private(set) var lidActive = false
    /// Set when a safety rule stopped Island from holding the Mac awake.
    @Published private(set) var pausedReason: String?

    /// What the card shows as selected.
    var selection: Choice { manual ?? base }

    /// After the last agent stops, stay awake a little longer so a follow-up turn isn't cut off.
    static let grace: TimeInterval = 3 * 60
    /// Below this on battery, let the Mac sleep no matter what.
    static let minBattery = 10

    private var systemAssertion: IOPMAssertionID = 0
    private var displayAssertion: IOPMAssertionID = 0
    private var assertionName = ""
    private var lastBusy: Date?
    private var busyNames: [String] = []
    private var timer: Timer?
    private var expiryTimer: Timer?
    private var bag = Set<AnyCancellable>()

    private init() {
        let d = UserDefaults.standard
        if let raw = d.string(forKey: "keepAwakeMode") {
            base = raw == "off" ? .off : .agents
        } else {
            // Earlier versions stored a separate on/off switch for agents.
            base = (d.object(forKey: "keepAwakeForAgents") as? Bool ?? true) ? .agents : .off
        }
        lidClosed = d.bool(forKey: "keepAwakeLidClosed")
    }

    func start(store: SessionStore) {
        store.$sessions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] sessions in self?.sessionsChanged(Array(sessions.values)) }
            .store(in: &bag)
        // Battery level and the grace period are time-based; check twice a minute.
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.evaluate() }
        timer?.tolerance = 5
        // Plugging in or unplugging changes what's allowed (lid-closed needs power): react at once.
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            Unmanaged<KeepAwake>.fromOpaque(ctx).takeUnretainedValue().evaluate()
        }, ctx)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
        }
        // Start lid-closed mode as soon as the helper finishes installing, not on the next tick.
        FanControl.shared.$helper
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.evaluate() }
            .store(in: &bag)
    }

    // MARK: choosing

    func choose(_ c: Choice) {
        expiryTimer?.invalidate(); expiryTimer = nil
        switch c {
        case .off, .agents:
            base = c
            manual = nil
            manualEnd = nil
            UserDefaults.standard.set(c == .off ? "off" : "agents", forKey: "keepAwakeMode")
        case .always:
            manual = .always
            manualEnd = nil
        case .minutes(let m):
            start(seconds: TimeInterval(m * 60), as: c)
        }
        evaluate()
    }

    /// Debug/testing: a short timer.
    func startTestTimer(seconds: TimeInterval) {
        expiryTimer?.invalidate()
        start(seconds: seconds, as: .minutes(0))
        evaluate()
    }

    private func start(seconds: TimeInterval, as c: Choice) {
        manual = c
        let end = Date().addingTimeInterval(seconds)
        manualEnd = end
        // End exactly on time rather than at the next 30-second check.
        expiryTimer = Timer.scheduledTimer(withTimeInterval: seconds + 0.2, repeats: false) { [weak self] _ in self?.evaluate() }
    }

    // MARK: evaluation

    private func sessionsChanged(_ sessions: [AgentSession]) {
        let busy = sessions.filter { $0.status.isActive || $0.runningSubagents > 0 }
        busyNames = Array(Set(busy.map(\.agentName))).sorted()
        if !busy.isEmpty { lastBusy = Date() }
        evaluate()
    }

    func evaluate() {
        let now = Date()
        if let end = manualEnd, end <= now { manual = nil; manualEnd = nil }

        var why: String?
        var screen = false
        switch selection {
        case .always:
            why = "Until you turn it off"; screen = true
        case .minutes:
            why = manualEnd.map { "\(Self.remaining($0.timeIntervalSince(now))) left" }; screen = true
        case .agents:
            if !busyNames.isEmpty {
                why = "\(Self.list(busyNames)) \(busyNames.count == 1 ? "is" : "are") working"
            } else if let last = lastBusy, now.timeIntervalSince(last) < Self.grace {
                why = "An agent just finished"
            }
        case .off:
            break
        }

        let power = Self.powerState()
        if why != nil, !power.onAC, let pct = power.percent, pct <= Self.minBattery {
            pausedReason = "Battery at \(pct)%, letting the Mac sleep"
            why = nil
        } else {
            pausedReason = nil
        }

        apply(holding: why != nil, screen: screen && why != nil, reason: why)
        // Lid-closed only on power: a closed, awake laptop on battery is how one cooks in a bag.
        setLid(why != nil && lidClosed && power.onAC)
    }

    private func apply(holding wants: Bool, screen: Bool, reason: String?) {
        if self.reason != reason { self.reason = reason }
        let name = "Island: \(reason ?? "keeping the Mac awake")"
        if wants, systemAssertion == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn), name as CFString, &systemAssertion)
            assertionName = name
        }
        if screen, displayAssertion == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn), name as CFString, &displayAssertion)
        }
        if !wants, systemAssertion != 0 { IOPMAssertionRelease(systemAssertion); systemAssertion = 0 }
        if !screen, displayAssertion != 0 { IOPMAssertionRelease(displayAssertion); displayAssertion = 0 }
        // Keep the name macOS shows (pmset -g assertions) in step with the reason, minus the countdown.
        let stable = reason?.hasSuffix(" left") == true ? "Island: keeping the Mac awake for a while" : name
        if systemAssertion != 0, stable != assertionName {
            IOPMAssertionSetProperty(systemAssertion, kIOPMAssertionNameKey as CFString, stable as CFString)
            if displayAssertion != 0 { IOPMAssertionSetProperty(displayAssertion, kIOPMAssertionNameKey as CFString, stable as CFString) }
            assertionName = stable
        }
        if holding != wants { holding = wants }
    }

    // MARK: lid

    private var lidWanted = false
    private var lidPending = false
    private var lidConfirmedAt: Date?
    private var lidFailedAt: Date?

    /// Asks the helper for lid-closed mode, at most one request in flight. While on, the request is
    /// repeated every ~30 s (the helper treats a repeat as a no-op), so a helper that restarted and
    /// dropped the setting gets it back. A failure waits a minute before trying again.
    private func setLid(_ on: Bool) {
        lidWanted = on
        let helper = FanControl.shared
        guard on else {
            guard lidActive || lidPending else { return }
            lidActive = false
            lidConfirmedAt = nil
            if !lidPending { helper.holdLidAwake(false) { _ in } } // else: the reply handler releases it
            return
        }
        guard helper.helper == .ready else { lidActive = false; return }
        guard !lidPending else { return }
        let now = Date()
        if let failed = lidFailedAt, now.timeIntervalSince(failed) < 60 { return }
        if lidActive, let confirmed = lidConfirmedAt, now.timeIntervalSince(confirmed) < 25 { return }
        lidPending = true
        helper.holdLidAwake(true) { [weak self] ok in
            guard let self else { return }
            self.lidPending = false
            self.lidFailedAt = ok ? nil : Date()
            self.lidConfirmedAt = ok ? Date() : nil
            self.lidActive = ok
            // Turned off while the request was in flight: undo it now.
            if ok, !self.lidWanted { self.setLid(false) }
        }
    }

    // MARK: helpers

    static func powerState() -> (onAC: Bool, percent: Int?) {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return (true, nil) }
        let onAC = (IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String?) == kIOPSACPowerValue
        guard let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return (onAC, nil) }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return (onAC, Int((Double(cur) / Double(max) * 100).rounded()))
        }
        return (onAC, nil) // desktop Mac: no battery
    }

    static func remaining(_ s: TimeInterval) -> String {
        let m = max(1, Int((s / 60).rounded(.up)))
        return m < 60 ? "\(m) min" : (m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min")
    }

    private static func list(_ names: [String]) -> String {
        names.count <= 2 ? names.joined(separator: " and ") : "\(names.count) agents"
    }
}
