import AppKit
import Foundation

/// "Click to jump": bring the session's terminal/IDE forward, selecting the exact tab/pane where
/// the host can be driven (Terminal.app and iTerm2 via AppleScript, tmux, WezTerm and kitty via
/// their CLIs, VS Code-family IDEs by opening the project folder, which focuses its window).
enum TerminalJumper {
    static func bundleIdentifier(for t: TerminalInfo) -> String? {
        if let b = t.bundleId { return b }
        switch t.termProgram {
        case "Apple_Terminal": return "com.apple.Terminal"
        case "iTerm.app": return "com.googlecode.iterm2"
        case "ghostty": return "com.mitchellh.ghostty"
        case "WarpTerminal": return "dev.warp.Warp-Stable"
        case "WezTerm": return "com.github.wez.wezterm"
        case "vscode": return "com.microsoft.VSCode"
        case "kitty": return "net.kovidgoyal.kitty"
        default: return nil
        }
    }

    /// tty must look like `/dev/ttysNNN`. Values are interpolated into AppleScript, so reject anything else.
    static func isValidTTY(_ tty: String) -> Bool {
        let prefix = "/dev/ttys"
        guard tty.hasPrefix(prefix) else { return false }
        let digits = tty.utf8.dropFirst(prefix.utf8.count)
        return (1...4).contains(digits.count) && digits.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }

    /// iTerm2 session id (the part after the last ':' of `ITERM_SESSION_ID`): 1-64 hex digits or dashes.
    static func isValidITermSessionId(_ id: String) -> Bool {
        guard (1...64).contains(id.utf8.count) else { return false }
        return id.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x46) || ($0 >= 0x61 && $0 <= 0x66) || $0 == 0x2D }
    }

    /// Validates the full `ITERM_SESSION_ID` value (`w0t0p0:GUID`) by its session-id part.
    static func isValidITermEnvValue(_ v: String) -> Bool {
        guard let last = v.split(separator: ":", omittingEmptySubsequences: false).last else { return false }
        return isValidITermSessionId(String(last))
    }

    /// IDEs that focus the window already showing a folder when asked to open it.
    static let folderFocusingIDEs: Set<String> = [
        "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.vscodium",
        "com.todesktop.230313mzl4w4u92", // Cursor
        "com.exafunction.windsurf", "dev.zed.Zed", "dev.zed.Zed-Preview",
    ]

    static func jump(to s: AgentSession) {
        let bundle = bundleIdentifier(for: s.terminal)
        DispatchQueue.global(qos: .userInitiated).async {
            // Inside tmux: switch tmux to the pane first, then find the outer terminal tab by the
            // tty of the tmux client showing that session.
            var tty = s.terminal.tty
            if let pane = s.terminal.tmuxPane, let clientTTY = Tmux.focus(pane: pane, socket: s.terminal.tmuxSocket) {
                tty = clientTTY
            }
            var handled = false
            switch bundle {
            case "com.apple.Terminal"?:
                if let tty { handled = focusTerminalApp(tty: tty) }
            case "com.googlecode.iterm2"?:
                let sid = s.terminal.tmuxPane == nil ? s.terminal.itermSessionId?.split(separator: ":").last.map(String.init) : nil
                handled = focusITerm(sessionId: sid, tty: tty)
            case "com.github.wez.wezterm"?:
                // Selects the pane inside WezTerm; the app is still brought forward below.
                if let pane = s.terminal.weztermPane, let cli = appBinary(bundle!, "wezterm") {
                    _ = Shell.run(cli, ["cli", "activate-pane", "--pane-id", pane])
                }
            case "net.kovidgoyal.kitty"?:
                if let id = s.terminal.kittyWindowId, let to = s.terminal.kittyListenOn, let cli = appBinary(bundle!, "kitty") {
                    _ = Shell.run(cli, ["@", "--to", to, "focus-window", "--match", "id:\(id)"])
                }
            // Opt-in: if the IDE doesn't have exactly that folder open, it opens a new window.
            case let b? where folderFocusingIDEs.contains(b) && AppSettings.shared.ideJumpOpensFolder:
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: b) {
                    let folder = projectRoot(for: s.cwd)
                    let cfg = NSWorkspace.OpenConfiguration()
                    cfg.activates = true
                    NSWorkspace.shared.open([URL(fileURLWithPath: folder)], withApplicationAt: url, configuration: cfg)
                    handled = true
                }
            default: break
            }
            if !handled {
                DispatchQueue.main.async { activate(bundle: bundle, cwd: s.cwd) }
            }
        }
    }

    /// True only when we can positively tell the session's own tab is the one in front.
    /// Same app but another tab, a tmux pane, or a terminal we can't query → false, so
    /// smart suppression never hides a request the user can't see.
    static func isFrontmost(_ s: AgentSession) -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
              let bundle = bundleIdentifier(for: s.terminal), bundle == front else { return false }
        if s.terminal.tmuxPane != nil { return false } // the visible tmux window may be another one
        if bundle == "com.apple.Terminal", let tty = s.terminal.tty {
            guard isValidTTY(tty) else { return false }
            return runAppleScript("""
            tell application "Terminal"
                if (count of windows) is 0 then return "no"
                if tty of selected tab of front window is "\(tty)" then return "ok"
            end tell
            return "no"
            """)
        }
        if bundle == "com.googlecode.iterm2", let sid = s.terminal.itermSessionId?.split(separator: ":").last.map(String.init) {
            guard isValidITermSessionId(sid) else { return false }
            return runAppleScript("""
            tell application "iTerm2"
                if current window is missing value then return "no"
                if unique id of current session of current window is "\(sid)" then return "ok"
            end tell
            return "no"
            """)
        }
        return false
    }

    // MARK: hosts

    private static func focusTerminalApp(tty: String) -> Bool {
        guard isValidTTY(tty) else { return false }
        return runAppleScript("""
        tell application "Terminal"
            repeat with w in windows
                repeat with t in tabs of w
                    if tty of t is "\(tty)" then
                        set selected of t to true
                        set index of w to 1
                        activate
                        return "ok"
                    end if
                end repeat
            end repeat
        end tell
        """)
    }

    /// Matches by iTerm2 session id when known, else by tty (needed for tmux, where the
    /// session id inside tmux is the client's, not the pane's).
    private static func focusITerm(sessionId: String?, tty: String?) -> Bool {
        if let sessionId, !isValidITermSessionId(sessionId) { return false }
        if let tty, !isValidTTY(tty) { return false }
        let test: String
        if let sessionId { test = "unique id of s is \"\(sessionId)\"" } else if let tty { test = "tty of s is \"\(tty)\"" } else { return false }
        return runAppleScript("""
        tell application "iTerm2"
            repeat with w in windows
                repeat with t in tabs of w
                    repeat with s in sessions of t
                        if \(test) then
                            select w
                            tell t to select
                            tell s to select
                            activate
                            return "ok"
                        end if
                    end repeat
                end repeat
            end repeat
        end tell
        """)
    }

    /// The folder an IDE most likely has open: the enclosing git root, else the cwd itself.
    static func projectRoot(for cwd: String) -> String {
        var url = URL(fileURLWithPath: cwd)
        let fm = FileManager.default
        while url.path != "/" {
            if fm.fileExists(atPath: url.appendingPathComponent(".git").path) { return url.path }
            url.deleteLastPathComponent()
        }
        return cwd
    }

    private static func appBinary(_ bundle: String, _ name: String) -> String? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return nil }
        let p = app.appendingPathComponent("Contents/MacOS/\(name)").path
        return FileManager.default.isExecutableFile(atPath: p) ? p : nil
    }

    private static func activate(bundle: String?, cwd: String) {
        if let bundle, let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first {
            app.unhide()
            app.activate(options: [.activateAllWindows])
            return
        }
        if let bundle, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
            return
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: cwd))
    }

    @discardableResult
    private static func runAppleScript(_ source: String) -> Bool {
        var err: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&err)
        return err == nil && result?.stringValue == "ok"
    }
}

