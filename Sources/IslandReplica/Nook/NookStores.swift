import AppKit
import AudioToolbox
import Combine
import CoreAudio
import IOKit.ps
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Pomodoro

/// Focus / break timer (NotchNook's Pomodoro widget): pick minutes on a ruler, start, and the notch
/// shows the countdown while it runs.
final class Pomodoro: ObservableObject {
    static let shared = Pomodoro()

    enum Phase: String, CaseIterable {
        case focus, rest
        var title: String { self == .focus ? "Focus" : "Break" }
        /// Minutes the ruler allows.
        var range: ClosedRange<Int> { self == .focus ? 1...90 : 1...30 }
        var color: Color { self == .focus ? Theme.focusOrange : Theme.breakBlue }
    }

    @Published var phase: Phase = .focus
    @Published var minutes: [Phase: Int] {
        didSet {
            UserDefaults.standard.set(minutes[.focus], forKey: "pomodoroFocus")
            UserDefaults.standard.set(minutes[.rest], forKey: "pomodoroRest")
        }
    }
    @Published private(set) var endDate: Date?
    @Published private(set) var pausedRemaining: TimeInterval?
    /// Focus time already credited today (finished, paused or reset stretches), in seconds.
    @Published private(set) var focusedSeconds: TimeInterval = 0
    /// Day the tally belongs to; a new day starts from zero.
    private var focusDay: Date
    /// When the current running focus stretch began (not yet credited).
    private var segmentStart: Date?

    private var timer: Timer?

    private init() {
        let d = UserDefaults.standard
        minutes = [.focus: (d.object(forKey: "pomodoroFocus") as? Int) ?? 25,
                   .rest: (d.object(forKey: "pomodoroRest") as? Int) ?? 5]
        focusDay = (d.object(forKey: "focusDay") as? Date) ?? Calendar.current.startOfDay(for: Date())
        focusedSeconds = d.double(forKey: "focusSeconds")
        rollDayIfNeeded()
    }

    /// Hours focused today, including the stretch running right now.
    func focusedToday(at date: Date = Date()) -> TimeInterval {
        let today = Calendar.current.isDate(focusDay, inSameDayAs: date) ? focusedSeconds : 0
        return today + (segmentStart.map { max(0, date.timeIntervalSince($0)) } ?? 0)
    }

    private func rollDayIfNeeded() {
        let today = Calendar.current.startOfDay(for: Date())
        guard !Calendar.current.isDate(focusDay, inSameDayAs: today) else { return }
        focusDay = today
        focusedSeconds = 0
        UserDefaults.standard.set(today, forKey: "focusDay")
        UserDefaults.standard.set(0.0, forKey: "focusSeconds")
    }

    /// Adds the running focus stretch (if any) to today's tally.
    private func creditSegment() {
        guard let start = segmentStart else { return }
        segmentStart = nil
        rollDayIfNeeded()
        focusedSeconds += max(0, Date().timeIntervalSince(start))
        UserDefaults.standard.set(focusedSeconds, forKey: "focusSeconds")
    }

    var isRunning: Bool { endDate != nil }
    var isPaused: Bool { pausedRemaining != nil }
    var selectedMinutes: Int { minutes[phase] ?? 25 }

    func remaining(at date: Date = Date()) -> TimeInterval {
        if let end = endDate { return max(0, end.timeIntervalSince(date)) }
        if let p = pausedRemaining { return p }
        return TimeInterval(selectedMinutes * 60)
    }

    func setMinutes(_ m: Int) {
        guard !isRunning, !isPaused else { return }
        minutes[phase] = min(max(m, phase.range.lowerBound), phase.range.upperBound)
    }

    func select(_ p: Phase) {
        guard p != phase else { return }
        reset()
        phase = p
    }

    func toggle() { isRunning ? pause() : start() }

    func start() {
        let duration = pausedRemaining ?? TimeInterval(selectedMinutes * 60)
        pausedRemaining = nil
        endDate = Date().addingTimeInterval(duration)
        if phase == .focus { segmentStart = Date() }
        schedule()
    }

    func pause() {
        guard let end = endDate else { return }
        pausedRemaining = max(0, end.timeIntervalSinceNow)
        creditSegment()
        endDate = nil
        timer?.invalidate()
    }

    func reset() {
        creditSegment()
        timer?.invalidate()
        endDate = nil
        pausedRemaining = nil
    }

