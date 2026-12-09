import Foundation
import IslandShared

/// Headless commands, so scripts and AI agents can set Island up without clicking through Settings.
/// They use the same installers as Settings → Integrations: settings files are backed up first,
/// only Island's own entries change, and a file that can't be parsed is left alone.
///
///   Island --install-hooks     add hooks for Claude Code (and Codex, if installed)
///   Island --uninstall-hooks   remove them
///   Island --hooks-status      show what is installed
enum IslandCLI {
    /// Runs a CLI command and exits if one was given; returns normally to launch the app otherwise.
    static func runIfRequested(_ args: [String] = CommandLine.arguments) {
        let commands = ["--install-hooks", "--uninstall-hooks", "--hooks-status", "--help"]
        guard let cmd = args.dropFirst().first(where: commands.contains) else { return }
        switch cmd {
        case "--install-hooks": exit(install())
        case "--uninstall-hooks": exit(uninstall())
        case "--hooks-status": exit(status())
        default:
            print("""
            Usage: Island [--install-hooks | --uninstall-hooks | --hooks-status]
              --install-hooks    Add Island's hooks for Claude Code (and Codex, if installed)
              --uninstall-hooks  Remove Island's hooks
              --hooks-status     Show which hooks are installed
            With no option, Island starts normally.
            """)
            exit(0)
        }
    }

    private static func tilde(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }

    private static func install() -> Int32 {
        var failed = false
        let claudeDir = HookInstaller.defaultConfigDir
        do {
            try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
            try HookInstaller.install(in: claudeDir)
            print("✓ Claude Code: \(HookInstaller.installedEventCount(in: claudeDir))/\(HookInstaller.events.count) hooks in \(tilde(HookInstaller.settingsURL(claudeDir)))")
            if let other = HookInstaller.conflictingPermissionHook(in: claudeDir) {
                print("! Claude Code: another PermissionRequest hook is installed (\(other)). Both apps will receive approvals; whichever answers first wins.")
            }
        } catch {
            failed = true
            print("✗ Claude Code: \(error.localizedDescription)")
        }
        if CodexHookInstaller.isAvailable {
            do {
                try CodexHookInstaller.install()
                print("✓ Codex: \(CodexHookInstaller.installedEventCount)/\(CodexHookInstaller.events.count) hooks in \(tilde(CodexHookInstaller.hooksURL)). Codex asks you to trust them the next time it starts.")
            } catch {
                failed = true
                print("✗ Codex: \(error.localizedDescription)")
            }
        } else {
            print("– Codex: not found (\(tilde(CodexHookInstaller.home))), skipped")
        }
        if !failed { print("Restart any running Claude Code or Codex sessions so they pick up the hooks.") }
        return failed ? 1 : 0
    }

    private static func uninstall() -> Int32 {
        var failed = false
        do {
            try HookInstaller.uninstall(in: HookInstaller.defaultConfigDir)
            print("✓ Claude Code: hooks removed")
        } catch { failed = true; print("✗ Claude Code: \(error.localizedDescription)") }
        if CodexHookInstaller.isAvailable {
            do { try CodexHookInstaller.uninstall(); print("✓ Codex: hooks removed") }
            catch { failed = true; print("✗ Codex: \(error.localizedDescription)") }
        }
        return failed ? 1 : 0
    }

    private static func status() -> Int32 {
        let dir = HookInstaller.defaultConfigDir
        let n = HookInstaller.installedEventCount(in: dir), total = HookInstaller.events.count
        let outdated = HookInstaller.isOutdated(in: dir)
        print("Claude Code: \(n)/\(total) hooks\(outdated ? " (outdated, run --install-hooks)" : "") in \(tilde(HookInstaller.settingsURL(dir)))")
        if CodexHookInstaller.isAvailable {
            print("Codex: \(CodexHookInstaller.installedEventCount)/\(CodexHookInstaller.events.count) hooks in \(tilde(CodexHookInstaller.hooksURL))")
        } else {
            print("Codex: not found")
        }
        let bridge = FileManager.default.isExecutableFile(atPath: IslandPaths.installedBridge.path)
        print("Bridge: \(bridge ? "installed" : "missing") at \(tilde(IslandPaths.installedBridge))")
        return n == total && !outdated && bridge ? 0 : 1
    }
}
