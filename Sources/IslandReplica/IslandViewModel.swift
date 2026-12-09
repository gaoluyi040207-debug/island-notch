import AppKit
import Combine
import SwiftUI

/// Presentation state for the island: collapsed/expanded, reveals, glow, keyboard selection.
final class IslandViewModel: ObservableObject {
    enum Reason: Equatable { case hover, click, interaction, completion(String), switcher, drop }

    @Published private(set) var isExpanded = false
    @Published private(set) var reason: Reason?
    @Published var contentHeight: CGFloat = 120
    /// Measured width of the tab bar under the open notch; the window's hit area follows it.
    var tabBarWidth: CGFloat = 360
    @Published var selectedIndex: Int?
    @Published private(set) var glowColor: Color?
    @Published var isHidden = false
    @Published var muted = false
    @Published var hoveringIsland = false
    /// Pointer is pressed on the collapsed notch (squash feedback).
    @Published var pressing = false
    /// A file drag is over the notch: show the drop zones instead of the current section.
    @Published private(set) var fileDragActive = false
    /// Which drop zone a file drag over the island would land in (nil when not over it).
    @Published var dropHover: DropZoneKind?
    /// Center of the island view, splitting the Tray and AirDrop drop zones. The drop delegate reads it
    /// live from here, so it never works from a width captured before layout.
    var dropMidX: CGFloat = 0
    /// Section shown when the notch opens; remembered across launches.
    /// The Keep Awake card is open at the top of Agents (closes with the notch).
    @Published var showKeepAwake = false
    @Published var tab: NookTab = NookTab(rawValue: UserDefaults.standard.string(forKey: "nookTab") ?? "") ?? .nook {
        didSet { UserDefaults.standard.set(tab.rawValue, forKey: "nookTab") }
    }

    // Notch geometry (points)
    @Published var notchWidth: CGFloat = 185
    @Published var notchHeight: CGFloat = 32
    @Published var hasNotch = true
    /// The display the island is on (set by the window controller).
    var islandScreen: NSScreen?

    let store: SessionStore
    let settings = AppSettings.shared
    var onExpandedChanged: ((Bool) -> Void)?
    var openSettings: (() -> Void)?

    private var hoverTimer: Timer?
    private var collapseTimer: Timer?
    private var dwellTimer: Timer?
    private var glowTimer: Timer?
    private var bag = Set<AnyCancellable>()

