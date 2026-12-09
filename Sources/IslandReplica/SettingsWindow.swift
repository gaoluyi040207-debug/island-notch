import AppKit
import Combine
import IslandShared
import ServiceManagement
import SwiftUI

final class SettingsWindowController {
    private var window: NSWindow?
    private var themeWatch: AnyCancellable?

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 520),
                             styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Island Settings"
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView())
            w.center()
            window = w
            // Dark (Black) keeps Settings dark like the notch; Liquid Glass follows the system appearance,
            // where the sidebar and controls already use the native glass material.
            themeWatch = AppSettings.shared.$theme.sink { [weak w] t in
                w?.appearance = t == .black ? NSAppearance(named: .darkAqua) : nil
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

enum SettingsPane: String, CaseIterable, Identifiable {
    case general = "General", display = "Display", notifications = "Notifications", sound = "Sound",
         shortcuts = "Shortcuts", system = "System", integrations = "Integrations", diagnostics = "Diagnostics", about = "About"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .display: return "macbook"
        case .notifications: return "bell.badge"
        case .sound: return "speaker.wave.2"
        case .shortcuts: return "command"
        case .system: return "gauge.with.dots.needle.67percent"
        case .integrations: return "puzzlepiece.extension"
        case .diagnostics: return "stethoscope"
        case .about: return "info.circle"
        }
    }
}

struct SettingsView: View {
    @State private var pane: SettingsPane = .general
    var body: some View {
        NavigationSplitView {
            List(SettingsPane.allCases, selection: $pane) { p in
                Label(p.rawValue, systemImage: p.icon).tag(p)
            }
            .navigationSplitViewColumnWidth(180)
        } detail: {
            Group {
                switch pane {
                case .general: GeneralPane()
                case .display: DisplayPane()
                case .notifications: NotificationsPane()
                case .sound: SoundPane()
                case .shortcuts: ShortcutsPane()
                case .system: SystemPane()
                case .integrations: IntegrationsPane()
                case .diagnostics: DiagnosticsPane()
                case .about: AboutPane()
                }
            }
            .formStyle(.grouped)
            .navigationTitle(pane.rawValue)
        }
        .frame(minWidth: 680, minHeight: 480)
    }
}

private struct GeneralPane: View {
    @ObservedObject var s = AppSettings.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    var body: some View {
        Form {
            Section("System") {
                Toggle("Launch at Login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                        catch { launchAtLogin = SMAppService.mainApp.status == .enabled }
                    }
            }
            Section("Interaction") {
                Toggle("Expand notch on hover", isOn: $s.expandOnHover)
                LabeledContent("Hover duration") {
                    Slider(value: $s.hoverDelay, in: 0...1, step: 0.05) { Text("") }
                    Text(String(format: "%.2fs", s.hoverDelay)).monospacedDigit().frame(width: 44)
                }
                Toggle("Auto-collapse on mouse leave", isOn: $s.autoCollapseOnLeave)
                Toggle("Dismiss auto reveal on outside click", isOn: $s.dismissOnOutsideClick)
                Toggle("Disable click-to-jump", isOn: $s.disableClickToJump)
                Toggle("Jump to the project window in VS Code, Cursor, Windsurf and Zed", isOn: $s.ideJumpOpensFolder)
                    .help("Opens the session's git folder in its IDE, which focuses the window showing it. If no window has exactly that folder open, the IDE opens a new one.")
            }
            KeepAwakeSection()
            ClipboardSection()
            Section("Visibility") {
                Toggle("Auto-hide when idle", isOn: $s.autoHideWhenIdle)
                Toggle("Hide in fullscreen", isOn: $s.hideInFullscreen)
                Picker("Idle session cleanup", selection: $s.idleTimeoutMinutes) {
                    Text("30 minutes").tag(30); Text("1 hour").tag(60); Text("2 hours (default)").tag(120)
                    Text("4 hours").tag(240); Text("8 hours").tag(480); Text("24 hours").tag(1440); Text("Never").tag(0)
                }
            }
        }
    }
}

