import AppKit
import ApplicationServices
import Combine
import IslandShared
import SwiftUI

/// A way to divide a display into zones. Zones are numbered in reading order (left to right, top
/// to bottom). All math is in top-left-origin points, the space the Accessibility API and SwiftUI
/// use, so the previews and the drag overlay draw exactly the rectangles windows snap to.
enum ZoneLayout: String, CaseIterable, Identifiable {
    case halves, thirds, wideSide, mainStack, quarters, topBottom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .halves: return "Halves"
        case .thirds: return "Thirds"
        case .wideSide: return "Wide + side"
        case .mainStack: return "Main + stack"
        case .quarters: return "Quarters"
        case .topBottom: return "Top + bottom"
        }
    }

    var detail: String {
        switch self {
        case .halves: return "Two equal zones, side by side"
        case .thirds: return "Three equal columns"
        case .wideSide: return "A wide zone with a narrow one beside it"
        case .mainStack: return "One large zone, two stacked beside it"
        case .quarters: return "Four equal corners"
        case .topBottom: return "One zone above the other"
        }
    }

    func zones(in r: CGRect, gap: CGFloat) -> [CGRect] {
        switch self {
        case .halves: return Self.split(r, [1, 1], across: true, gap: gap)
        case .thirds: return Self.split(r, [1, 1, 1], across: true, gap: gap)
        case .wideSide: return Self.split(r, [2, 1], across: true, gap: gap)
        case .mainStack:
            let cols = Self.split(r, [3, 2], across: true, gap: gap)
            return [cols[0]] + Self.split(cols[1], [1, 1], across: false, gap: gap)
        case .quarters:
            return Self.split(r, [1, 1], across: false, gap: gap).flatMap { Self.split($0, [1, 1], across: true, gap: gap) }
        case .topBottom: return Self.split(r, [1, 1], across: false, gap: gap)
        }
    }

    /// Slices sized by `weights`, `gap` apart, horizontally (`across`) or vertically, on whole points.
    private static func split(_ r: CGRect, _ weights: [CGFloat], across: Bool, gap: CGFloat) -> [CGRect] {
        let total = (across ? r.width : r.height) - gap * CGFloat(weights.count - 1)
        let sum = weights.reduce(0, +)
        var start: CGFloat = 0
        return weights.map { w in
            let a = start.rounded(), b = (start + total * w / sum).rounded()
            start += total * w / sum + gap
            return across
                ? CGRect(x: r.minX + a, y: r.minY, width: b - a, height: r.height)
                : CGRect(x: r.minX, y: r.minY + a, width: r.width, height: b - a)
        }
    }
}

/// Snaps windows into zones. You place each window yourself: drag it by its title bar and the
/// display's zones appear, the one under the pointer outlined; let go and the window fills that
/// zone. Hold ⌥ to move a window freely. Island remembers where you put each window, so changing
/// the layout or spacing moves placed windows to the matching zone. Dialogs, sheets, fixed-size
/// and full-screen windows are never touched.
final class WindowManager: ObservableObject {
    static let shared = WindowManager()

    struct AppInfo: Identifiable, Equatable {
        let id: String // bundle identifier
        let name: String
        let icon: NSImage?
        let windows: Int
    }

    @Published private(set) var trusted = AXIsProcessTrusted()
    @Published var layout: ZoneLayout { didSet { save(layout.rawValue, "zones"); resnap() } }
    @Published var gap: Double { didSet { save(gap, "gap"); resnap() } }
    /// Zones appear while dragging a window. Off: windows move freely.
    @Published var snapping: Bool { didSet { save(snapping, "snap"); updateMonitors() } }
    /// Bundle IDs of apps the user turned snapping off for.
    @Published private(set) var excluded: Set<String>

    /// Apps with windows on this Space, for the per-app toggles.
    @Published private(set) var apps: [AppInfo] = []
    /// Bundle IDs of the windows placed in each zone of the main display, for the live map.
    @Published private(set) var placed: [Int: [String]] = [:]
    /// Apps showing a full-screen window on the current Space (left alone).
    @Published private(set) var fullScreenApps: [String] = []

