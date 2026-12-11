// Root LaunchDaemon that changes fan speeds for Island. Writing SMC fan keys needs root; reading
// does not, so Island reads fans itself and only asks this helper to write.
//
// Safety: only the user given in argv[1] may connect (socket owner + peer check), RPMs are clamped
// to each fan's own range, and the fans go back to macOS whenever Island disconnects or the helper
// is stopped.
import Darwin
import Foundation
import IslandShared
import SMCKit

guard getuid() == 0, CommandLine.arguments.count >= 2, let allowedUID = uid_t(CommandLine.arguments[1]) else {
    fputs("usage: run as root by launchd: island-fan-helper <uid>\n", stderr)
    exit(64)
}

let smc = smc_open()
guard smc != 0 else { fputs("island-fan-helper: cannot open AppleSMC\n", stderr); exit(69) }

func smcRead(_ key: String) -> Double? {
    var v = 0.0
    return smc_read_number(smc, key, &v) ? v : nil
}

let fanCount = Int(smcRead("FNum") ?? 0)
/// M1–M4 spell the mode key F0Md; some newer firmware uses F0md.
func modeKey(_ i: Int) -> String { smcRead("F\(i)Md") != nil ? "F\(i)Md" : "F\(i)md" }

/// Requested RPM per pinned fan; empty means macOS is in charge.
var pinned: [Int: Double] = [:]
var usedFtst = false

func log(_ s: String) { fputs("island-fan-helper: \(s)\n", stderr) }

/// Puts one fan in manual mode. M1 accepts the mode write directly; on M3/M4 thermalmonitord holds
/// the fans until the diagnostic key Ftst is set, after which the mode drops to 0 and can be written.
func takeManual(_ i: Int) -> Bool {
    let mk = modeKey(i)
    if smcRead(mk) == 1 { return true }
    if smcWrite(mk, 1) { return true }
    guard smcRead("Ftst") != nil else { return false }
    if !usedFtst {
        guard smcWrite("Ftst", 1) else { return false }
        usedFtst = true
    }
    for _ in 0..<20 { // up to ~10 s for thermalmonitord to let go
        if smcRead(mk) != 3, smcWrite(mk, 1) { return true }
        usleep(100_000)
    }
    return false
}

/// Writes a key and waits for it to read back. The SMC applies writes asynchronously, so an
/// immediate read often still shows the old value, and the write call's own status isn't reliable.
func smcWrite(_ key: String, _ value: Double, tolerance: Double = 0.5) -> Bool {
    _ = smc_write_number(smc, key, value)
    for _ in 0..<15 { // up to 1.5 s
        if let v = smcRead(key), abs(v - value) <= tolerance { return true }
        usleep(100_000)
    }
    return false
}

func pin(_ i: Int, _ rpm: Double) -> String {
    guard i >= 0, i < fanCount else { return "err no such fan" }
    let lo = smcRead("F\(i)Mn") ?? 0, hi = smcRead("F\(i)Mx") ?? 0
    guard hi > 0 else { return "err fan has no range" }
    let target = min(max(rpm, lo), hi)
    guard takeManual(i) else { return "err macOS is not letting go of the fans on this Mac" }
    guard smcWrite("F\(i)Tg", target, tolerance: 1) else { return "err could not set the speed" }
    pinned[i] = target
    return "ok"
}

func releaseAll() {
    for i in 0..<fanCount { _ = smc_write_number(smc, modeKey(i), 0) }
    // Ftst is global: clear it only after every fan is back, or macOS reclaims the others early.
    if usedFtst { _ = smc_write_number(smc, "Ftst", 0); usedFtst = false }
    if !pinned.isEmpty { log("fans returned to automatic") }
    pinned = [:]
}

/// macOS sometimes takes a fan back (after sleep, or thermalmonitord on newer chips); put it back.
func reassert() {
    for (i, rpm) in pinned {
        if smcRead(modeKey(i)) != 1 || abs((smcRead("F\(i)Tg") ?? rpm) - rpm) > 1 { _ = pin(i, rpm) }
    }
}

// MARK: lid-closed keep awake

func pmsetDisableSleep(_ on: Bool) -> Bool {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
    p.arguments = ["-a", "disablesleep", on ? "1" : "0"]
    do { try p.run(); p.waitUntilExit() } catch { return false }
    return p.terminationStatus == 0
}

func setLid(_ on: Bool) -> String {
    // Island repeats `lid 1` to recover after a restart; when it's already on there's nothing to do.
    if on, FileManager.default.fileExists(atPath: FanHelper.lidMarker) { return "ok" }
    guard pmsetDisableSleep(on) else { return "err pmset failed" }
    if on {
        FileManager.default.createFile(atPath: FanHelper.lidMarker, contents: nil)
    } else {
        try? FileManager.default.removeItem(atPath: FanHelper.lidMarker)
    }
    log(on ? "lid-close sleep off" : "lid-close sleep restored")
    return "ok"
}

