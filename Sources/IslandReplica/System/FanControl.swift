import AppKit
import CryptoKit
import Foundation
import IslandShared

/// Island's side of fan control. Changing fan speed needs root, so a tiny helper is installed once
/// as a LaunchDaemon (macOS asks for an administrator password). Island keeps one connection open
/// while a manual mode is on; if Island quits or crashes, the helper hands the fans back to macOS.
/// Every launch starts in Auto.
final class FanControl: ObservableObject {
    static let shared = FanControl()

    enum Mode: Hashable {
        /// macOS decides (Apple's default).
        case auto
        /// Every fan at its maximum.
        case max
        /// A fixed share of each fan's min–max range, 0…1.
        case custom(Double)
    }

    enum HelperState: Equatable { case notInstalled, installing, ready, outdated }

    @Published private(set) var mode: Mode = .auto
    @Published private(set) var helper: HelperState = .notInstalled
    /// Plain-language problem to show under the controls, cleared on the next success.
    @Published private(set) var problem: String?

    private var fd: Int32 = -1
    private let queue = DispatchQueue(label: "island.fan-control")
    private var wakeObserver: NSObjectProtocol?
    /// Mode picked before the helper was installed; applied once it's running.
    private var afterInstall: Mode?

    private init() {
        refreshHelperState()
        // The helper re-applies a pinned speed every 2 s; after sleep, push it at once.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.mode != .auto else { return }
            self.set(self.mode)
        }
    }

    var hasFans: Bool { !SystemMonitor.shared.fans.isEmpty }

    func refreshHelperState() {
        guard FileManager.default.fileExists(atPath: FanHelper.installedBinary) else { helper = .notInstalled; return }
        queue.async { [weak self] in
            let reply = self?.send("hello")
            DispatchQueue.main.async {
                guard let self, self.helper != .installing else { return }
                if reply == "ok \(FanHelper.version)" {
                    self.helper = .ready
                    if let m = self.afterInstall { self.afterInstall = nil; self.set(m) }
                }
                else if reply?.hasPrefix("ok") == true { self.helper = .outdated }
                else { self.helper = FileManager.default.fileExists(atPath: FanHelper.plist) ? .outdated : .notInstalled }
            }
        }
    }

    // MARK: modes

    func set(_ m: Mode) {
        guard helper == .ready else {
            // One click even the first time: install, then apply what was asked for.
            guard m != .auto, helper != .installing else { return }
            afterInstall = m
            installHelper()
            return
        }
        let fans = SystemMonitor.shared.fans
        mode = m
        queue.async { [weak self] in
            guard let self else { return }
            var error: String?
            switch m {
            case .auto:
                if let r = self.send("auto"), r != "ok" { error = Self.describe(r) }
                // Lid-closed keep-awake shares this connection; closing it would end that too.
                if !self.lidHeld { self.disconnect() }
            case .max, .custom:
                let level: Double = { if case .custom(let l) = m { return l }; return 1 }()
                for f in fans {
                    let rpm = (f.min + (f.max - f.min) * level).rounded()
                    guard let r = self.send("set \(f.id) \(Int(rpm))") else { error = "Island lost contact with its fan helper. Try reinstalling it in Settings → System."; break }
                    if r != "ok" { error = Self.describe(r); break }
                }
            }
            DispatchQueue.main.async {
                self.problem = error
                if error != nil, m != .auto { self.mode = .auto; self.queue.async { _ = self.send("auto") } }
            }
        }
    }

    // MARK: lid-closed keep awake

    /// Island asked the helper to keep the Mac running with the lid closed (only touched on `queue`).
    private var lidHeld = false

    /// Asks the helper to turn lid-close sleep off (`pmset disablesleep 1`) or back on. The helper
    /// turns it back on by itself if Island disconnects, so a crash can't leave the Mac sleepless.
    func holdLidAwake(_ on: Bool, done: @escaping (Bool) -> Void) {
        let fansAuto = mode == .auto
        queue.async { [weak self] in
            guard let self else { return }
            let ok = self.send(on ? "lid 1" : "lid 0") == "ok"
            self.lidHeld = on && ok
            if !self.lidHeld, fansAuto { self.disconnect() }
            DispatchQueue.main.async { done(on && ok) }
        }
    }

    private static func describe(_ reply: String) -> String {
        let reason = reply.hasPrefix("err ") ? String(reply.dropFirst(4)) : reply
        return "Couldn't change the fans: \(reason)."
    }

    // MARK: install

    /// Copies the helper into /Library and starts it. macOS shows its own password prompt.
    ///
    /// The root script never runs a user-writable file: its text goes inline into the AppleScript
    /// call. The helper bytes are hashed here, before the prompt, and root checks that hash (and the
    /// code signature) on its own private copy before installing it, so swapping the bundled helper
    /// while the prompt is open aborts the install.
    /// Residual risk: same-user code that can rewrite Island.app itself before the user clicks is out
    /// of scope here; a Developer-ID-signed SMAppService daemon is the full fix.
    func installHelper() {
        guard let source = Self.bundledHelper else { problem = "The fan helper is missing from Island.app. Rebuild the app."; return }
        guard let bytes = try? Data(contentsOf: source) else { problem = "Island couldn't read its fan helper. Rebuild the app."; return }
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        helper = .installing
        problem = nil
        let uid = getuid()
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>Label</key><string>\(FanHelper.label)</string>
          <key>ProgramArguments</key><array><string>\(FanHelper.installedBinary)</string><string>\(uid)</string></array>
          <key>RunAtLoad</key><true/>
          <key>KeepAlive</key><true/>
          <key>StandardErrorPath</key><string>/var/log/\(FanHelper.label).log</string>
        </dict></plist>

        """
        let dir = (FanHelper.installedBinary as NSString).deletingLastPathComponent
        // Root stages the helper in a directory only root can write (mktemp -d makes it 0700), checks
        // the copy, and only then moves it into place. Any failed check exits before anything changes.
        let script = """
        set -e
        /bin/mkdir -p \(Self.q(dir))
        STAGE=$(/usr/bin/mktemp -d \(Self.q(dir + "/.island-fan-stage.XXXXXX")))
        trap '/bin/rm -rf "$STAGE"' EXIT
        /bin/cp \(Self.q(source.path)) "$STAGE/helper"
        SUM=$(/usr/bin/shasum -a 256 "$STAGE/helper" | /usr/bin/cut -d ' ' -f 1)
        if [ "$SUM" != \(Self.q(hash)) ]; then echo 'The fan helper changed after Island checked it. Nothing was installed.' >&2; exit 1; fi
        if ! /usr/bin/codesign --verify "$STAGE/helper"; then echo 'The fan helper failed its code signature check. Nothing was installed.' >&2; exit 1; fi
        /usr/sbin/chown root:wheel "$STAGE/helper"
        /bin/chmod 755 "$STAGE/helper"
        /usr/bin/printf '%s' \(Self.q(plist)) > "$STAGE/plist"
        /usr/sbin/chown root:wheel "$STAGE/plist"
        /bin/chmod 644 "$STAGE/plist"
        /bin/launchctl bootout system/\(FanHelper.label) 2>/dev/null || true
        /bin/mv -f "$STAGE/helper" \(Self.q(FanHelper.installedBinary))
        /bin/mv -f "$STAGE/plist" \(Self.q(FanHelper.plist))
        /bin/launchctl bootstrap system \(Self.q(FanHelper.plist))
        """
        runPrivileged(script) { [weak self] ok, message in
            guard let self else { return }
            self.helper = .notInstalled
            if !ok { self.problem = message; self.afterInstall = nil; return }
            // Give launchd a moment to start the helper and create its socket.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.refreshHelperState() }
        }
    }

    func uninstallHelper() {
        queue.async { [weak self] in self?.lidHeld = false; self?.disconnect() }
        mode = .auto
        let script = """
        /bin/launchctl bootout system/\(FanHelper.label) 2>/dev/null || true
        /bin/rm -f \(Self.q(FanHelper.plist)) \(Self.q(FanHelper.installedBinary)) \(Self.q(FanHelper.socket))
        """
        runPrivileged(script) { [weak self] ok, message in
            if !ok { self?.problem = message }
            self?.refreshHelperState()
        }
    }

    /// Runs `script` as root with /bin/sh. The script text is embedded in the AppleScript source
    /// itself (no temp file), so no same-user process can change what root runs. `env -i` drops the
    /// app's environment so variables such as PERL5OPT (shasum is Perl) can't inject code as root.
    private func runPrivileged(_ script: String, done: @escaping (Bool, String?) -> Void) {
        let shell = "/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c " + Self.q(script)
        let source = "do shell script \"" + Self.appleScriptEscaped(shell) + "\" with administrator privileges"
        DispatchQueue.global(qos: .userInitiated).async {
            var err: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&err)
            DispatchQueue.main.async {
                if let err {
                    let code = err[NSAppleScript.errorNumber] as? Int
                    // -128: the user pressed Cancel on the password prompt. Not an error worth shouting about.
                    done(false, code == -128 ? nil : "Install failed: \(err[NSAppleScript.errorMessage] as? String ?? "unknown error")")
                } else {
                    done(true, nil)
                }
            }
        }
    }

    /// Escapes text for an AppleScript string literal: backslash and double quote, and line breaks
    /// as `\n` / `\r` so the literal stays on one source line.
    private static func appleScriptEscaped(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }

    private static func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private static var bundledHelper: URL? {
        let fm = FileManager.default
        let candidates = [
            Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/island-fan-helper"),
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("island-fan-helper"),
        ].compactMap { $0 }
        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    // MARK: socket (runs on `queue`)

    private func connect() -> Bool {
        if fd >= 0 { return true }
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { return false }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            FanHelper.socket.utf8CString.withUnsafeBytes { buf.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0.prefix(buf.count - 1))) }
        }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0 else { close(s); return false }
        var tv = timeval(tv_sec: 12, tv_usec: 0) // Ftst unlock on M3/M4 can take up to 10 s
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        fd = s
        return true
    }

    private func disconnect() {
        if fd >= 0 { close(fd); fd = -1 }
    }

    /// Sends one command and returns the reply line, or nil if the helper can't be reached.
    private func send(_ command: String) -> String? {
        guard connect() else { return nil }
        let bytes = Array((command + "\n").utf8)
        guard bytes.withUnsafeBytes({ write(fd, $0.baseAddress, $0.count) }) == bytes.count else { disconnect(); return nil }
        var line = [UInt8]()
        var byte: UInt8 = 0
        while read(fd, &byte, 1) == 1 {
            if byte == 10 { return String(decoding: line, as: UTF8.self) }
            line.append(byte)
        }
        disconnect()
        return nil
    }
}