    private let d = UserDefaults.standard
    private let queue = DispatchQueue(label: "local.island.windows", qos: .userInitiated)
    /// Where the user put each window; touched only on `queue`.
    private var assignments: [WindowKey: Placement] = [:]
    private var trustTimer: Timer?
    private var monitors: [Any] = []
    private var drag: DragState?
    private let overlay = ZoneOverlay()
    private var bag = Set<AnyCancellable>()

    private struct Placement: Equatable { var screen: Int; var zone: Int }

    private init() {
        layout = ZoneLayout(rawValue: d.string(forKey: "wm.zones") ?? "") ?? .halves
        gap = d.object(forKey: "wm.gap") as? Double ?? 8
        snapping = d.object(forKey: "wm.snap") as? Bool ?? true
        excluded = Set(d.stringArray(forKey: "wm.excluded") ?? [])
    }

    private func save(_ value: Any, _ key: String) { d.set(value, forKey: "wm.\(key)") }

    func start() {
        updateMonitors()
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.resnap() }
            .store(in: &bag)
    }

    // MARK: Section visibility

    /// The section is on screen: refresh the app list and watch for the permission being granted.
    func attach() {
        trusted = AXIsProcessTrusted()
        refresh()
        trustTimer?.invalidate()
        trustTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = AXIsProcessTrusted()
            if now != self.trusted { self.trusted = now; self.refresh(); self.updateMonitors() }
        }
    }

    func detach() { trustTimer?.invalidate(); trustTimer = nil }

    /// Shows the system's Accessibility prompt and opens the matching Settings pane.
    func requestAccess() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        trusted = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        if !trusted, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func setSnapping(_ on: Bool, for bundleID: String) {
        if on { excluded.remove(bundleID) } else { excluded.insert(bundleID) }
        d.set(Array(excluded), forKey: "wm.excluded")
    }

    /// Picks a layout (from a card or a shortcut).
    func choose(_ l: ZoneLayout) { if layout != l { layout = l } }

    // MARK: Placed windows

    /// Moves every placed window to its zone in the current layout (after a layout, spacing or
    /// display change). A zone that no longer exists falls back to the layout's last zone.
    func resnap() {
        guard AXIsProcessTrusted() else { return }
        let (l, g, screens) = (layout, CGFloat(gap), Self.screenRects())
        queue.async { [weak self] in
            guard let self else { return }
            for (key, p) in self.assignments {
                guard p.screen < screens.count, let frame = Self.frame(of: key.element) else {
                    self.assignments[key] = nil; continue // window closed, or its display is gone
                }
                let zones = l.zones(in: screens[p.screen].insetBy(dx: g, dy: g), gap: g)
                Self.setFrame(of: key.element, from: frame, to: zones[min(p.zone, zones.count - 1)])
            }
            self.publishPlacements()
        }
    }

    /// Reads windows without moving them (for the app list and the live map).
    func refresh() {
        guard AXIsProcessTrusted() else { return }
        queue.async { [weak self] in
            guard let self else { return }
            var fullScreen: [String] = []
            let found = self.collectWindows(fullScreen: &fullScreen)
            let apps = Self.appList(found)
            self.publishPlacements()
            DispatchQueue.main.async {
                if self.apps != apps { self.apps = apps }
                if self.fullScreenApps != fullScreen { self.fullScreenApps = fullScreen }
            }
        }
    }

    /// Drops closed windows and publishes what sits in each zone of the main display. On `queue`.
    private func publishPlacements() {
        var map: [Int: [String]] = [:]
        for (key, p) in assignments {
            guard Self.frame(of: key.element) != nil else { assignments[key] = nil; continue }
            var pid: pid_t = 0
            guard p.screen == 0, AXUIElementGetPid(key.element, &pid) == .success,
                  let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { continue }
            if !(map[p.zone]?.contains(id) ?? false) { map[p.zone, default: []].append(id) }
        }
        DispatchQueue.main.async { if self.placed != map { self.placed = map } }
    }

    // MARK: Dragging

    private struct DragState {
        let window: AXUIElement
        let bundleID: String
        let start: CGRect
        var moving = false
        var screen: Int?
        var zone: Int?
    }

    /// Watches the mouse everywhere while snapping is on (needs Accessibility, which Island has).
    private func updateMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        guard snapping, AXIsProcessTrusted() else { cancelDrag(); return }
        let handlers: [(NSEvent.EventTypeMask, (NSEvent) -> Void)] = [
            (.leftMouseDown, { [weak self] _ in self?.mouseDown() }),
            (.leftMouseDragged, { [weak self] e in self?.mouseDragged(e) }),
            (.leftMouseUp, { [weak self] e in self?.mouseUp(e) }),
            (.flagsChanged, { [weak self] e in self?.flagsChanged(e) }),
        ]
        monitors = handlers.compactMap { mask, h in NSEvent.addGlobalMonitorForEvents(matching: mask, handler: h) }
    }

    private func mouseDown() {
        drag = nil
        let p = Self.pointer()
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &hit) == .success, let hit else { return }
        let window: AXUIElement? = Self.attribute(hit, kAXRoleAttribute) == kAXWindowRole as String
            ? hit : Self.attribute(hit, kAXWindowAttribute)
        var pid: pid_t = 0
        guard let window, AXUIElementGetPid(window, &pid) == .success, pid != ProcessInfo.processInfo.processIdentifier,
              let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier, !excluded.contains(bundleID),
              Self.isSnappable(window), let frame = Self.frame(of: window),
              // Only a press on the window's top strip (title bar, toolbar, tabs) can start a move.
              p.y >= frame.minY, p.y - frame.minY < 60 else { return }
        drag = DragState(window: window, bundleID: bundleID, start: frame)
    }

    private func mouseDragged(_ e: NSEvent) {
        guard var s = drag else { return }
        if !s.moving {
            guard let f = Self.frame(of: s.window) else { drag = nil; return }
            if f.size != s.start.size { drag = nil; return } // a resize, not a move
            guard hypot(f.minX - s.start.minX, f.minY - s.start.minY) > 6 else { return }
            s.moving = true
            Haptics.tap()
        }
        let p = Self.pointer()
        let screens = Self.screenRects()
        let si = screens.firstIndex { $0.insetBy(dx: -1, dy: -1).contains(p) }
        let free = e.modifierFlags.contains(.option)
        var zone: Int?
        if let si, !free {
            let zones = layout.zones(in: screens[si].insetBy(dx: CGFloat(gap), dy: CGFloat(gap)), gap: CGFloat(gap))
            // Gaps between zones belong to the nearest zone, so there's no dead strip.
            zone = zones.firstIndex { $0.insetBy(dx: -CGFloat(gap) / 2 - 1, dy: -CGFloat(gap) / 2 - 1).contains(p) }
            overlay.show(on: si, screen: screens[si], zones: zones, hovered: zone,
                         icon: NSWorkspace.shared.urlForApplication(withBundleIdentifier: s.bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) })
        } else {
            overlay.hide()
        }
        if zone != s.zone, zone != nil { Haptics.tick() }
        s.screen = si
        s.zone = zone
        drag = s
    }

    private func flagsChanged(_ e: NSEvent) {
        guard drag?.moving == true else { return }
        if e.modifierFlags.contains(.option) { drag?.zone = nil; overlay.hide() }
    }

    private func mouseUp(_ e: NSEvent) {
        defer { drag = nil; overlay.hide() }
        guard let s = drag, s.moving else { return }
        let key = WindowKey(element: s.window)
        guard let si = s.screen, let zone = s.zone, !e.modifierFlags.contains(.option) else {
            queue.async { self.assignments[key] = nil; self.publishPlacements() } // moved freely: forget its zone
            return
        }
        let (l, g, screens) = (layout, CGFloat(gap), Self.screenRects())
        // Let the window server finish the drag before resizing, or it puts the window back.
        queue.asyncAfter(deadline: .now() + 0.06) {
            let zones = l.zones(in: screens[si].insetBy(dx: g, dy: g), gap: g)
            guard zone < zones.count, let frame = Self.frame(of: s.window) else { return }
            Self.setFrame(of: s.window, from: frame, to: zones[zone])
            self.assignments[key] = Placement(screen: si, zone: zone)
            self.publishPlacements()
        }
    }

    private func cancelDrag() { drag = nil; overlay.hide() }

    /// The pointer in top-left-origin global points.
    private static func pointer() -> CGPoint {
        let m = NSEvent.mouseLocation
        return CGPoint(x: m.x, y: (NSScreen.screens.first?.frame.height ?? 0) - m.y)
    }

    // MARK: Reading and moving windows

    private struct Window {
        let key: WindowKey
        let pid: pid_t
        let bundleID: String
        let frame: CGRect
    }

    private static func isSnappable(_ w: AXUIElement) -> Bool {
        attribute(w, kAXSubroleAttribute) == kAXStandardWindowSubrole as String
            && attribute(w, kAXMinimizedAttribute) != true
            && attribute(w, "AXFullScreen") != true
            && settable(w, kAXSizeAttribute) && settable(w, kAXPositionAttribute)
    }

    private static func setFrame(of w: AXUIElement, from current: CGRect, to r: CGRect) {
        guard current.integral != r.integral else { return }
        var pid: pid_t = 0
        AXUIElementGetPid(w, &pid)
        let app = AXUIElementCreateApplication(pid)
        // Apps with the enhanced (VoiceOver) interface animate every move; turn it off while moving.
        let enhanced = "AXEnhancedUserInterface" as CFString
        var was: CFTypeRef?
        AXUIElementCopyAttributeValue(app, enhanced, &was)
        let wasOn = (was as? Bool) == true
        if wasOn { AXUIElementSetAttributeValue(app, enhanced, kCFBooleanFalse) }
        // Size, position, size: a window moving to a smaller display can't take its new size first.
        var s = r.size, p = r.origin
        if let v = AXValueCreate(.cgSize, &s) { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, v) }
        if let v = AXValueCreate(.cgPoint, &p) { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, v) }
        if let v = AXValueCreate(.cgSize, &s) { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, v) }
        if wasOn { AXUIElementSetAttributeValue(app, enhanced, kCFBooleanTrue) }
    }

    private static func appList(_ windows: [Window]) -> [AppInfo] {
        var counts: [String: (pid_t, Int)] = [:]
        var firstSeen: [String] = []
        for w in windows {
            if counts[w.bundleID] == nil { firstSeen.append(w.bundleID) }
            counts[w.bundleID] = (w.pid, (counts[w.bundleID]?.1 ?? 0) + 1)
        }
        return firstSeen.compactMap { id in
            guard let (pid, n) = counts[id], let app = NSRunningApplication(processIdentifier: pid) else { return nil }
            return AppInfo(id: id, name: app.localizedName ?? id, icon: app.icon, windows: n)
        }
    }

    /// Debug: what each filter in `collectWindows` sees, written to ~/.island-replica/windows-diag.txt
    /// (`notifyutil -p local.island.windows.diag`). Only Island holds the Accessibility grant, so this is
    /// the one place these calls can be checked from.
    func writeDiagnostics(to url: URL) {
        queue.async {
            let me = ProcessInfo.processInfo.processIdentifier
            let onScreen = Self.onScreenBounds()
            var lines = ["trusted=\(AXIsProcessTrusted()) snapping=\(self.snapping) monitors=\(self.monitors.count) onScreenPids=\(onScreen.keys.sorted())"]
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != me {
                let pid = app.processIdentifier
                guard let bounds = onScreen[pid] else { continue }
                let el = AXUIElementCreateApplication(pid)
                var v: CFTypeRef?
                let err = AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &v)
                let windows: [AXUIElement]? = Self.attribute(el, kAXWindowsAttribute)
                lines.append("\(app.bundleIdentifier ?? "?") pid=\(pid) hidden=\(app.isHidden) cg=\(bounds) axErr=\(err.rawValue) cast=\(windows?.count ?? -1)")
                for w in windows ?? [] {
                    let subrole: String? = Self.attribute(w, kAXSubroleAttribute)
                    let full: Bool? = Self.attribute(w, "AXFullScreen")
                    lines.append("   subrole=\(subrole ?? "nil") full=\(String(describing: full)) snappable=\(Self.isSnappable(w)) frame=\(String(describing: Self.frame(of: w)))")
                }
            }
            var fullScreen: [String] = []
            lines.append("collected=\(self.collectWindows(fullScreen: &fullScreen).count) fullScreen=\(fullScreen) placed=\(self.assignments.values.map { "\($0.screen):\($0.zone)" })")
            try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// Every snappable window of regular apps on the current Space. Apps whose on-screen window is
    /// full screen go into `fullScreen` instead.
    private func collectWindows(fullScreen: inout [String]) -> [Window] {
        let me = ProcessInfo.processInfo.processIdentifier
        let onScreen = Self.onScreenBounds()
        var out: [Window] = []
        for app in NSWorkspace.shared.runningApplications
        where app.activationPolicy == .regular && !app.isHidden && app.processIdentifier != me {
            let pid = app.processIdentifier
            guard let bundleID = app.bundleIdentifier, let bounds = onScreen[pid] else { continue }
            let el = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(el, 0.4) // a hung app must not stall the rest
            let windows: [AXUIElement] = Self.attribute(el, kAXWindowsAttribute) ?? []
            for w in windows {
                // Windows on other Spaces still show up in AX; keep the ones actually on screen.
                guard let frame = Self.frame(of: w), bounds.contains(where: { Self.close($0, frame) }) else { continue }
                if Self.attribute(w, "AXFullScreen") == true {
                    if let name = app.localizedName, !fullScreen.contains(name) { fullScreen.append(name) }
                    continue
                }
                guard Self.isSnappable(w) else { continue }
                out.append(Window(key: WindowKey(element: w), pid: pid, bundleID: bundleID, frame: frame))
            }
        }
        return out
    }

    private static func onScreenBounds() -> [pid_t: [CGRect]] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var out: [pid_t: [CGRect]] = [:]
        for info in list where info[kCGWindowLayer as String] as? Int == 0 {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: dict) else { continue }
            out[pid, default: []].append(r)
        }
        return out
    }

    private static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
    }

    private static func attribute<T>(_ el: AXUIElement, _ name: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success else { return nil }
        return v as? T
    }

    private static func settable(_ el: AXUIElement, _ name: String) -> Bool {
        var ok: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(el, name as CFString, &ok) == .success && ok.boolValue
    }

    private static func frame(of w: AXUIElement) -> CGRect? {
        var pv: CFTypeRef?, sv: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &pv) == .success,
              AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &sv) == .success,
              let pv, let sv, CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pv as! AXValue, .cgPoint, &p)
        AXValueGetValue(sv as! AXValue, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }

    /// Each display's visible frame (below the menu bar, beside the Dock) in top-left-origin points.
    static func screenRects() -> [CGRect] {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSScreen.screens.map { s in
            let v = s.visibleFrame
            return CGRect(x: v.minX, y: primaryHeight - v.maxY, width: v.width, height: v.height)
        }
    }

    // MARK: Debug

    /// Test hook (`local.island.windows.testdrag`): drags the frontmost window's title bar onto zone
    /// `wm.debug.zone` of the main display with real mouse events, renders the overlay mid-drag to
    /// ~/.island-replica/zone-overlay.png, and writes the result to ~/.island-replica/drag-result.txt.
    func debugDrag() {
        let home = IslandPaths.home
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        let el = AXUIElementCreateApplication(app.processIdentifier)
        guard let w: AXUIElement = Self.attribute(el, kAXFocusedWindowAttribute), let f = Self.frame(of: w),
              let screen = Self.screenRects().first else { return }
        let target = d.integer(forKey: "wm.debug.zone")
        let zones = layout.zones(in: screen.insetBy(dx: CGFloat(gap), dy: CGFloat(gap)), gap: CGFloat(gap))
        let goal = zones[min(target, zones.count - 1)]
        let from = CGPoint(x: f.midX, y: f.minY + 12) // the title bar
        let to = CGPoint(x: goal.midX, y: goal.midY)
        func post(_ type: CGEventType, _ p: CGPoint) {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        post(.leftMouseDown, from)
        let steps = 24
        for i in 1...steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15 + Double(i) * 0.025) {
                let t = CGFloat(i) / CGFloat(steps)
                post(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
                if i == steps { self.overlay.render(to: home.appendingPathComponent("zone-overlay.png")) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15 + Double(steps) * 0.025 + 0.3) {
            post(.leftMouseUp, to)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                let after = Self.frame(of: w)
                let ok = after.map { $0.integral == goal.integral } ?? false
                let text = "app=\(app.bundleIdentifier ?? "?") layout=\(self.layout.rawValue) zone=\(target)\nbefore=\(f)\ngoal=\(goal)\nafter=\(String(describing: after))\n\(ok ? "PASS" : "FAIL")"
                try? text.write(to: home.appendingPathComponent("drag-result.txt"), atomically: true, encoding: .utf8)
            }
        }
    }
}