/// Only undoes what this helper did: a user's own `pmset disablesleep 1` is left alone.
func releaseLid() {
    if FileManager.default.fileExists(atPath: FanHelper.lidMarker) { _ = setLid(false) }
}

func handle(_ line: String) -> String {
    let parts = line.split(separator: " ").map(String.init)
    switch parts.first {
    case "hello": return "ok \(FanHelper.version)"
    case "auto": releaseAll(); return "ok"
    case "lid" where parts.count == 2:
        if parts[1] == "1" { return setLid(true) }
        releaseLid() // only undoes Island's own change, never the user's
        return "ok"
    case "set" where parts.count == 3:
        guard let i = Int(parts[1]), let rpm = Double(parts[2]), rpm.isFinite else { return "err bad numbers" }
        return pin(i, rpm)
    default: return "err unknown command"
    }
}

// MARK: signals: stopping the helper (uninstall, shutdown) gives the fans back.

var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT, SIGHUP] {
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    src.setEventHandler { releaseAll(); releaseLid(); exit(0) }
    src.resume()
    signalSources.append(src)
}

// A client that closes its end before a reply (Island's send times out after 12 s; taking manual
// control can take longer) must not kill the helper with SIGPIPE and leave the fans pinned.
signal(SIGPIPE, SIG_IGN)

// A previous run that died (crash, kill -9) may have left the fans in manual mode (with Ftst set on
// M3/M4) and lid-close sleep off. usedFtst is false after a restart, so clear everything outright.
for i in 0..<fanCount { _ = smc_write_number(smc, modeKey(i), 0) }
if smcRead("Ftst") != nil { _ = smc_write_number(smc, "Ftst", 0) }
releaseLid()

// MARK: socket

unlink(FanHelper.socket)
let listener = socket(AF_UNIX, SOCK_STREAM, 0)
var addr = sockaddr_un()
addr.sun_family = sa_family_t(AF_UNIX)
withUnsafeMutableBytes(of: &addr.sun_path) { buf in
    FanHelper.socket.utf8CString.withUnsafeBytes { buf.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0.prefix(buf.count - 1))) }
}
let bound = withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
}
guard listener >= 0, bound == 0, listen(listener, 4) == 0 else { log("cannot listen: \(String(cString: strerror(errno)))"); exit(71) }
// Only the owning user can open it.
chown(FanHelper.socket, allowedUID, 0)
chmod(FanHelper.socket, 0o600)

var client: Int32 = -1
var buffer = Data()

func dropClient() {
    if client >= 0 { close(client); client = -1 }
    buffer.removeAll()
    releaseAll()
    releaseLid()
}

func reply(_ s: String) {
    guard client >= 0 else { return }
    let out = Array((s + "\n").utf8)
    let n = out.withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
    // The client went away (or stopped reading): treat it as a disconnect and give the fans back.
    if n != out.count { dropClient() }
}

DispatchQueue.global().async {
    while true {
        var fds = [pollfd(fd: listener, events: Int16(POLLIN), revents: 0)]
        if client >= 0 { fds.append(pollfd(fd: client, events: Int16(POLLIN), revents: 0)) }
        let n = poll(&fds, nfds_t(fds.count), 2000)
        DispatchQueue.main.sync {
            if n == 0 { reassert(); return }
            if fds[0].revents & Int16(POLLIN) != 0 {
                let c = accept(listener, nil, nil)
                var uid: uid_t = 0, gid: gid_t = 0
                if c >= 0, getpeereid(c, &uid, &gid) == 0, uid == allowedUID || uid == 0 {
                    // One Island at a time; a new connection replaces the old one.
                    if client >= 0 { dropClient() }
                    var one: Int32 = 1
                    setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                    client = c
                } else if c >= 0 { close(c) }
            }
            if fds.count > 1, fds[1].revents != 0 {
                var chunk = [UInt8](repeating: 0, count: 512)
                let r = Darwin.read(client, &chunk, chunk.count)
                guard r > 0 else { dropClient(); return }
                buffer.append(contentsOf: chunk[0..<r])
                while let nl = buffer.firstIndex(of: 10) {
                    let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self).trimmingCharacters(in: .whitespaces)
                    buffer.removeSubrange(buffer.startIndex...nl)
                    reply(handle(line))
                }
                if buffer.count > 4096 { dropClient() }
            }
        }
    }
}

dispatchMain()
