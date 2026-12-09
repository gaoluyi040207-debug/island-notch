import Foundation
import IslandShared

struct UsageWindow: Equatable {
    var label: String
    var usedPercent: Int
    var resetsIn: String?
}

struct UsageSnapshot: Equatable {
    var windows: [UsageWindow]
    var updatedAt: Date
}

/// Reads Claude Code rate limits cached by `island-bridge --statusline-cache`.
final class UsageReader: ObservableObject {
    static let shared = UsageReader()
    @Published private(set) var snapshot: UsageSnapshot?
    /// Whether Island's status line bridge is installed. Cached here (refreshed with the usage
    /// poll and after install/remove) so views don't read settings.json on every render.
    @Published private(set) var bridgeConnected = false

    func refreshBridgeState() {
        let v = HookInstaller.usageBridgeInstalled
        if v != bridgeConnected { bridgeConnected = v }
    }
    private var timer: Timer?
    private var lastRaw: JSONValue?

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        refreshBridgeState()
        if let data = try? Data(contentsOf: IslandPaths.usageCache),
           let json = try? JSONDecoder().decode(JSONValue.self, from: data) {
            lastRaw = json["rate_limits"] ?? json
        }
        guard let rl = lastRaw?.object else { return }
        var windows: [UsageWindow] = []
        let order: [(keys: [String], label: String)] = [
            (["five_hour", "5h", "session", "fiveHour"], "5h"),
            (["seven_day", "7d", "weekly", "sevenDay"], "7d"),
        ]
        for (keys, label) in order {
            guard let w = keys.compactMap({ rl[$0] }).first else { continue }
            let pctKeys = ["used_percentage", "utilization", "used_percent", "percent"]
            var pct: Double = pctKeys.lazy.compactMap { w[$0]?.double }.first ?? 0
            if pct <= 1, w["utilization"] != nil { pct *= 100 }
            windows.append(UsageWindow(label: label, usedPercent: Int(pct.rounded()), resetsIn: resetText(w["resets_at"] ?? w["reset_at"])))
        }
        let snap = UsageSnapshot(windows: windows, updatedAt: Date())
        if snap.windows != snapshot?.windows { snapshot = snap }
    }

    private func resetText(_ v: JSONValue?) -> String? {
        guard let v else { return nil }
        var date: Date?
        if let n = v.double { date = Date(timeIntervalSince1970: n > 1e12 ? n / 1000 : n) }
        else if let s = v.string {
            let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            date = f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
        }
        guard let d = date else { return nil }
        let secs = max(0, Int(d.timeIntervalSinceNow))
        let days = secs / 86400, hours = (secs % 86400) / 3600, mins = (secs % 3600) / 60
        if days > 0 { return "\(days)d\(hours)h" }
        if hours > 0 { return "\(hours)h\(mins)m" }
        return "\(mins)m"
    }
}
