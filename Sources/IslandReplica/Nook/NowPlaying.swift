import AppKit
import Combine

/// What Spotify or Apple Music is playing, read through AppleScript (needs the Automation permission
/// for each player). NotchNook uses a MediaRemote adapter for any player; this covers the two big ones.
final class NowPlaying: ObservableObject {
    static let shared = NowPlaying()

    enum Source: String {
        case spotify = "com.spotify.client"
        case music = "com.apple.Music"

        var name: String { self == .spotify ? "Spotify" : "Music" }
        var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: rawValue).isEmpty }
        var appIcon: NSImage? {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: rawValue).map { NSWorkspace.shared.icon(forFile: $0.path) }
        }
    }

    struct Track: Equatable {
        var source: Source
        var title: String
        var artist: String
        var album: String
        var playing: Bool
        var duration: Double
        var position: Double
        var sampledAt: Date
        var artworkKey: String
        var artworkURL: String

        /// Playback position now, extrapolated from the last sample.
        func elapsed(at date: Date = Date()) -> Double {
            let p = position + (playing ? date.timeIntervalSince(sampledAt) : 0)
            return duration > 0 ? min(max(p, 0), duration) : max(p, 0)
        }
    }

    @Published private(set) var track: Track?
    @Published private(set) var artwork: NSImage?
    /// The user declined Automation access for a player.
    @Published private(set) var permissionDenied = false

    private let queue = DispatchQueue(label: "island.nowplaying")
    private var scripts: [String: NSAppleScript] = [:]
    private var timer: Timer?
    private var bag = Set<AnyCancellable>()
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        let dnc = DistributedNotificationCenter.default()
        for name in ["com.spotify.client.PlaybackStateChanged", "com.apple.Music.playerInfo"] {
            dnc.publisher(for: Notification.Name(name))
                .sink { [weak self] _ in self?.refresh() }.store(in: &bag)
        }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            ws.publisher(for: name)
                .sink { [weak self] _ in DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.refresh() } }
                .store(in: &bag)
        }
        // Players announce changes, but positions drift and some events are missed: resync slowly.
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }

    func refresh() {
        queue.async { [weak self] in
            guard let self else { return }
            let candidates = [Source.spotify, .music].filter(\.isRunning).compactMap { self.query($0) }
            // Follow the player that is playing; otherwise the one paused on a track.
            let best = candidates.first(where: \.playing) ?? candidates.first
            DispatchQueue.main.async { self.publish(best) }
        }
    }

    private func publish(_ t: Track?) {
        let artChanged = t?.artworkKey != track?.artworkKey || t?.source != track?.source
        if track != t { track = t }
        guard artChanged else { return }
        artwork = nil
        guard let t else { return }
        loadArtwork(for: t)
    }

    // MARK: commands

    func playPause() { command("playpause", optimistic: true) }
    func next() { command("next track") }
    func previous() { command("previous track") }

    func openPlayer() {
        guard let s = track?.source, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: s.rawValue) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    private func command(_ verb: String, optimistic: Bool = false) {
        guard let s = track?.source else { return }
        if optimistic, var t = track {
            t.position = t.elapsed()
            t.sampledAt = Date()
            t.playing.toggle()
            track = t
        }
        queue.async { [weak self] in
            _ = self?.run("tell application id \"\(s.rawValue)\" to \(verb)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { self?.refresh() }
        }
    }

    // MARK: AppleScript (serial queue only)

    private func run(_ source: String) -> NSAppleEventDescriptor? {
        let script = scripts[source] ?? NSAppleScript(source: source)
        scripts[source] = script
        var err: NSDictionary?
        let result = script?.executeAndReturnError(&err)
        if let code = err?[NSAppleScript.errorNumber] as? Int, code == -1743 {
            DispatchQueue.main.async { self.permissionDenied = true }
        }
        return err == nil ? result : nil
    }

    private func query(_ s: Source) -> Track? {
        let body: String
        switch s {
        case .spotify:
            body = """
            set t to current track
            return {player state as text, name of t, artist of t, album of t, (duration of t) / 1000, player position, artwork url of t, id of t}
            """
        case .music:
            body = """
            set t to current track
            return {player state as text, name of t, artist of t, album of t, duration of t, player position, "", (persistent ID of t) as text}
            """
        }
        let source = "tell application id \"\(s.rawValue)\"\ntry\n\(body)\non error\nreturn {\"stopped\"}\nend try\nend tell"
        guard let d = run(source), d.numberOfItems >= 8 else { return nil }
        func str(_ i: Int) -> String { d.atIndex(i)?.stringValue ?? "" }
        func num(_ i: Int) -> Double { d.atIndex(i).map { $0.doubleValue } ?? 0 }
        let state = str(1)
        guard state != "stopped", !str(2).isEmpty else { return nil }
        DispatchQueue.main.async { if self.permissionDenied { self.permissionDenied = false } }
        return Track(source: s, title: str(2), artist: str(3), album: str(4), playing: state == "playing",
                     duration: num(5), position: num(6), sampledAt: Date(), artworkKey: str(8), artworkURL: str(7))
    }

    private func loadArtwork(for t: Track) {
        let key = t.artworkKey
        let apply: (NSImage?) -> Void = { [weak self] img in
            DispatchQueue.main.async {
                guard let self, self.track?.artworkKey == key else { return }
                self.artwork = img
            }
        }
        switch t.source {
        case .spotify:
            guard let url = URL(string: t.artworkURL), url.scheme == "https" else { return }
            URLSession.shared.dataTask(with: url) { data, _, _ in apply(data.flatMap(NSImage.init(data:))) }.resume()
        case .music:
            queue.async { [weak self] in
                let d = self?.run("tell application id \"com.apple.Music\" to get raw data of artwork 1 of current track")
                apply(d.flatMap { NSImage(data: $0.data) })
            }
        }
    }
}
