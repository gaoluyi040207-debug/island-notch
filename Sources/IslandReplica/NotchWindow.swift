import AppKit
import Combine
import SwiftUI

/// Borderless, non-activating panel pinned over the notch. It is larger than the island; mouse
/// events pass through everywhere except the island's current silhouette.
final class NotchPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isMovable = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        animationBehavior = .none
        // The notch is always dark; native glass picks its dark variant from the window appearance.
        appearance = NSAppearance(named: .darkAqua)
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class NotchWindowController {
    let panel = NotchPanel()
    let vm: IslandViewModel
    private var monitors: [Any] = []
    /// Drag pasteboard change count at the last mouse-down: a newer count means a drag started since.
    private var dragBaseline = NSPasteboard(name: .drag).changeCount
    private var fastTimer: Timer?
    private var dragStartedOnIsland = false
    private var bag = Set<AnyCancellable>()
    private var screen: NSScreen?

    private var windowSize: CGSize {
        CGSize(width: max(CGFloat(vm.settings.panelWidth), 760) + 80,
               height: CGFloat(vm.settings.maxPanelHeight) + 60 + IslandViewModel.tabBarSpace)
    }

    init(vm: IslandViewModel) {
        self.vm = vm
        let root = IslandRootView(vm: vm, store: vm.store)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        host.safeAreaRegions = []
        panel.contentView = host
        layout()
        panel.orderFrontRegardless()
        installMouseMonitors()

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.relayoutAndShow() }.store(in: &bag)
        // After sleep the window server can drop or misplace the panel; displays may also come
        // back in a different order. Re-place it once things settle.
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            ws.publisher(for: name)
                .sink { [weak self] _ in
                    self?.relayoutAndShow()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self?.relayoutAndShow() }
                }.store(in: &bag)
        }
        vm.settings.objectWillChange
            .debounce(for: .milliseconds(50), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.layout() }.store(in: &bag)
        // Typing in the notch (to-dos) makes the panel key; when it closes, hand focus back.
        vm.$isExpanded.removeDuplicates().filter { !$0 }
            .sink { [weak self] _ in
                guard let self, self.panel.isKeyWindow else { return }
                NSWorkspace.shared.frontmostApplication?.activate()
            }.store(in: &bag)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .sink { [weak self] _ in self?.updateFullscreenVisibility() }.store(in: &bag)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .sink { [weak self] _ in self?.updateFullscreenVisibility() }.store(in: &bag)
    }

    private func relayoutAndShow() {
        layout()
        panel.orderFrontRegardless()
        updateFullscreenVisibility()
    }

    /// The screen chosen in Settings → Display, falling back to the built-in (notched) display,
    /// then the menu-bar display, when the chosen one isn't connected.
    static func targetScreen(_ choice: DisplayChoice, name: String) -> NSScreen? {
        let screens = NSScreen.screens
        let builtIn = screens.first { $0.safeAreaInsets.top > 0 }
            ?? screens.first { CGDisplayIsBuiltin(($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) ?? 0) != 0 }
        let fallback = builtIn ?? screens.first
        switch choice {
        case .builtIn: return fallback
        case .main: return screens.first ?? fallback
        case .mouse: return screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? fallback
        case .named: return screens.first { $0.localizedName == name } ?? fallback
        }
    }

    /// Places the panel on the chosen display and reads the notch geometry.
    func layout() {
        guard let s = Self.targetScreen(vm.settings.displayChoice, name: vm.settings.preferredDisplayName) else { return }
        screen = s
        vm.islandScreen = s
        let menuBar = s.frame.maxY - s.visibleFrame.maxY
        if s.safeAreaInsets.top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            vm.hasNotch = true
            vm.notchWidth = r.minX - l.maxX
            vm.notchHeight = s.safeAreaInsets.top
        } else {
            vm.hasNotch = false
            vm.notchWidth = 180
            vm.notchHeight = max(24, menuBar > 0 ? menuBar : 24)
        }
        if vm.settings.notchWidthOverride > 0 { vm.notchWidth = CGFloat(vm.settings.notchWidthOverride) }
        if vm.settings.notchHeightOverride > 0 { vm.notchHeight = CGFloat(vm.settings.notchHeightOverride) }

        let size = windowSize
        // Optional sideways shift (Settings → Display → Position), kept on screen.
        // Clamp for the widest section so switching sections never pushes the island off screen.
        let widest = NookTab.allCases.map { $0.width ?? CGFloat(vm.settings.panelWidth) }.max() ?? vm.expandedSize.width
        let halfIsland = max(vm.expandedSize.width, widest) / 2 + 20
        let maxShift = max(0, s.frame.width / 2 - halfIsland)
        let centerX = s.frame.midX + min(max(CGFloat(vm.settings.islandOffset), -maxShift), maxShift)
        let frame = NSRect(x: centerX - size.width / 2, y: s.frame.maxY - size.height, width: size.width, height: size.height)
        panel.setFrame(frame, display: true)
    }

    /// Island body in screen coordinates (expanded or collapsed, including the shadow-free ears).
    private var islandRect: NSRect {
        let f = panel.frame
        let size = vm.currentSize
        let ear: CGFloat = vm.isExpanded ? IslandRootView.expandedEar : IslandRootView.collapsedEar
        let w = size.width + ear * 2
        // Collapsed island gets a small hover margin below the notch.
        let h = size.height + (vm.isExpanded ? 0 : 4)
        // Reaches a little past the top of the screen: a pointer pushed against the top edge sits on
        // the panel's top boundary, which a plain rect doesn't contain.
        return NSRect(x: f.midX - w / 2, y: f.maxY - h, width: w, height: h + 2)
    }

    /// The tab bar pill under the open notch, plus the gap above it so moving down to it keeps the
    /// notch open. Only this pill-sized area (not the full width) captures the pointer. Its width is
    /// the bar's measured width, so every tab is covered however many sections there are.
    private var tabBarRect: NSRect {
        guard vm.showsTabBar else { return .zero }
        let body = islandRect
        let w = vm.tabBarWidth + 8
        let h = IslandViewModel.tabBarSpace - 10
        return NSRect(x: body.midX - w / 2, y: body.minY - h, width: w, height: h)
    }

    /// How far past the open island and its tab bar the pointer can stray before the notch starts
    /// to close. It only keeps the notch open; clicks there still reach the apps underneath.
    static let hoverMargin: CGFloat = 12

    /// Whether the pointer is on, or just around, the open island or its tab bar.
    private func near(_ p: NSPoint) -> Bool {
        guard vm.isExpanded, !vm.fileDragActive else { return false }
        let m = Self.hoverMargin
        return islandRect.insetBy(dx: -m, dy: -m).contains(p) || tabBarRect.insetBy(dx: -m, dy: -m).contains(p)
    }

    /// Whether a screen point is on the island or its tab bar. While files are dragged over the open
    /// drop zones, a margin around the island counts too, so a drop doesn't need precise aim.
    private func hits(_ p: NSPoint) -> Bool {
        if vm.fileDragActive && vm.isExpanded { return islandRect.insetBy(dx: -Self.dropMargin, dy: -Self.dropMargin).contains(p) }
        return islandRect.contains(p) || tabBarRect.contains(p)
    }

    /// Extra catch area around the open island while a file drag is over it.
    static let dropMargin: CGFloat = 48

    /// Island and tab bar rects from the last sample where the pointer was on them.
    private var lastHit: (island: NSRect, tab: NSRect)?
    /// When the island shrinks out from under a still pointer (e.g. switching Nook → Music), the
    /// area it covered keeps counting as "on the island" until the pointer reaches the new island
    /// or leaves that area. Without this the notch closed itself.
    private var stickyAreas: [NSRect] = []
    /// Every tab bar position seen since; the column joining them and the current tab bar lets the
    /// pointer travel to the bar however many times it moved (sections often resize in steps).
    private var stickyTabs: [NSRect] = []

    private func inSticky(_ p: NSPoint) -> Bool {
        guard !stickyAreas.isEmpty else { return false }
        if stickyAreas.contains(where: { $0.contains(p) }) { return true }
        let tabs = (stickyTabs + [tabBarRect]).filter { !$0.isEmpty }
        return tabs.dropFirst().reduce(tabs.first ?? .zero) { $0.union($1) }.contains(p)
    }

    /// Hit test that tolerates the island resizing under the pointer.
    private func hitsAllowingResize(_ p: NSPoint) -> Bool {
        guard vm.isExpanded else { stickyAreas = []; stickyTabs = []; lastHit = nil; return hits(p) }
        if hits(p) {
            stickyAreas = []; stickyTabs = []
            lastHit = (islandRect, tabBarRect)
            return true
        }
        if stickyAreas.isEmpty, let last = lastHit, last.island.contains(p) || last.tab.contains(p) {
            // The pointer is where the island was a moment ago: the island moved, not the pointer.
            stickyAreas = [last.island, last.tab]
            stickyTabs = [last.tab]
        }
        if inSticky(p) {
            if !tabBarRect.isEmpty, !stickyTabs.contains(tabBarRect) { stickyTabs.append(tabBarRect) }
            return true
        }
        stickyAreas = []; stickyTabs = []; lastHit = nil
        return false
    }

    private func installMouseMonitors() {
        let move: (NSEvent?) -> Void = { [weak self] _ in self?.mouseMoved() }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: move) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { move($0); return $0 }) { monitors.append(l) }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            guard let self else { return }
            self.mouseWentDown()
            let p = NSEvent.mouseLocation
            if !self.hits(p) && !self.inSticky(p) { self.vm.outsideClick() }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown], handler: { [weak self] e in
            self?.mouseWentDown(); return e
        }) { monitors.append(l) }
        // Re-evaluate periodically so size changes under a stationary pointer are handled.
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.mouseMoved() }
    }

    /// While a button is held, sample faster so a file drag toward the notch is caught quickly
    /// (system drag sessions don't reach the global mouse-dragged monitor).
    private func mouseWentDown() {
        dragBaseline = NSPasteboard(name: .drag).changeCount
        // A drag that starts on the island (a Tray file going out) must not open the drop zones.
        dragStartedOnIsland = vm.islandVisible && hits(NSEvent.mouseLocation)
        guard fastTimer == nil else { return }
        fastTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] t in
            guard let self else { return }
            self.mouseMoved()
            if NSEvent.pressedMouseButtons & 1 == 0 {
                t.invalidate(); self.fastTimer = nil
                self.mouseMoved()
                if self.vm.pressing { self.vm.pressing = false }
            }
        }
    }

    private var fileDragInProgress: Bool {
        guard NSEvent.pressedMouseButtons & 1 != 0 else { return false }
        let pb = NSPasteboard(name: .drag)
        return pb.changeCount != dragBaseline && TrayStore.canAccept(pb)
    }

    /// Area near the notch that opens the drop zones while dragging files: roughly the strip the
    /// open drop zones will cover, so heading for the top-middle of the screen is enough.
    private var dropApproachRect: NSRect {
        let f = panel.frame
        let w = max(vm.collapsedSize.width + 320, 620)
        let h = vm.notchHeight + 150
        return NSRect(x: f.midX - w / 2, y: f.maxY - h, width: w, height: h)
    }

    private func mouseMoved() {
        let p = NSEvent.mouseLocation
        if fileDragInProgress {
            if !vm.isHidden, !dragStartedOnIsland, dropApproachRect.contains(p) || (vm.fileDragActive && hits(p)) {
                vm.fileDragEntered()
            }
        } else if vm.fileDragActive || vm.reason == .drop {
            DispatchQueue.main.async { [weak self] in self?.vm.fileDragEnded(dropped: false) }
        }
        // "Display with the pointer": follow the pointer to another screen while collapsed.
        if vm.settings.displayChoice == .mouse, !vm.isExpanded, let cur = screen,
           !NSMouseInRect(NSEvent.mouseLocation, cur.frame, false) {
            layout()
        }
        let inside = vm.islandVisible && hitsAllowingResize(NSEvent.mouseLocation)
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        // The hover state (what keeps the notch open) is a bit more forgiving than the click area.
        let hovering = inside || (vm.islandVisible && near(NSEvent.mouseLocation))
        if hovering != vm.hoveringIsland { vm.hoverChanged(hovering) }
    }

    private func updateFullscreenVisibility() {
        guard vm.settings.hideInFullscreen, let s = screen else { vm.isHidden = false; return }
        // When an app is fullscreen on this display the menu bar disappears: visibleFrame reaches the top.
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let fullscreen = windows.contains { w in
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat], (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowOwnerPID as String] as? Int32) != getpid() else { return false }
            return b["Width"] == s.frame.width && b["Height"] == s.frame.height
        }
        vm.isHidden = fullscreen
    }

    /// Debug: render the island region of the panel to a PNG (own-window render, no screen-capture permission).
    @MainActor func snapshot(to url: URL) {
        let size = vm.currentSize
        let view = IslandRootView(vm: vm, store: vm.store, acceptsDrops: false)
            .frame(width: size.width + 80, height: size.height + 30 + (vm.showsTabBar ? IslandViewModel.tabBarSpace : 0))
            .background(LinearGradient(colors: [Color(hex: 0x6C7FD8), Color(hex: 0xE9946A)], startPoint: .leading, endPoint: .trailing))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        // Album art can switch the render to an extended colour space; flatten to 8-bit sRGB so the
        // PNG isn't washed out.
        // Render with the panel's dark appearance so native glass resolves to its dark variant.
        var rendered: CGImage?
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance { rendered = renderer.cgImage }
        if let raw = rendered, let srgb = CGColorSpace(name: CGColorSpace.sRGB),
           let ctx = CGContext(data: nil, width: raw.width, height: raw.height, bitsPerComponent: 8, bytesPerRow: 0,
                               space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.draw(raw, in: CGRect(x: 0, y: 0, width: raw.width, height: raw.height))
            guard let cg = ctx.makeImage() else { return }
            NSLog("Island snapshot: rendered in \(raw.colorSpace?.name as String? ?? "?"), \(raw.bitsPerComponent) bpc")
            let rep = NSBitmapImageRep(cgImage: cg)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
    }

    func makeKeyIfNeeded() {
        if vm.isExpanded { panel.makeKey() }
    }
}
