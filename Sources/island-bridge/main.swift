import Darwin
import Foundation
import IslandShared

// island-bridge — invoked by agent hooks. Reads the hook payload from stdin, forwards it
// to the Island app over a Unix socket and, for blocking events (PermissionRequest),
// waits for the user's decision and prints it to stdout. Never fails the agent: always exit 0.

setvbuf(stdout, nil, _IONBF, 0)

var source = "claude"
var statuslineCache = false
var args = CommandLine.arguments.dropFirst().makeIterator()
while let a = args.next() {
    switch a {
    case "--source": source = args.next() ?? source
    case "--statusline-cache": statuslineCache = true
    default: break
    }
}

func log(_ msg: String) {
    let line = "{\"t\":\"\(ISO8601DateFormatter().string(from: Date()))\",\"s\":\"\(source)\",\"m\":\"\(msg.replacingOccurrences(of: "\"", with: "'"))\"}\n"
    if let h = try? FileHandle(forWritingTo: IslandPaths.bridgeLog) {
        h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
    } else {
        try? line.write(to: IslandPaths.bridgeLog, atomically: false, encoding: .utf8)
    }
}

let input = FileHandle.standardInput.readDataToEndOfFile()

// Status-line mode: cache Claude Code's status-line JSON (contains rate_limits) for the usage header.
if statuslineCache {
    try? FileManager.default.createDirectory(at: IslandPaths.cacheDir, withIntermediateDirectories: true)
    if let obj = try? JSONSerialization.jsonObject(with: input) as? [String: Any], obj["rate_limits"] != nil {
        try? input.write(to: IslandPaths.usageCache, options: .atomic)
    }
    exit(0)
}

guard let payload = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
      let event = payload["hook_event_name"] as? String else {
    print("{}")
    exit(0)
}
let expectsResponse = event == "PermissionRequest"

// MARK: process ancestry (agent pid + controlling tty)

func procInfo(_ pid: pid_t) -> (ppid: pid_t, tty: String?, comm: String)? {
    var kp = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0, size > 0 else { return nil }
    let dev = kp.kp_eproc.e_tdev
    var tty: String?
    if dev != -1, let name = devname(dev, S_IFCHR) { tty = "/dev/" + String(cString: name) }
    let comm = withUnsafePointer(to: kp.kp_proc.p_comm) {
        $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) + 1) { String(cString: $0) }
    }
    return (kp.kp_eproc.e_ppid, tty, comm)
}

let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish", "env"]
// Walk up past shell wrappers (ours, and any the agent adds, e.g. Codex's `sh -c`) to the agent.
var agentPid = getppid()
var tty: String?
for _ in 0..<4 {
    guard let p = procInfo(agentPid) else { break }
    tty = p.tty ?? tty
    guard shells.contains(p.comm), p.ppid > 1 else { break }
    agentPid = p.ppid
}
if let p = procInfo(agentPid), let t = p.tty { tty = t }

var env: [String: String] = [:]
for key in terminalEnvironmentKeys { if let v = ProcessInfo.processInfo.environment[key] { env[key] = v } }

let envelope = WireEnvelope(
    source: source, payloadJSON: String(decoding: input, as: UTF8.self), env: env,
    bridgePid: getpid(), agentPid: agentPid, tty: tty,
    expectsResponse: expectsResponse, sentAt: Date().timeIntervalSince1970)

// MARK: socket

func connectSocket() -> Int32? {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let path = IslandPaths.socket.path
    guard path.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else { close(fd); return nil }
    withUnsafeMutableBytes(of: &addr.sun_path) { buf in
        _ = path.withCString { strncpy(buf.baseAddress!.assumingMemoryBound(to: CChar.self), $0, buf.count - 1) }
    }
    var nosig: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
    let ok = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    if ok != 0 { close(fd); return nil }
    return fd
}

func writeAll(_ fd: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { raw -> Bool in
        var off = 0
        while off < raw.count {
            let n = write(fd, raw.baseAddress! + off, raw.count - off)
            if n <= 0 { return false }
            off += n
        }
        return true
    }
}

guard let fd = connectSocket() else {
    log("socket connect failed event=\(event)")
    print("{}")
    exit(0)
}
var line = (try? JSONEncoder().encode(envelope)) ?? Data()
line.append(0x0A)
guard writeAll(fd, line) else { log("socket send failed event=\(event)"); print("{}"); exit(0) }
log("event=\(event)")

if !expectsResponse {
    close(fd)
    print("{}")
    exit(0)
}

// Blocking: wait for the decision line. If the app goes away, print nothing so the agent
// falls back to its own terminal prompt.
//
// If the user answers in the terminal instead, Claude Code kills the hook. With older installs
// that kill hits the `/bin/sh -c` wrapper, not us, so we'd stay blocked forever and the island
// would keep showing an already-answered card. Watch our parent and the agent: when either is
// gone, exit, which closes the socket and clears the card.
let originalParent = getppid()
var buffer = Data()
var chunk = [UInt8](repeating: 0, count: 4096)
var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
while true {
    let r = poll(&pfd, 1, 500)
    if r == 0 {
        let parentGone = getppid() != originalParent
        let agentGone = agentPid > 1 && kill(agentPid, 0) != 0 && errno == ESRCH
        if parentGone || agentGone { log("PermissionRequest abandoned by agent"); close(fd); exit(0) }
        continue
    }
    if r < 0 { if errno == EINTR { continue }; break }
    let n = read(fd, &chunk, chunk.count)
    if n <= 0 { break }
    buffer.append(contentsOf: chunk[0..<n])
    if buffer.contains(0x0A) { break }
}
close(fd)
if let nl = buffer.firstIndex(of: 0x0A),
   let resp = try? JSONDecoder().decode(WireResponse.self, from: buffer[..<nl]) {
    log("PermissionRequest response bytes=\(resp.stdout.utf8.count)")
    print(resp.stdout)
} else {
    log("PermissionRequest no response")
}
exit(0)