    init(store: SessionStore) {
        self.store = store
        store.onInteractionArrived = { [weak self] p in self?.interactionArrived(p) }
        store.onCompletion = { [weak self] s in self?.completionArrived(s) }
        store.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.reconcile() }
        }.store(in: &bag)
        settings.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        UsageReader.shared.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.objectWillChange.send() }
        }.store(in: &bag)
        // Music and the timer change what the collapsed notch shows.
        Publishers.Merge3(NowPlaying.shared.$track.map { $0?.playing }.removeDuplicates().map { _ in () },
                          Pomodoro.shared.$endDate.map { _ in () },
                          Pomodoro.shared.$pausedRemaining.map { _ in () })
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                guard let self else { return }
                withAnimation(Theme.nookOpen) { self.objectWillChange.send() }
            }.store(in: &bag)
    }

    // MARK: derived

    var sessions: [AgentSession] { store.orderedSessions }

    var topSession: AgentSession? { sessions.first }

    var aggregateMood: PetMood {
        guard let s = topSession else { return .done }
        if s.unreadCompletion && !s.status.needsAttention && !s.status.isActive { return .done }
        return s.status.mood
    }

    var hasAttention: Bool { store.pending.contains { $0.isBlocking } || sessions.contains { $0.status.needsAttention } }

    /// The usage window closest to its limit, for the collapsed island (5h vs 7d).
    var collapsedUsage: UsageWindow? {
        guard settings.showUsage, settings.showUsageCollapsed,
              let windows = UsageReader.shared.snapshot?.windows, !windows.isEmpty else { return nil }
        return windows.max { $0.usedPercent < $1.usedPercent }
    }

    /// What the collapsed notch's wings show (NotchNook "live activities").
    enum LiveActivity: Equatable { case agents, timer, music }

    /// Agents that are working or need you win; then a running timer, then music; idle agents last.
    var liveActivity: LiveActivity? {
        if sessions.contains(where: { $0.status.isActive || $0.status.needsAttention || $0.unreadCompletion }) || hasAttention {
            return .agents
        }
        if Pomodoro.shared.isRunning || Pomodoro.shared.isPaused { return .timer }
        if NowPlaying.shared.track?.playing == true { return .music }
        return sessions.isEmpty ? nil : .agents
    }

    var wingWidth: CGFloat {
        switch liveActivity {
        case nil: return 0
        case .music: return 38
        case .timer: return 62
        case .agents:
            let usage: CGFloat = collapsedUsage == nil ? 0 : 52
            return (settings.layout == .clean ? 42 : 150) + usage
        }
    }

    var collapsedSize: CGSize {
        CGSize(width: notchWidth + wingWidth * 2, height: notchHeight)
    }

    var expandedSize: CGSize {
        let w = fileDragActive ? 520 : (tab.width ?? CGFloat(settings.panelWidth))
        return CGSize(width: max(w, collapsedSize.width + 40),
                      height: min(max(contentHeight, notchHeight + 60), CGFloat(settings.maxPanelHeight)))
    }

    var currentSize: CGSize { isExpanded ? expandedSize : collapsedSize }

    /// Gap + tab bar + margin below the open notch.
    static let tabBarSpace: CGFloat = 10 + 34 + 16
    var showsTabBar: Bool { isExpanded && !fileDragActive }

    /// Whether the island should draw at all (auto-hide when idle).
    var islandVisible: Bool {
        if isHidden { return false }
        let timerOrMusic = Pomodoro.shared.isRunning || Pomodoro.shared.isPaused || NowPlaying.shared.track?.playing == true
        let agentsIdle = !hasAttention && sessions.allSatisfy { !$0.status.isActive && !$0.status.needsAttention && !$0.unreadCompletion }
        if settings.autoHideWhenIdle && !timerOrMusic && agentsIdle && !isExpanded {
            return false
        }
        return true
    }

    // MARK: hover / click

    func hoverChanged(_ inside: Bool) {
        hoveringIsland = inside
        if inside {
            engage()
            collapseTimer?.invalidate()
            dwellTimer?.invalidate() // keep a reveal open while the pointer is on it
            guard !isExpanded, settings.expandOnHover else { return }
            hoverTimer?.invalidate()
            hoverTimer = Timer.scheduledTimer(withTimeInterval: settings.hoverDelay, repeats: false) { [weak self] _ in
                guard let self, self.hoveringIsland else { return }
                self.expand(.hover)
            }
        } else {
            hoverTimer?.invalidate()
            // An approval that opened on its own only holds shortcuts while the pointer is on it;
            // once the user goes back to another app, Esc/⌘Y must reach that app again.
            if engaged, reason == .interaction {
                engaged = false
                onExpandedChanged?(true)
            }
            guard isExpanded, settings.autoCollapseOnLeave else { return }
            // Typing in the notch (a to-do) keeps it open until the user clicks away or presses Esc.
            if let panel = NSApp.keyWindow as? NotchPanel, panel.firstResponder is NSTextView { return }
            if reason == .interaction && store.pending.contains(where: \.isBlocking) { return }
            if case .completion = reason { scheduleDwellCollapse(after: 1.2); return }
            if reason == .switcher || reason == .drop { return }
            collapseTimer?.invalidate()
            // A short grace period, so slipping just past the edge doesn't close the notch.
            collapseTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
                self?.collapse()
            }
        }
    }

    func clickedIsland() {
        if !isExpanded { expand(.click) } else { engage() }
    }

    func outsideClick() {
        guard isExpanded, settings.dismissOnOutsideClick else { return }
        if reason == .interaction && store.pending.contains(where: \.isBlocking) && hoveringIsland { return }
        collapse()
    }

    func expand(_ why: Reason) {
        hoverTimer?.invalidate(); collapseTimer?.invalidate()
        glowColor = nil
        switch why {
        // Agent events always open on the Agents section.
        case .interaction, .completion, .switcher: if tab != .agents { tab = .agents }
        // Opening the notch while an agent waits on you lands on Agents too.
        case .hover, .click: if hasAttention && !isExpanded { tab = .agents }
        case .drop: break
        }
        if why != .switcher { selectedIndex = nil }
        let reasonChanged = reason != why
        reason = why
        if hoveringIsland { engaged = true }
        guard !isExpanded else {
            if reasonChanged { onExpandedChanged?(true) } // refresh reason-dependent shortcuts
            return
        }
        withAnimation(Theme.nookOpen) { isExpanded = true }
        onExpandedChanged?(true)
    }

    func collapse() {
        hoverTimer?.invalidate(); collapseTimer?.invalidate(); dwellTimer?.invalidate()
        guard isExpanded else { return }
        if case .completion(let id) = reason { store.markRead(id) }
        reason = nil
        engaged = false
        selectedIndex = nil
        showKeepAwake = false
        withAnimation(Theme.nookClose) {
            fileDragActive = false
            isExpanded = false
        }
        onExpandedChanged?(false)
        if hasAttention { pulseGlow(Theme.alert, persistent: true) }
    }

    func selectTab(_ t: NookTab) {
        engage()
        guard t != tab else { return }
        withAnimation(Theme.nookOpen) { tab = t }
    }

    // MARK: file drag & drop

    /// A file drag reached the notch: open on the drop zones.
    func fileDragEntered() {
        guard !fileDragActive else { return }
        withAnimation(Theme.nookOpen) { fileDragActive = true }
        if !isExpanded || reason != .drop { expand(.drop) }
    }

    /// The drag ended. After a drop into the Tray, stay open on it; otherwise close unless the pointer is on it.
    func fileDragEnded(dropped: Bool) {
        guard dropped || fileDragActive || reason == .drop else { return }
        dropHover = nil
        withAnimation(Theme.nookOpen) {
            fileDragActive = false
            if dropped { tab = .tray }
        }
        reason = .click
        if !dropped && !hoveringIsland { collapse() }
    }

    func toggleSwitcher() {
        if isExpanded { collapse(); return }
        selectedIndex = sessions.isEmpty ? nil : 0
        expand(.switcher)
    }

    // MARK: events

    /// Panel shortcuts are system-wide Carbon hot keys, so only grab them when the user is
    /// actually addressing the island — never for a passive hover or completion reveal, and never
    /// for an approval that popped open on its own while the user is typing elsewhere (Esc, ⌘Y…
    /// would otherwise be swallowed from the frontmost app or approve a tool by accident).
    var wantsPanelShortcuts: Bool {
        guard isExpanded else { return false }
        switch reason {
        case .switcher?, .click?: return true
        case .interaction?: return engaged
        default: return false
        }
    }

    /// The pointer is on the island, or the user clicked it, since it last expanded.
    private(set) var engaged = false

    private func engage() {
        guard isExpanded, !engaged else { return }
        engaged = true
        onExpandedChanged?(true) // refresh shortcuts now that the user is addressing the island
    }

    private func interactionArrived(_ p: PendingInteraction) {
        checkSuppressed(sessionId: p.sessionId) { [weak self] suppressed in
            guard let self, self.store.pending.contains(where: { $0.id == p.id }) else { return } // answered meanwhile
            self.notifyIfAway(p, suppressed: suppressed)
            if suppressed { self.pulseGlow(Theme.alert, persistent: true); return }
            if case .question = p.kind, !self.settings.autoExpandOnQuestion { self.pulseGlow(Theme.alert, persistent: true); return }
            self.expand(.interaction)
        }
    }

    private func completionArrived(_ s: AgentSession) {
        checkSuppressed(sessionId: s.id) { [weak self] suppressed in self?.completionArrived(s, suppressed: suppressed) }
    }

    private func completionArrived(_ s: AgentSession, suppressed: Bool) {
        notifyIfAway(s, suppressed: suppressed)
        if isExpanded && reason == .interaction && store.pending.contains(where: \.isBlocking) { return }
        guard settings.autoExpandOnTaskComplete, !suppressed else {
            pulseGlow(s.errored ? Theme.alert : Theme.idle, persistent: false)
            return
        }
        // Already looking at it, or busy in another section (music, calendar…): just glow.
        if isExpanded && (reason == .hover || reason == .click || reason == .drop) {
            if tab != .agents { pulseGlow(s.errored ? Theme.alert : Theme.idle, persistent: false) }
            return
        }
        expand(.completion(s.id))
        scheduleDwellCollapse(after: settings.completionDwell)
    }

    private func scheduleDwellCollapse(after seconds: Double) {
        dwellTimer?.invalidate()
        dwellTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            guard let self, !self.hoveringIsland else { return }
            self.collapse()
        }
    }

    /// Smart suppression: stay quiet only when the session's own tab is frontmost. Matching on the
    /// terminal app alone hid approvals from every background tab of the same app.
    /// The tab check uses AppleScript, which can block (Automation permission prompt, busy
    /// terminal), so it runs off the main thread and counts as "not frontmost" after 0.5 s.
    private func checkSuppressed(sessionId: String, then done: @escaping (Bool) -> Void) {
        guard settings.smartSuppression, let s = store.sessions[sessionId], !hasAttentionOtherThan(sessionId),
              let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
              TerminalJumper.bundleIdentifier(for: s.terminal) == front else { done(false); return }
        var finished = false
        let finish: (Bool) -> Void = { result in
            guard !finished else { return }
            finished = true
            done(result)
        }
        Self.appleScriptQueue.async {
            let frontmost = TerminalJumper.isFrontmost(s)
            DispatchQueue.main.async { finish(frontmost) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { finish(false) }
    }

    /// NSAppleScript isn't safe to run concurrently; one serial queue for all tab checks.
    private static let appleScriptQueue = DispatchQueue(label: "island.suppression-check")

    private func hasAttentionOtherThan(_ id: String) -> Bool {
        store.pending.contains { $0.sessionId != id && $0.isBlocking }
    }

    private func pulseGlow(_ color: Color, persistent: Bool) {
        glowTimer?.invalidate()
        withAnimation(.easeInOut(duration: 0.35)) { glowColor = color }
        if !persistent {
            glowTimer = Timer.scheduledTimer(withTimeInterval: 3.5, repeats: false) { [weak self] _ in
                withAnimation(.easeOut(duration: 0.6)) { self?.glowColor = nil }
            }
        }
    }

    // MARK: macOS notification fallback

    /// The user can't see the island: it's hidden (fullscreen app) or the pointer is on another display.
    var islandOutOfSight: Bool {
        if isHidden || !islandVisible { return true }
        guard let scr = islandScreen else { return false }
        return !NSMouseInRect(NSEvent.mouseLocation, scr.frame, false)
    }

    private func shouldNotify(suppressed: Bool) -> Bool {
        switch settings.notifyMode {
        case .off: return false
        case .always: return !suppressed
        case .away: return islandOutOfSight && !suppressed
        }
    }

    private func notifyIfAway(_ p: PendingInteraction, suppressed: Bool) {
        guard shouldNotify(suppressed: suppressed), let s = store.sessions[p.sessionId] else { return }
        let body: String
        switch p.kind {
        case .permission(let tool, let input): body = [tool, ToolDescriber.detail(tool: tool, input: input, cwd: s.cwd)].compactMap { $0 }.joined(separator: ": ")
        case .question(let qs, _): body = qs.first?.question ?? "Claude has a question"
        case .plan: body = "Plan ready for review"
        case .reminder(let m): body = m
        }
        let title = p.kind.isQuestion ? "\(s.projectName) has a question" : "\(s.projectName) needs approval"
        Notifier.shared.post(id: "req-\(p.id.uuidString)", sessionId: s.id, title: title, body: body, sound: !muted)
    }

    private func notifyIfAway(_ s: AgentSession, suppressed: Bool) {
        guard shouldNotify(suppressed: suppressed) else { return }
        let first = s.lastAssistantMessage?.split(separator: "\n").first.map(String.init) ?? "Turn finished"
        Notifier.shared.post(id: "done-\(s.id)-\(Int(Date().timeIntervalSince1970))", sessionId: s.id,
                             title: s.errored ? "\(s.projectName) failed" : "\(s.projectName) is done",
                             body: first, sound: false)
    }

    /// Keep presentation consistent with store changes.
    private func reconcile() {
        Notifier.shared.withdraw(keeping: Set(store.pending.map { "req-\($0.id.uuidString)" }))
        if reason == .interaction && !store.pending.contains(where: \.isBlocking) && !hoveringIsland {
            collapse()
        }
        if !hasAttention, glowColor == Theme.alert { withAnimation { glowColor = nil } }
        if let i = selectedIndex, i >= sessions.count { selectedIndex = sessions.isEmpty ? nil : sessions.count - 1 }
        objectWillChange.send()
    }

    // MARK: actions

    var activeInteraction: PendingInteraction? {
        store.pending.first(where: \.isBlocking) ?? store.pending.first
    }

    func decide(_ p: PendingInteraction, _ d: InteractionDecision) {
        store.resolve(p, with: d)
    }

    /// Hands a request back to the agent's own prompt (Codex shows nothing while Island holds it).
    func answerInTerminal(_ p: PendingInteraction) {
        let session = store.sessions[p.sessionId]
        store.resolve(p, with: .passThrough)
        if let session { jump(to: session) }
    }

    func jump(to s: AgentSession) {
        store.markRead(s.id)
        collapse()
        guard !settings.disableClickToJump else { return }
        TerminalJumper.jump(to: s)
    }

    func moveSelection(_ delta: Int) {
        guard !sessions.isEmpty else { return }
        let next = ((selectedIndex ?? -1) + delta + sessions.count) % sessions.count
        selectedIndex = next
    }

    func activateSelection() {
        guard let i = selectedIndex, i < sessions.count else { return }
        jump(to: sessions[i])
    }

    /// ⌘Y / ⌘N / ⌘B / ⌘1… keyboard decisions for the frontmost interaction.
    func handleShortcut(_ key: ShortcutKey) {
        guard isExpanded else { return }
        switch key {
        case .escape:
            collapse()
        case .jump:
            if let s = activeInteraction.flatMap({ store.sessions[$0.sessionId] }) ?? topSession { jump(to: s) }
        case .up: moveSelection(-1)
        case .down: moveSelection(1)
        case .enter: activateSelection()
        case .allow, .deny, .bypass, .option:
            // Same guard as the buttons (ArmAfterAppear): no decisions in the first moment after arrival.
            guard let p = activeInteraction, Date().timeIntervalSince(p.createdAt) >= 0.8 else { return }
            switch (p.kind, key) {
            case (.permission, .allow): decide(p, .allow())
            case (.permission, .deny): decide(p, .deny(message: "Denied via Island"))
            case (.permission, .bypass):
                guard store.sessions[p.sessionId]?.source != "codex" else { return } // not supported by Codex
                decide(p, .allow(permissions: Permissions.bypass))
            case (.plan, .allow): decide(p, .allow())
            case (.plan, .deny): decide(p, .deny(message: "Denied via Island"))
            case (.plan, .bypass): decide(p, .allow(permissions: Permissions.bypass))
            case (.plan, .option(1)): decide(p, .allow(permissions: Permissions.acceptEdits))
            case (.plan, .option(2)): decide(p, .allow(permissions: Permissions.bypass))
            case (.plan, .option(3)): decide(p, .allow())
            case (.question(let qs, let input), .option(let n)):
                if qs.count == 1, let q = qs.first, !q.multiSelect, n - 1 < q.options.count {
                    decide(p, .allow(updatedInput: Answers.updatedInput(input, answers: [q.question: q.options[n - 1].label])))
                } else {
                    NotificationCenter.default.post(name: .islandQuestionOption, object: n)
                }
            case (.reminder, .deny): store.dismissReminder(p)
            default: break
            }
        }
    }
}

enum ShortcutKey: Equatable { case allow, deny, bypass, option(Int), escape, jump, up, down, enter }

extension Notification.Name {
    static let islandQuestionOption = Notification.Name("islandQuestionOption")
}

enum Permissions {
    static let bypass: JSONValue = .array([.object([
        "type": .string("setMode"), "mode": .string("bypassPermissions"), "destination": .string("session"),
    ])])
    static let acceptEdits: JSONValue = .array([.object([
        "type": .string("setMode"), "mode": .string("acceptEdits"), "destination": .string("session"),
    ])])
}

enum Answers {
    /// AskUserQuestion is answered by allowing the tool with the answers merged into its input.
    static func updatedInput(_ input: JSONValue, answers: [String: String]) -> JSONValue {
        var o = input.object ?? [:]
        o["answers"] = .object(answers.mapValues { .string($0) })
        return .object(o)
    }
}

private extension InteractionKind {
    var isQuestion: Bool { if case .question = self { return true }; return false }
}

