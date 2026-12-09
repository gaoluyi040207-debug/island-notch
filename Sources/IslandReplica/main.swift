import AppKit
import Carbon
import Combine
import IslandShared
import notify

final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = SessionStore()
    lazy var vm = IslandViewModel(store: store)
    let server = SocketServer()
    let settingsWindow = SettingsWindowController()
    var notch: NotchWindowController?
    private var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(CommandLine.arguments.contains("--regular") || Bundle.main.object(forInfoDictionaryKey: "IslandDebugRegular") != nil ? .regular : .accessory)
        FontLoader.registerBundledFonts()
        HookInstaller.installBridgeBinary()
        ModifierState.shared.start()
        UsageReader.shared.start()
        NowPlaying.shared.start()
        KeepAwake.shared.start(store: store)
        _ = ClipboardStore.shared // starts recording if the user turned history on
        WindowManager.shared.start() // watches window drags while snapping is on

        SoundEngine.shared.isMuted = { [weak self] in self?.vm.muted ?? false }
        store.onSound = { SoundEngine.shared.play($0) }
        server.onEnvelope = { [weak self] env, conn in self?.store.ingest(env, connection: conn) }
        do { try server.start() } catch { NSLog("Island: socket failed: \(error)") }

        vm.openSettings = { [weak self] in self?.settingsWindow.show() }
        vm.onExpandedChanged = { [weak self] expanded in self?.panelShortcuts(expanded) }
        notch = NotchWindowController(vm: vm)
        Notifier.shared.start()
        Notifier.shared.onOpen = { [weak self] sid in
            guard let self, let s = self.store.sessions[sid] else { return }
            if self.store.pending.contains(where: { $0.sessionId == sid && $0.isBlocking }) {
                self.vm.expand(.click) // answer it on the island
            } else {
                self.vm.jump(to: s)
            }
        }
        registerGlobalShortcut()
        AppSettings.shared.$keyboardShortcutsEnabled.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.registerGlobalShortcut() }
        }.store(in: &bag)

        if CommandLine.arguments.contains("--settings") { settingsWindow.show() }
        installDebugHooks()
    }

    /// `notifyutil -p local.island.snapshot` writes ~/.island-replica/snapshot.png;
    /// `notifyutil -p local.island.expand` / `.collapse` drive the panel for testing.
    private func installDebugHooks() {
        var token: Int32 = 0
        notify_register_dispatch("local.island.snapshot", &token, .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.notch?.snapshot(to: IslandPaths.home.appendingPathComponent("snapshot.png")) }
        }
        notify_register_dispatch("local.island.expand", &token, .main) { [weak self] _ in self?.vm.expand(.switcher) }
        notify_register_dispatch("local.island.collapse", &token, .main) { [weak self] _ in self?.vm.collapse() }
        notify_register_dispatch("local.island.settings", &token, .main) { [weak self] _ in self?.settingsWindow.show() }
        notify_register_dispatch("local.island.installhelper", &token, .main) { _ in FanControl.shared.installHelper() }
        // Keep Awake test hooks: local.island.awake.{off,agents,30,always,test15,lid.on,lid.off}
        let awake = KeepAwake.shared
        let awakeHooks: [(String, () -> Void)] = [
            ("off", { awake.choose(.off) }), ("agents", { awake.choose(.agents) }),
            ("30", { awake.choose(.minutes(30)) }), ("always", { awake.choose(.always) }),
            ("test15", { awake.startTestTimer(seconds: 15) }),
            ("lid.on", { awake.lidClosed = true }), ("lid.off", { awake.lidClosed = false }),
        ]
        for (name, run) in awakeHooks {
            notify_register_dispatch("local.island.awake.\(name)", &token, .main) { _ in run() }
        }
        notify_register_dispatch("local.island.keepawake", &token, .main) { [weak self] _ in
            self?.vm.expand(.click); self?.vm.selectTab(.agents); self?.vm.showKeepAwake = true
        }
        // Window zone test hooks: local.island.windows.{<layout>,testdrag,diag}
        let wm = WindowManager.shared
        for l in ZoneLayout.allCases {
            notify_register_dispatch("local.island.windows.\(l.rawValue)", &token, .main) { _ in wm.choose(l) }
        }
        notify_register_dispatch("local.island.windows.testdrag", &token, .main) { _ in wm.debugDrag() }
        notify_register_dispatch("local.island.windows.diag", &token, .main) { _ in
            wm.writeDiagnostics(to: IslandPaths.home.appendingPathComponent("windows-diag.txt"))
        }
        for t in NookTab.allCases {
            notify_register_dispatch("local.island.tab.\(t.rawValue)", &token, .main) { [weak self] _ in self?.openSection(t) }
        }
    }

    /// Opens the notch on a section (⌃⌥1…5, like NotchNook's navigation shortcuts).
    private func openSection(_ t: NookTab) {
        if vm.isExpanded && vm.tab == t { vm.collapse(); return }
        vm.expand(.click)
        vm.selectTab(t)
    }

    func applicationWillTerminate(_ notification: Notification) {
        for p in store.pending { store.resolve(p, with: .passThrough) }
        server.stop()
    }

    private func registerGlobalShortcut() {
        guard AppSettings.shared.keyboardShortcutsEnabled else { HotKeyCenter.shared.unregister(group: "global"); return }
        let ctrlOpt = HotKeyCenter.Combo.ctrl | HotKeyCenter.Combo.opt
        var combos: [(HotKeyCenter.Combo, () -> Void)] = [
            (.key(kVK_ANSI_I, ctrlOpt), { [weak self] in
                self?.vm.toggleSwitcher()
                self?.notch?.makeKeyIfNeeded()
            }),
        ]
        for (t, code) in zip(NookTab.allCases, HotKeyCenter.Combo.digitCodes) {
            combos.append((.key(code, ctrlOpt), { [weak self] in self?.openSection(t) }))
        }
        // ⌃⌥⌘1–6 pick how displays are divided into zones.
        for (l, code) in zip(ZoneLayout.allCases, HotKeyCenter.Combo.digitCodes) {
            combos.append((.key(code, ctrlOpt | HotKeyCenter.Combo.cmd), { WindowManager.shared.choose(l) }))
        }
        HotKeyCenter.shared.register(group: "global", combos)
    }

    /// Panel-only shortcuts, live while expanded.
    private func panelShortcuts(_ expanded: Bool) {
        typealias C = HotKeyCenter.Combo
        guard expanded, vm.wantsPanelShortcuts, AppSettings.shared.keyboardShortcutsEnabled else {
            HotKeyCenter.shared.unregister(group: "panel"); return
        }
        var combos: [(C, () -> Void)] = [
            (.key(kVK_Escape), { [weak self] in self?.vm.handleShortcut(.escape) }),
            (.key(kVK_ANSI_Y, C.cmd), { [weak self] in self?.vm.handleShortcut(.allow) }),
            (.key(kVK_ANSI_N, C.cmd), { [weak self] in self?.vm.handleShortcut(.deny) }),
            (.key(kVK_ANSI_B, C.cmd | C.shift), { [weak self] in self?.vm.handleShortcut(.bypass) }),
            (.key(kVK_ANSI_G, C.ctrl), { [weak self] in self?.vm.handleShortcut(.jump) }),
        ]
        for (i, code) in C.digitCodes.enumerated() {
            combos.append((.key(code, C.cmd), { [weak self] in self?.vm.handleShortcut(.option(i + 1)) }))
        }
        if vm.reason == .switcher {
            combos += [
                (.key(kVK_UpArrow), { [weak self] in self?.vm.handleShortcut(.up) }),
                (.key(kVK_DownArrow), { [weak self] in self?.vm.handleShortcut(.down) }),
                (.key(kVK_Return), { [weak self] in self?.vm.handleShortcut(.enter) }),
            ]
        }
        HotKeyCenter.shared.register(group: "panel", combos)
    }
}

IslandCLI.runIfRequested() // headless setup commands exit here; see CLI.swift

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