    private func schedule() {
        timer?.invalidate()
        guard let end = endDate else { return }
        timer = Timer.scheduledTimer(withTimeInterval: max(0.1, end.timeIntervalSinceNow), repeats: false) { [weak self] _ in
            self?.finish()
        }
    }

    /// Time's up: chime, then flip to the other phase ready to start.
    private func finish() {
        NSSound(named: "Glass")?.play()
        creditSegment()
        endDate = nil
        pausedRemaining = nil
        phase = phase == .focus ? .rest : .focus
    }
}

// MARK: - To-dos

struct TodoItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var done = false
}

final class TodoStore: ObservableObject {
    static let shared = TodoStore()
    private let key = "nookTodos"

    @Published private(set) var items: [TodoItem] = [] {
        didSet { if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: key) } }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: key), let saved = try? JSONDecoder().decode([TodoItem].self, from: data) {
            items = saved
        }
    }

    var openCount: Int { items.filter { !$0.done }.count }

    func add(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        items.append(TodoItem(text: t))
    }

    func toggle(_ item: TodoItem) {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[i].done.toggle()
    }

    func remove(_ item: TodoItem) { items.removeAll { $0.id == item.id } }
}

// MARK: - Tray

/// Files parked in the notch. Stores references to the originals (paths), like a shelf.
/// Things that arrive without an original file (screenshot thumbnails, copied or dragged images)
/// are saved under `ownedDir`, one folder per item, and deleted when they leave the Tray.
final class TrayStore: ObservableObject {
    static let shared = TrayStore()
    private let key = "trayFiles"

    static let ownedDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Island/Tray", isDirectory: true)

    @Published private(set) var files: [URL] = [] {
        didSet { UserDefaults.standard.set(files.map(\.path), forKey: key) }
    }

    private init() {
        let fm = FileManager.default
        files = (UserDefaults.standard.stringArray(forKey: key) ?? [])
            .filter { fm.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
        // Sweep saved copies the Tray no longer lists (e.g. left behind by a crash).
        let kept = Set(files.filter(Self.isOwned).map { $0.deletingLastPathComponent().standardizedFileURL })
        for dir in (try? fm.contentsOfDirectory(at: Self.ownedDir, includingPropertiesForKeys: nil)) ?? []
        where !kept.contains(dir.standardizedFileURL) {
            try? fm.removeItem(at: dir)
        }
    }

    func add(_ urls: [URL]) {
        let new = urls.filter { u in u.isFileURL && !files.contains(u) }
        guard !new.isEmpty else { return }
        files.append(contentsOf: new)
    }

    func remove(_ url: URL) { files.removeAll { $0 == url }; discard([url]) }
    func clear() { let old = files; files.removeAll(); discard(old) }

    private static func isOwned(_ url: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(ownedDir.standardizedFileURL.path + "/")
    }

    /// Delete the Tray's own copies (never the user's originals).
    private func discard(_ urls: [URL]) {
        for u in urls where Self.isOwned(u) { try? FileManager.default.removeItem(at: u.deletingLastPathComponent()) }
    }

    // MARK: Intake (drops and paste)

    /// Pasteboard types the Tray takes: file references, promised files, or image data.
    static let acceptedTypes: [UTType] = [.fileURL, .image]
        + NSFilePromiseReceiver.readableDraggedTypes.map { UTType(importedAs: $0) }

    static func canAccept(_ pb: NSPasteboard) -> Bool {
        pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            || pb.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil)
            || NSImage.canInit(with: pb)
    }