/// AXUIElement identity: the same window gives equal elements across reads.
private struct WindowKey: Hashable {
    let element: AXUIElement
    static func == (a: Self, b: Self) -> Bool { CFEqual(a.element, b.element) }
    func hash(into h: inout Hasher) { h.combine(CFHash(element)) }
}

// MARK: - Drag overlay

/// A click-through panel over one display that shows the zones while a window is dragged.
private final class ZoneOverlay {
    final class Model: ObservableObject {
        @Published var zones: [CGRect] = []
        @Published var hovered: Int?
        @Published var visible = false
        @Published var icon: NSImage?
    }

    private let model = Model()
    private var panel: NSPanel?
    private var screenIndex: Int?

    func show(on index: Int, screen: CGRect, zones: [CGRect], hovered: Int?, icon: NSImage?) {
        let panel = self.panel ?? makePanel()
        if screenIndex != index, index < NSScreen.screens.count {
            panel.setFrame(NSScreen.screens[index].visibleFrame, display: false)
            screenIndex = index
        }
        let local = zones.map { $0.offsetBy(dx: -screen.minX, dy: -screen.minY) }
        if model.zones != local { model.zones = local }
        if model.hovered != hovered { model.hovered = hovered }
        if model.icon !== icon { model.icon = icon }
        if !panel.isVisible { panel.orderFrontRegardless() }
        if !model.visible { model.visible = true }
    }