private struct KeepAwakeSection: View {
    @ObservedObject var awake = KeepAwake.shared
    @ObservedObject var helper = FanControl.shared
    var body: some View {
        Section {
            Picker("Keep my Mac awake", selection: Binding(get: { awake.base }, set: { awake.choose($0) })) {
                Text("Off").tag(KeepAwake.Choice.off)
                Text("While agents work").tag(KeepAwake.Choice.agents)
            }
            Toggle("Keep working with the lid closed (on power only)", isOn: $awake.lidClosed)
                .disabled(awake.base == .off)
            if awake.lidClosed && helper.helper != .ready {
                HStack {
                    Text("Needs Island's helper; macOS asks for your password once.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(helper.helper == .installing ? "Installing…" : "Install Helper") { helper.installHelper() }
                        .disabled(helper.helper == .installing)
                }
            }
        } header: { Text("Keep Awake") } footer: {
            Text("While agents work: your Mac won't go to sleep while Claude Code or Codex is working, and for \(Int(KeepAwake.grace / 60)) minutes after. The screen can still turn off. For a timer or Always, click the cup in the Agents section. Island lets the Mac sleep if the battery drops to \(KeepAwake.minBattery)%. With the lid option, the Mac keeps running when you close it, only while plugged in and only while it's being kept awake.")
        }
        .onAppear { helper.refreshHelperState() }
    }
}

private struct ClipboardSection: View {
    @ObservedObject var store = ClipboardStore.shared
    @State private var confirmClear = false
    var body: some View {
        Section {
            Toggle("Save clipboard history", isOn: Binding(get: { store.enabled }, set: { store.setEnabled($0) }))
            Picker("Keep the last", selection: Binding(get: { store.limit }, set: { store.limit = $0 })) {
                ForEach(ClipboardStore.limits, id: \.self) { Text("\($0) items").tag($0) }
            }
            .disabled(!store.enabled)
            HStack {
                Button("Clear History…", role: .destructive) { confirmClear = true }
                    .disabled(store.items.isEmpty)
                Button("Privacy Settings…") { ClipboardStore.openPrivacySettings() }
            }
            .confirmationDialog("Delete all \(store.items.count) clipboard items, including pinned ones?", isPresented: $confirmClear) {
                Button("Delete All", role: .destructive) { store.clearAll() }
            } message: { Text("This can't be undone.") }
        } header: { Text("Clipboard") } footer: {
            Text("Island keeps what you copy on this Mac only. Items marked secret by password managers, and anything copied in Passwords, 1Password, Bitwarden or other password apps, are never saved. Pinned items don't count toward the limit.")
        }
    }
}

private struct DisplayPane: View {
    @ObservedObject var s = AppSettings.shared
    private var displayNames: [String] {
        var names = NSScreen.screens.map(\.localizedName)
        if !s.preferredDisplayName.isEmpty, !names.contains(s.preferredDisplayName) { names.append(s.preferredDisplayName) }
        return names
    }
    var body: some View {
        Form {
            Section {
                Picker("Notch style", selection: $s.theme) {
                    ForEach(AppTheme.allCases) { t in Text(t.title).tag(t) }
                }
                .pickerStyle(.segmented)
                .disabled(!AppTheme.glassSupported)
            } header: { Text("Appearance") } footer: {
                Text(AppTheme.glassSupported
                     ? "Liquid Glass turns the open notch, its tab bar and every control into the system's glass material. The closed notch stays black so it blends with the camera. With Reduce Transparency on, the notch uses Dark."
                     : "Liquid Glass needs macOS 26 or later. The notch uses Dark (Black).")
            }
            Section("Screen") {
                Picker("Show island on", selection: $s.displayChoice) {
                    ForEach(DisplayChoice.allCases) { c in Text(c.title).tag(c) }
                }
                .onChange(of: s.displayChoice) { _, c in
                    if c == .named, s.preferredDisplayName.isEmpty { s.preferredDisplayName = NSScreen.main?.localizedName ?? "" }
                }
                if s.displayChoice == .named {
                    Picker("Display", selection: $s.preferredDisplayName) {
                        ForEach(displayNames, id: \.self) { Text($0).tag($0) }
                    }
                    Text("If this display isn't connected, the island uses the built-in display.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Notch") {
                Picker("Layout", selection: $s.layout) {
                    ForEach(IslandLayout.allCases) { l in Text("\(l.title) — \(l.subtitle)").tag(l) }
                }
                .pickerStyle(.radioGroup)
                LabeledContent("Position") {
                    Slider(value: $s.islandOffset, in: -600...600, step: 10) { Text("") }
                    Text(s.islandOffset == 0 ? "Center" : "\(Int(s.islandOffset))").monospacedDigit().frame(width: 50)
                    Button("Reset") { s.islandOffset = 0 }.disabled(s.islandOffset == 0)
                }
                Text("Shift the island sideways if it covers menu bar items. On a notched display it then sits beside the notch.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Panel size") {
                LabeledContent("Max Panel Width") {
                    Slider(value: $s.panelWidth, in: 480...820, step: 10) { Text("") }
                    Text("\(Int(s.panelWidth))").monospacedDigit().frame(width: 40)
                }
                LabeledContent("Max Panel Height") {
                    Slider(value: $s.maxPanelHeight, in: 300...900, step: 10) { Text("") }
                    Text("\(Int(s.maxPanelHeight))").monospacedDigit().frame(width: 40)
                }
                LabeledContent("Content Font Size") {
                    Slider(value: $s.contentFontSize, in: 11...16, step: 0.5) { Text("") }
                    Text(String(format: "%.1f", s.contentFontSize)).monospacedDigit().frame(width: 40)
                }
            }
            Section("Session card") {
                Toggle("Show Project Name", isOn: $s.showProjectName)
                Toggle("Show AI Model", isOn: $s.showModel)
                Toggle("Show Context Usage", isOn: $s.showContextUsage)
                    .help("A ring on each session showing how full its context window is. Hover it for token counts.")
                Toggle("Show Terminal", isOn: $s.showTerminalTag)
                Toggle("Show Tasks", isOn: $s.showTasks)
                Toggle("Show Subagents", isOn: $s.showSubagents)
            }
            Section("Usage Limits") {
                Toggle("Show Usage Limits", isOn: $s.showUsage)
                Toggle("Also show on the closed island", isOn: $s.showUsageCollapsed).disabled(!s.showUsage)
                Picker("Display Value", selection: $s.usageValueMode) {
                    ForEach(UsageValueMode.allCases) { Text($0.title).tag($0) }
                }
            }
            Section {
                LabeledContent("Notch width") {
                    Slider(value: $s.notchWidthOverride, in: 0...300, step: 1) { Text("") }
                    Text(s.notchWidthOverride == 0 ? "Auto" : "\(Int(s.notchWidthOverride))").frame(width: 40)
                }
                LabeledContent("Notch height") {
                    Slider(value: $s.notchHeightOverride, in: 0...50, step: 1) { Text("") }
                    Text(s.notchHeightOverride == 0 ? "Auto" : "\(Int(s.notchHeightOverride))").frame(width: 40)
                }
            } header: { Text("Tuning") } footer: {
                Text("Fine-tune notch dimensions if your machine doesn't fit perfectly. 0 uses the macOS API value.")
            }
        }
    }
}

private struct NotificationsPane: View {
    @ObservedObject var s = AppSettings.shared
    var body: some View {
        Form {
            Section("Expansion") {
                Toggle("Expand the panel for questions", isOn: $s.autoExpandOnQuestion)
                Toggle("Expand the panel for completion notifications", isOn: $s.autoExpandOnTaskComplete)
                Toggle("Smart suppression", isOn: $s.smartSuppression)
                    .help("Don't auto-expand when the agent's terminal tab is in focus")
            }
            Section {
                Picker("macOS notifications", selection: $s.notifyMode) {
                    ForEach(NotifyMode.allCases) { Text($0.title).tag($0) }
                }
            } footer: {
                Text("For approvals, questions and finished turns. \"Not on my screen\" covers a closed lid, working on another display, or a fullscreen app hiding the island. Clicking a notification opens the island or jumps to the session. Approval notifications disappear once you answer.")
            }
            Section {
                LabeledContent("Auto reveal dwell") {
                    Slider(value: $s.completionDwell, in: 2...20, step: 1) { Text("") }
                    Text("\(Int(s.completionDwell))s").monospacedDigit().frame(width: 36)
                }
            } footer: {
                Text("How long the panel stays open for completion and warning reveals. Press ESC to close sooner.")
            }
        }
    }
}

private struct SoundPane: View {
    @ObservedObject var s = AppSettings.shared
    var body: some View {
        Form {
            Section {
                Toggle("Enable Sound Effects", isOn: $s.soundEnabled)
                LabeledContent("Volume") { Slider(value: $s.soundVolume, in: 0...1) { Text("") } }
                LabeledContent("Sound Theme") { Text("Built-in 8-bit").foregroundStyle(.secondary) }
            }
            ForEach(["Session", "Interactions", "System"], id: \.self) { section in
                Section(section) {
                    ForEach(SoundCategory.allCases.filter { $0.section == section }) { c in
                        HStack {
                            Toggle(isOn: Binding(get: { s.isSoundEnabled(c) }, set: { s.setSound(c, $0) })) {
                                VStack(alignment: .leading) {
                                    Text(c.title)
                                    Text(c.detail).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Button { SoundEngine.shared.play(c, force: true) } label: { Image(systemName: "play.fill") }
                                .buttonStyle(.borderless).help("Preview")
                        }
                    }
                }
            }
        }
    }
}

private struct ShortcutsPane: View {
    @ObservedObject var s = AppSettings.shared
    private let rows: [(String, String)] = [
        ("Open Switcher", "⌃⌥I"), ("Approve", "⌘Y"), ("Deny", "⌘N"), ("Bypass Permissions", "⇧⌘B"),
        ("Select Option", "⌘1 – ⌘9"), ("Jump to Terminal", "⌃G"), ("Navigate Sessions", "↑ ↓ ↩"), ("Collapse Panel", "Esc"),
    ]
    var body: some View {
        Form {
            Section {
                Toggle("Enable Keyboard Shortcuts", isOn: $s.keyboardShortcutsEnabled)
            } footer: { Text("Turn off every Island shortcut.") }
            Section {
                ForEach(rows, id: \.0) { r in
                    LabeledContent(r.0) { Text(r.1).font(.system(.body, design: .monospaced)).foregroundStyle(.secondary) }
                }
            } header: { Text("Panel Shortcuts") } footer: {
                Text("Panel shortcuts are active only while you're using the expanded panel: you opened it, or the pointer is on it. A panel that opens by itself never takes keys from the app you're typing in. Hold ⌘ to reveal hints on every button.")
            }
        }
    }
}

private struct IntegrationsPane: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var refresh = 0
    @State private var usageInstalled = HookInstaller.usageBridgeInstalled
    @State private var error: String?

    var body: some View {
        let dirs = HookInstaller.knownConfigDirs()
        Form {
            Section {
                ForEach(dirs, id: \.path) { dir in ConfigDirRow(dir: dir, error: $error, refresh: $refresh) }
                Button("Add Config Folder…") { addFolder() }
            } header: { Text("Claude Code config folders") } footer: {
                Text("Install the hooks in every folder you run Claude Code with: one per account if you use CLAUDE_CONFIG_DIR. Island lists ~/.claude, other ~/.claude-* folders it finds, and folders you add. Restart running sessions after installing. A timestamped backup of settings.json is kept before every change (the newest 5).")
            }
            .id(refresh)
            if CodexHookInstaller.isAvailable { CodexSection(error: $error, refresh: $refresh).id(refresh) }
            Section {
                HStack {
                    Text("Claude Usage Bridge")
                    Spacer()
                    Text(usageInstalled ? "Bridge installed" : "Not connected").foregroundStyle(usageInstalled ? .green : .secondary)
                    Button(usageInstalled ? "Remove bridge" : "Connect usage") {
                        do { if usageInstalled { try HookInstaller.removeUsageBridge() } else { try HookInstaller.installUsageBridge() } }
                        catch { self.error = error.localizedDescription }
                        usageInstalled = HookInstaller.usageBridgeInstalled
                    }
                }
            } footer: {
                Text("Claude usage limits arrive through Claude Code's Status Line (in ~/.claude). The bridge wraps your existing status line command; removing it restores the original.")
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        panel.message = "Choose a Claude Code config folder (the value of CLAUDE_CONFIG_DIR)"
        if panel.runModal() == .OK, let url = panel.url, !settings.extraConfigDirs.contains(url.path) {
            settings.extraConfigDirs.append(url.path)
            refresh += 1
        }
    }
}

private struct CodexSection: View {
    @Binding var error: String?
    @Binding var refresh: Int

    var body: some View {
        let count = CodexHookInstaller.installedEventCount
        let total = CodexHookInstaller.events.count
        let outdated = CodexHookInstaller.isOutdated
        let feature = CodexHookInstaller.hooksFeature
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Codex CLI")
                    Text((CodexHookInstaller.hooksURL.path as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if count == total && !outdated { Text("Installed").foregroundStyle(.green) }
                else if count == 0 { Text("Not installed").foregroundStyle(.secondary) }
                else { Text(outdated ? "Needs update" : "Partial (\(count)/\(total))").foregroundStyle(.orange) }
                if count > 0 {
                    if count < total || outdated { Button("Repair") { act { try CodexHookInstaller.install() } } }
                    Button("Uninstall") { act { try CodexHookInstaller.uninstall() } }
                } else {
                    Button("Install") { act { try CodexHookInstaller.install() } }
                }
            }
            if feature == .cannotEdit {
                Label("config.toml defines [features] with dotted keys or an inline table, so Island won't edit it. Add hooks = true there yourself.",
                      systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            if feature == .disabledByUser {
                Label("config.toml has hooks turned off under [features]. Codex won't run any hooks until you set hooks = true.",
                      systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            if let c = CodexHookInstaller.conflictingPermissionHook {
                Label("Another tool also has a Codex PermissionRequest hook (\(c.prefix(60))…). Codex runs them all; any Deny wins.",
                      systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
        } header: { Text("Codex") } footer: {
            Text("Codex asks you to trust new hooks the next time it starts. From the island you can Allow or Deny a Codex request, or hand it back with Answer in Terminal. Codex doesn't accept Bypass or \"always allow\" from hooks.")
        }
    }

    private func act(_ f: () throws -> Void) {
        do { try f(); error = nil } catch { self.error = error.localizedDescription }
        refresh += 1
    }
}

private struct ConfigDirRow: View {
    let dir: URL
    @Binding var error: String?
    @Binding var refresh: Int

    var body: some View {
        let count = HookInstaller.installedEventCount(in: dir)
        let total = HookInstaller.events.count
        let outdated = HookInstaller.isOutdated(in: dir)
        let conflict = HookInstaller.conflictingPermissionHook(in: dir)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text((dir.path as NSString).abbreviatingWithTildeInPath).font(.system(.body, design: .monospaced))
                    Text("settings.json").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                status(count: count, total: total, outdated: outdated)
                if count > 0 {
                    if count < total || outdated { Button("Repair") { act { try HookInstaller.install(in: dir) } } }
                    Button("Uninstall") { act { try HookInstaller.uninstall(in: dir) } }
                } else {
                    Button("Install") { act { try HookInstaller.install(in: dir) } }
                }
                if AppSettings.shared.extraConfigDirs.contains(dir.path) {
                    Button { AppSettings.shared.extraConfigDirs.removeAll { $0 == dir.path }; refresh += 1 } label: {
                        Image(systemName: "minus.circle")
                    }.buttonStyle(.borderless).help("Stop listing this folder")
                }
            }
            if let conflict {
                Label("Another app also handles PermissionRequest hooks here (\(conflict.prefix(60))…). Approvals may be answered by whichever replies first.",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private func status(count: Int, total: Int, outdated: Bool) -> some View {
        if count == total && !outdated { Text("Installed").foregroundStyle(.green) }
        else if count == 0 { Text("Not installed").foregroundStyle(.secondary) }
        else if count < total { Text("Partial (\(count)/\(total))").foregroundStyle(.orange) }
        else { Text("Needs update").foregroundStyle(.orange) }
    }

    private func act(_ f: () throws -> Void) {
        do { try f(); error = nil } catch { self.error = error.localizedDescription }
        refresh += 1
    }
}

/// Why aren't my sessions showing up? Hooks per config folder, whether events reach the app,
/// a live end-to-end test through the real bridge binary, and the bridge's own error log.
private struct DiagnosticsPane: View {
    @ObservedObject private var store = SessionStore.current ?? SessionStore()
    @State private var testResult: String?
    @State private var logTail: [String] = DiagnosticsPane.readLogTail()

    var body: some View {
        Form {
            Section("Hooks") {
                ForEach(HookInstaller.knownConfigDirs(), id: \.path) { dir in
                    let n = HookInstaller.installedEventCount(in: dir)
                    LabeledContent((dir.path as NSString).abbreviatingWithTildeInPath) {
                        Text(n == HookInstaller.events.count ? (HookInstaller.isOutdated(in: dir) ? "Installed, needs update" : "Installed")
                             : n == 0 ? "Not installed" : "Partial (\(n)/\(HookInstaller.events.count))")
                            .foregroundStyle(n == HookInstaller.events.count ? .green : n == 0 ? .secondary : .orange)
                    }
                }
                if CodexHookInstaller.isAvailable {
                    let n = CodexHookInstaller.installedEventCount, t = CodexHookInstaller.events.count
                    LabeledContent("Codex (\((CodexHookInstaller.home.path as NSString).abbreviatingWithTildeInPath))") {
                        Text(n == t ? (CodexHookInstaller.hooksFeature == .disabledByUser ? "Installed, but hooks are off in config.toml" : "Installed")
                             : n == 0 ? "Not installed" : "Partial (\(n)/\(t))")
                            .foregroundStyle(n == t && CodexHookInstaller.hooksFeature != .disabledByUser ? .green : n == 0 ? .secondary : .orange)
                    }
                }
                LabeledContent("Bridge binary") {
                    Text(FileManager.default.isExecutableFile(atPath: IslandPaths.installedBridge.path) ? "Present" : "Missing: open Integrations and install")
                        .foregroundStyle(FileManager.default.isExecutableFile(atPath: IslandPaths.installedBridge.path) ? .green : .red)
                }
            }
            Section("Events") {
                LabeledContent("Received since launch") { Text("\(store.eventCount)").monospacedDigit() }
                if let e = store.lastEvent {
                    LabeledContent("Last event") {
                        Text("\(e.event) · \(e.project.isEmpty ? "?" : e.project) · \(e.terminal) · \(e.date.formatted(.relative(presentation: .named)))")
                    }
                } else {
                    LabeledContent("Last event") { Text("None yet. Start or restart a Claude Code session.").foregroundStyle(.secondary) }
                }
                HStack {
                    Button("Send Test Event") { sendTest() }
                    if let testResult { Text(testResult).font(.caption).foregroundStyle(testResult.hasPrefix("✓") ? .green : .red) }
                }
            }
            Section {
                if logTail.isEmpty { Text("No bridge errors logged.").foregroundStyle(.secondary) }
                ForEach(Array(logTail.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
                HStack {
                    Button("Refresh") { logTail = Self.readLogTail() }
                    Button("Show Log in Finder") { NSWorkspace.shared.activateFileViewerSelecting([IslandPaths.bridgeLog]) }
                }
            } header: { Text("Bridge log (problems only)") } footer: {
                Text("\"socket connect failed\" means a hook ran while Island wasn't running or its socket was missing.")
            }
        }
    }

    /// Runs the installed bridge with a synthetic SessionStart, exactly as a hook would, and checks
    /// that it arrives; then ends the test session.
    private func sendTest() {
        testResult = "Sending…"
        let before = store.eventCount
        let bridge = IslandPaths.installedBridge.path
        guard FileManager.default.isExecutableFile(atPath: bridge) else { testResult = "✗ Bridge binary missing"; return }
        DispatchQueue.global().async {
            let start = #"{"hook_event_name":"SessionStart","session_id":"island-diagnostics","cwd":"/island-diagnostics"}"#
            let end = #"{"hook_event_name":"SessionEnd","session_id":"island-diagnostics","cwd":"/island-diagnostics"}"#
            Self.pipe(start, to: bridge)
            Thread.sleep(forTimeInterval: 0.6)
            DispatchQueue.main.async {
                testResult = store.eventCount > before
                    ? "✓ The bridge reached Island. If sessions still don't appear, check the hooks above and restart Claude Code."
                    : "✗ Not received: see the bridge log below."
                logTail = Self.readLogTail()
            }
            Self.pipe(end, to: bridge)
        }
    }

    private static func pipe(_ json: String, to bridge: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bridge)
        p.arguments = ["--source", "claude"]
        let inPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = FileHandle.nullDevice
        try? p.run()
        inPipe.fileHandleForWriting.write(Data(json.utf8))
        try? inPipe.fileHandleForWriting.close()
        p.waitUntilExit()
    }

    /// Last few non-routine lines of the bridge log (failures, abandoned approvals).
    static func readLogTail() -> [String] {
        guard let text = try? String(contentsOf: IslandPaths.bridgeLog, encoding: .utf8) else { return [] }
        let interesting = text.split(separator: "\n").suffix(400).filter {
            $0.contains("failed") || $0.contains("no response") || $0.contains("abandoned")
        }
        return interesting.suffix(6).map(String.init)
    }
}

private struct SystemPane: View {
    @ObservedObject var s = AppSettings.shared
    @ObservedObject var fans = FanControl.shared
    var body: some View {
        Form {
            Section("Display") {
                Picker("Temperature unit", selection: $s.useFahrenheit) {
                    Text("Celsius (°C)").tag(false); Text("Fahrenheit (°F)").tag(true)
                }
            }
            Section {
                LabeledContent("Fan helper") {
                    switch fans.helper {
                    case .ready: Text("Installed").foregroundStyle(.green)
                    case .installing: Text("Installing…")
                    case .outdated: Text("Needs reinstalling").foregroundStyle(.orange)
                    case .notInstalled: Text("Not installed").foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button(fans.helper == .ready ? "Reinstall" : "Install") { fans.installHelper() }
                        .disabled(fans.helper == .installing)
                    if fans.helper != .notInstalled {
                        Button("Uninstall", role: .destructive) { fans.uninstallHelper() }
                    }
                }
                if let p = fans.problem { Text(p).foregroundStyle(.red).font(.caption) }
            } header: { Text("Fan control") } footer: {
                Text("Changing fan speed (and keeping the Mac running with the lid closed) needs a small helper that runs with administrator rights, so macOS asks for your password once. It only accepts commands from your account, keeps every speed inside the fan's safe range, and when Island quits it hands the fans back to macOS and turns lid-close sleep back on. Island always starts with the fans on Auto.")
            }
        }
        .onAppear { fans.refreshHelperState() }
    }
}

private struct AboutPane: View {
    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    PixelPet(mood: .done, cell: 5, showGlyph: true)
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 14).fill(.black))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Island").font(Theme.pixelFont(22))
                        Text("A notch companion for your AI coding agents").foregroundStyle(.secondary)
                        Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Button("Remove All Auto-Configuration", role: .destructive) {
                    try? HookInstaller.uninstall()
                    try? HookInstaller.removeUsageBridge()
                }
            } footer: { Text("Removes Island's hooks and status line bridge from Claude Code.") }
        }
    }
}