    /// Turns a pasteboard's contents into file URLs, calling `done` on the main queue. File references
    /// are passed through; promised files (the screenshot thumbnail, images dragged from browsers) and
    /// raw image data (a screenshot copied to the clipboard) are written into a new folder inside `dir`.
    static func receive(_ pb: NSPasteboard, into dir: URL, done: @escaping ([URL]) -> Void) {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            done(urls); return
        }
        let dest = dir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        if let promises = pb.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver], !promises.isEmpty {
            // The reader runs once per promised file; report when all have arrived.
            var remaining = promises.reduce(0) { $0 + max($1.fileTypes.count, 1) }
            var urls: [URL] = []
            for p in promises {
                p.receivePromisedFiles(atDestination: dest, options: [:], operationQueue: promiseQueue) { url, error in
                    DispatchQueue.main.async {
                        if error == nil { urls.append(url) }
                        remaining -= 1
                        if remaining == 0 { done(urls) }
                    }
                }
            }
            return
        }

        if let png = pngData(pb) {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            let url = dest.appendingPathComponent("Screenshot \(f.string(from: Date())).png")
            if (try? png.write(to: url)) != nil { done([url]); return }
        }
        try? FileManager.default.removeItem(at: dest)
        done([])
    }

    private static let promiseQueue: OperationQueue = {
        let q = OperationQueue()
        q.qualityOfService = .userInitiated
        return q
    }()

    private static func pngData(_ pb: NSPasteboard) -> Data? {
        if let png = pb.data(forType: .png) { return png }
        guard let image = NSImage(pasteboard: pb), let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    /// Add whatever is on the clipboard: a copied screenshot or image, or files copied in Finder.
    static func paste() {
        let pb = NSPasteboard.general
        guard canAccept(pb) else { NSSound.beep(); return }
        receive(pb, into: ownedDir) { urls in
            withAnimation(Theme.nookContent) { shared.add(urls) }
        }
    }

    /// Drop pruned files whose originals moved or were deleted.
    func prune() {
        let fm = FileManager.default
        let alive = files.filter { fm.fileExists(atPath: $0.path) }
        if alive.count != files.count { files = alive }
    }

    /// Pick files with an Open panel (adding without a drag).
    static func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.prompt = "Add to Tray"
        NSApp.activate()
        panel.begin { response in
            guard response == .OK else { return }
            withAnimation(Theme.nookContent) { shared.add(panel.urls) }
        }
    }

    static func airDrop(_ urls: [URL]) {
        NSSharingService(named: .sendViaAirDrop)?.perform(withItems: urls)
    }
}

// MARK: - System status (battery, output volume)

final class SystemStatus: ObservableObject {
    static let shared = SystemStatus()

    @Published private(set) var batteryPercent: Int?
    @Published private(set) var charging = false
    @Published private(set) var volume: Float = 0.5
    @Published private(set) var muted = false

    private var timer: Timer?
    private var users = 0

    /// Polls while a widget that shows status is on screen.
    func attach() {
        users += 1
        refresh()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func detach() {
        users = max(0, users - 1)
        if users == 0 { timer?.invalidate(); timer = nil }
    }

    func refresh() {
        readBattery()
        if let v = Self.readVolume(), abs(v - volume) > 0.001 { volume = v }
        let m = Self.readMute()
        if m != muted { muted = m }
    }

    private func readBattery() {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            let pct = Int((Double(cur) / Double(max) * 100).rounded())
            if batteryPercent != pct { batteryPercent = pct }
            let ch = (d[kIOPSIsChargingKey] as? Bool) ?? false || (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            if charging != ch { charging = ch }
            return
        }
    }

    func setVolume(_ v: Float) {
        let clamped = min(max(v, 0), 1)
        volume = clamped
        Self.write(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, Float32(clamped))
        if clamped > 0, muted { Self.writeMute(false); muted = false }
    }

    // MARK: CoreAudio

    private static func address(_ selector: AudioObjectPropertySelector, output: Bool = true) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector,
                                   mScope: output ? kAudioDevicePropertyScopeOutput : kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static var outputDevice: AudioDeviceID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice, output: false)
        let err = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return err == noErr && id != 0 ? id : nil
    }

    private static func readVolume() -> Float? {
        guard let dev = outputDevice else { return nil }
        var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        guard AudioObjectHasProperty(dev, &addr) else { return nil }
        var v = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &v) == noErr ? Float(v) : nil
    }

    private static func readMute() -> Bool {
        guard let dev = outputDevice else { return false }
        var addr = address(kAudioDevicePropertyMute)
        guard AudioObjectHasProperty(dev, &addr) else { return false }
        var m = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &m) == noErr && m != 0
    }

    private static func write(_ selector: AudioObjectPropertySelector, _ value: Float32) {
        guard let dev = outputDevice else { return }
        var addr = address(selector)
        var v = value
        AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
    }

    private static func writeMute(_ on: Bool) {
        guard let dev = outputDevice else { return }
        var addr = address(kAudioDevicePropertyMute)
        var m = UInt32(on ? 1 : 0)
        AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &m)
    }
}