    func hide() {
        guard model.visible else { return }
        model.visible = false
        model.hovered = nil
        // Let the fade finish before taking the panel off screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, !self.model.visible else { return }
            self.panel?.orderOut(nil)
            self.screenIndex = nil
        }
    }

    /// Debug: the overlay as it looks right now, over a plain backdrop.
    @MainActor func render(to url: URL) {
        guard let size = panel?.frame.size else { return }
        let view = ZoneOverlayView(model: model)
            .frame(width: size.width, height: size.height)
            .background(LinearGradient(colors: [Color(hex: 0x6C7FD8), Color(hex: 0xE9946A)], startPoint: .leading, endPoint: .trailing))
            .environment(\.colorScheme, .dark)
        let r = ImageRenderer(content: view)
        r.scale = 1
        if let cg = r.cgImage { try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: url) }
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.contentView = NSHostingView(rootView: ZoneOverlayView(model: model))
        panel = p
        return p
    }
}

/// Every zone of the display, faintly; the one under the pointer gets a dashed accent outline,
/// a tint and the dragged app's icon.
private struct ZoneOverlayView: View {
    @ObservedObject var model: ZoneOverlay.Model
    private let accent = Theme.breakBlue

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(model.zones.indices, id: \.self) { i in
                let z = model.zones[i]
                let on = model.hovered == i
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(on ? accent.opacity(0.22) : Color.black.opacity(0.10))
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(on ? accent : Color.white.opacity(0.45),
                                      style: StrokeStyle(lineWidth: on ? 3 : 1.5, lineCap: .round, dash: on ? [14, 9] : [5, 7]))
                    VStack(spacing: 10) {
                        if on, let icon = model.icon {
                            Image(nsImage: icon).resizable().frame(width: 64, height: 64)
                                .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
                                .transition(.scale(scale: 0.6).combined(with: .opacity))
                        }
                        Text("\(i + 1)")
                            .font(.system(size: on ? 30 : 24, weight: .bold, design: .rounded))
                            .foregroundStyle(.white.opacity(on ? 0.95 : 0.6))
                            .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                    }
                }
                .frame(width: z.width, height: z.height)
                .scaleEffect(on ? 1 : 0.985)
                .offset(x: z.minX, y: z.minY)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .opacity(model.visible ? 1 : 0)
        .animation(.spring(duration: 0.22, bounce: 0.15), value: model.hovered)
        .animation(.easeOut(duration: 0.15), value: model.visible)
    }
}
