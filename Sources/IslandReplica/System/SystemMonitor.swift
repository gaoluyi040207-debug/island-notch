import AppKit
import Darwin
import Foundation
import IOKit
import SMCKit

/// Live system readings for the System section. Samples every 2 s, only while a view that
/// shows them is on screen (attach/detach, like `SystemStatus`). Nothing here needs root.
final class SystemMonitor: ObservableObject {
    static let shared = SystemMonitor()

    struct Fan: Identifiable, Equatable {
        let id: Int
        var rpm: Double
        var min: Double
        var max: Double
        /// 0…1 of the fan's own min–max range.
        var level: Double { max > min ? Swift.min(Swift.max((rpm - min) / (max - min), 0), 1) : 0 }
    }

    struct AppUsage: Identifiable, Equatable {
        let id: pid_t
        var name: String
        /// Percent of one core (Activity Monitor's "% CPU"); can exceed 100.
        var cpu: Double
    }

    enum Pressure: Int { case normal = 1, warning = 2, critical = 4 }

    @Published private(set) var cpu: Double = 0            // 0…1, all cores
    @Published private(set) var gpu: Double?               // 0…1
    @Published private(set) var cpuTemp: Double?           // °C
    @Published private(set) var gpuTemp: Double?
    @Published private(set) var memUsed: Double = 0        // bytes in use (app + wired + compressed)
    @Published private(set) var memTotal: Double = Double(ProcessInfo.processInfo.physicalMemory)
    @Published private(set) var swapUsed: Double = 0
    @Published private(set) var pressure: Pressure = .normal
    @Published private(set) var thermal: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    @Published private(set) var fans: [Fan] = []
    @Published private(set) var power: Double?             // watts, whole system
    @Published private(set) var netDown: Double = 0        // bytes/s
    @Published private(set) var netUp: Double = 0
    @Published private(set) var diskFree: Double?          // bytes
    @Published private(set) var diskTotal: Double?
    @Published private(set) var topApps: [AppUsage] = []
    /// Last 2 minutes (60 samples), 0…1.
    @Published private(set) var cpuHistory: [Double] = []
    @Published private(set) var gpuHistory: [Double] = []

    private var timer: Timer?
    private var users = 0
    private let queue = DispatchQueue(label: "island.system-monitor", qos: .utility)
    private let smc = SMCReader()
    private var prevTicks: [UInt32]?
    private var prevNet: (down: UInt64, up: UInt64, at: TimeInterval)?
    private var prevProc: [pid_t: (time: UInt64, at: TimeInterval)] = [:]
    private var lastDiskRead: TimeInterval = 0
    private static let historyLength = 60