/// tmux control for jump-to-pane.
enum Tmux {
    static var binary: String? {
        ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux", "/run/current-system/sw/bin/tmux"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Selects the pane's window and pane, switches the attached client to its session, and
    /// returns that client's tty (the outer terminal tab), if any client is attached.
    static func focus(pane: String, socket: String?) -> String? {
        guard let bin = binary else { return nil }
        let base = socket.map { ["-S", $0] } ?? []
        guard let session = Shell.output(bin, base + ["display-message", "-p", "-t", pane, "#{session_name}"])?
            .trimmingCharacters(in: .whitespacesAndNewlines), !session.isEmpty else { return nil }
        _ = Shell.run(bin, base + ["select-window", "-t", pane])
        _ = Shell.run(bin, base + ["select-pane", "-t", pane])
        // tty first, then a space: tty paths have no spaces, session names may (tmux escapes tabs).
        let clients = (Shell.output(bin, base + ["list-clients", "-F", "#{client_tty} #{session_name}"]) ?? "")
            .split(separator: "\n").map { $0.split(separator: " ", maxSplits: 1).map(String.init) }
        if let c = clients.first(where: { $0.count == 2 && $0[1] == session }) { return c[0] }
        // No client on that session: move the most recent client to it.
        guard let c = clients.first, c.count == 2 else { return nil }
        _ = Shell.run(bin, base + ["switch-client", "-c", c[0], "-t", pane])
        return c[0]
    }
}

/// Tiny synchronous process runner (only used off the main thread).
enum Shell {
    @discardableResult
    static func run(_ path: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    static func output(_ path: String, _ args: [String]) -> String? {
        let p = Process()
        let pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}