    func attach() {
        users += 1
        guard timer == nil else { return }
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.sample() }
    }

    func detach() {
        users = max(0, users - 1)
        if users == 0 { timer?.invalidate(); timer = nil }
    }

    private func sample() {
        queue.async { [weak self] in
            guard let self else { return }
            let r = self.read()
            DispatchQueue.main.async { self.publish(r) }
        }
    }

    // MARK: reading (background queue)

    private struct Reading {
        var pressure: Pressure
        var fans: [Fan]
        var cpu: Double? = nil, gpu: Double? = nil, cpuTemp: Double? = nil, gpuTemp: Double? = nil
        var memUsed: Double? = nil, swap: Double? = nil, power: Double? = nil
        var net: (Double, Double)? = nil, disk: (Double, Double)? = nil, apps: [AppUsage]? = nil
    }

    private func read() -> Reading {
        let now = ProcessInfo.processInfo.systemUptime
        var r = Reading(pressure: Self.readPressure(), fans: smc.fans())
        r.cpu = readCPU()
        r.gpu = Self.readGPU()
        (r.cpuTemp, r.gpuTemp) = smc.temperatures()
        r.power = smc.power()
        r.memUsed = Self.readMemoryUsed()
        r.swap = Self.readSwap()
        r.net = readNetwork(now)
        if now - lastDiskRead > 30 { lastDiskRead = now; r.disk = Self.readDisk() }
        r.apps = readTopApps(now)
        return r
    }

    private func publish(_ r: Reading) {
        if let c = r.cpu { cpu = c; cpuHistory = Self.push(cpuHistory, c) }
        if let g = r.gpu { gpu = g; gpuHistory = Self.push(gpuHistory, g) }
        cpuTemp = r.cpuTemp ?? cpuTemp
        gpuTemp = r.gpuTemp ?? gpuTemp
        if let m = r.memUsed { memUsed = m }
        if let s = r.swap { swapUsed = s }
        if pressure != r.pressure { pressure = r.pressure }
        thermal = ProcessInfo.processInfo.thermalState
        if fans != r.fans { fans = r.fans }
        power = r.power
        if let n = r.net { (netDown, netUp) = n }
        if let d = r.disk { (diskFree, diskTotal) = (d.0, d.1) }
        if let a = r.apps, a != topApps { topApps = a }
    }

    private static func push(_ h: [Double], _ v: Double) -> [Double] {
        var h = h
        h.append(v)
        if h.count > historyLength { h.removeFirst(h.count - historyLength) }
        return h
    }

    // MARK: CPU

    private func readCPU() -> Double? {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)) }
        let ticks = (0..<Int(infoCount)).map { UInt32(bitPattern: info[$0]) }
        defer { prevTicks = ticks }
        guard let prev = prevTicks, prev.count == ticks.count else { return nil }
        var busy: UInt64 = 0, total: UInt64 = 0
        let n = Int(CPU_STATE_MAX)
        for core in 0..<Int(count) {
            for s in 0..<n {
                let d = UInt64(ticks[core * n + s] &- prev[core * n + s])
                total += d
                if s != Int(CPU_STATE_IDLE) { busy += d }
            }
        }
        return total > 0 ? Double(busy) / Double(total) : nil
    }

    // MARK: GPU

    /// "Device Utilization %" from the graphics driver's statistics (Apple Silicon and Intel/AMD).
    private static func readGPU() -> Double? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var best: Double?
        while case let svc = IOIteratorNext(it), svc != 0 {
            defer { IOObjectRelease(svc) }
            guard let stats = IORegistryEntryCreateCFProperty(svc, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else { continue }
            if let u = (stats["Device Utilization %"] ?? stats["GPU Activity(%)"]) as? Int {
                best = max(best ?? 0, Double(min(u, 100)) / 100)
            }
        }
        return best
    }

    // MARK: memory

    /// Matches Activity Monitor's "Memory Used": app memory + wired + compressed.
    private static func readMemoryUsed() -> Double? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let page = Double(vm_kernel_page_size)
        let app = Double(stats.internal_page_count) - Double(stats.purgeable_count)
        return (app + Double(stats.wire_count) + Double(stats.compressor_page_count)) * page
    }

    private static func readSwap() -> Double? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        return sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 ? Double(usage.xsu_used) : nil
    }

    private static func readPressure() -> Pressure {
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        return Pressure(rawValue: Int(level)) ?? .normal
    }

    // MARK: network & disk

    private func readNetwork(_ now: TimeInterval) -> (Double, Double)? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        var down: UInt64 = 0, up: UInt64 = 0
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let a = p.pointee
            guard let addr = a.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK), let data = a.ifa_data,
                  (a.ifa_flags & UInt32(IFF_LOOPBACK)) == 0, (a.ifa_flags & UInt32(IFF_UP)) != 0 else { continue }
            let name = String(cString: a.ifa_name)
            // Physical interfaces only; tunnels (utun, VPN) would count the same bytes twice.
            guard name.hasPrefix("en") else { continue }
            let d = data.assumingMemoryBound(to: if_data.self).pointee
            down += UInt64(d.ifi_ibytes); up += UInt64(d.ifi_obytes)
        }
        defer { prevNet = (down, up, now) }
        guard let p = prevNet, now > p.at, down >= p.down, up >= p.up else { return nil }
        let dt = now - p.at
        return (Double(down - p.down) / dt, Double(up - p.up) / dt)
    }

    private static func readDisk() -> (Double, Double)? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
        guard let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let free = v.volumeAvailableCapacityForImportantUsage, let total = v.volumeTotalCapacity else { return nil }
        return (Double(free), Double(total))
    }

    // MARK: processes

    private static let timebase: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return Double(tb.numer) / Double(tb.denom)
    }()

    /// The three processes using the most CPU since the last scan (yours; other users' are hidden from us).
    private func readTopApps(_ now: TimeInterval) -> [AppUsage] {
        let cap = proc_listallpids(nil, 0)
        guard cap > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(cap) + 32)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        var next: [pid_t: (time: UInt64, at: TimeInterval)] = [:]
        var usage: [(pid_t, Double)] = []
        for pid in pids.prefix(max(0, n)) where pid > 0 {
            var ri = rusage_info_v2()
            let ok = withUnsafeMutablePointer(to: &ri) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            }
            guard ok == 0 else { continue }
            let t = ri.ri_user_time + ri.ri_system_time
            next[pid] = (t, now)
            if let p = prevProc[pid], t >= p.time, now > p.at {
                let pct = Double(t - p.time) * Self.timebase / 1e9 / (now - p.at) * 100
                if pct >= 1 { usage.append((pid, pct)) }
            }
        }
        prevProc = next
        return usage.sorted { $0.1 > $1.1 }.prefix(3).map { AppUsage(id: $0.0, name: Self.processName($0.0), cpu: $0.1) }
    }

    /// The app's icon, also for helper processes inside an app bundle ("Google Chrome Helper" → Chrome's icon).
    static func appIcon(_ pid: pid_t) -> NSImage? {
        if let icon = NSRunningApplication(processIdentifier: pid)?.icon { return icon }
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        let path = String(cString: buf)
        guard let r = path.range(of: ".app/") else { return nil }
        return NSWorkspace.shared.icon(forFile: String(path[..<r.lowerBound]) + ".app")
    }

    private static func processName(_ pid: pid_t) -> String {
        if let app = NSRunningApplication(processIdentifier: pid), let n = app.localizedName { return n }
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        if proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 {
            let path = String(cString: buf)
            // Helpers inside an app bundle read better as the app ("Google Chrome Helper" → "Google Chrome").
            if let r = path.range(of: ".app/") {
                return URL(fileURLWithPath: String(path[..<r.lowerBound])).lastPathComponent
            }
            return URL(fileURLWithPath: path).lastPathComponent
        }
        return "Process \(pid)"
    }
}

/// Reads fans, temperatures and power from the SMC. Sensor keys differ per chip, so the
/// temperature keys are found once by scanning every key instead of hard-coding a model list.
final class SMCReader {
    private let conn: io_connect_t = smc_open()
    /// Apple Silicon: Tp/Te = CPU clusters, Tg = GPU. Intel: TC0P/TC0D and TG0P/TG0D.
    private lazy var sensorKeys: (cpu: [String], gpu: [String]) = {
        let all = discover { $0.hasPrefix("Tp") || $0.hasPrefix("Te") || $0.hasPrefix("Tg") || ["TC0P", "TC0D", "TG0P", "TG0D"].contains($0) }
        return (all.filter { $0.hasPrefix("Tp") || $0.hasPrefix("Te") || $0.hasPrefix("TC") },
                all.filter { $0.hasPrefix("Tg") || $0.hasPrefix("TG") })
    }()
    private lazy var fanCount: Int = Int(number("FNum") ?? 0)

    var available: Bool { conn != 0 }

    deinit { smc_close(conn) }

    func number(_ key: String) -> Double? {
        var v = 0.0
        return smc_read_number(conn, key, &v) ? v : nil
    }

    func fans() -> [SystemMonitor.Fan] {
        (0..<fanCount).compactMap { i in
            guard let rpm = number("F\(i)Ac") else { return nil }
            return .init(id: i, rpm: max(rpm, 0), min: number("F\(i)Mn") ?? 0, max: number("F\(i)Mx") ?? 0)
        }
    }

    /// Average of the CPU and GPU sensors. Sensors on a powered-down block (the GPU when idle) read
    /// 0–10 °C; anything below room temperature is a dropout, not a reading.
    func temperatures() -> (Double?, Double?) {
        func avg(_ keys: [String]) -> Double? {
            let v = keys.compactMap(number).filter { $0 > 20 && $0 < 130 }
            return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
        }
        return (avg(sensorKeys.cpu), avg(sensorKeys.gpu))
    }

    /// Whole-system power in watts (Apple Silicon "PSTR").
    func power() -> Double? {
        guard let w = number("PSTR"), w > 0, w < 1000 else { return nil }
        return w
    }

    private func discover(_ match: (String) -> Bool) -> [String] {
        guard conn != 0 else { return [] }
        var out: [String] = []
        var key = [CChar](repeating: 0, count: 5)
        for i in 0..<smc_key_count(conn) where smc_key_at(conn, i, &key) {
            let k = String(cString: key)
            // Keep any readable sensor; one that is asleep right now still matters later.
            if match(k), number(k) != nil { out.append(k) }
        }
        return out
    }
}
