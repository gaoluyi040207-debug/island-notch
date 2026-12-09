import Foundation
import IslandShared

/// Installs / removes Island's hooks in ~/.claude/settings.json.
/// Edits are surgical: key order, number spelling and every entry we don't own are kept as they
/// were, the file is only written when something actually changed, and a timestamped backup is
/// taken first (only the newest few are kept).
enum HookInstaller {
    static let marker = ".island-replica/bin/island-bridge"
    static let events: [(name: String, matcher: String?, timeout: Int?)] = [
        ("SessionStart", "startup|resume|clear", nil), ("SessionEnd", nil, nil),
        ("UserPromptSubmit", nil, nil), ("PreToolUse", "*", nil), ("PostToolUse", "*", nil),
        ("PermissionRequest", "*", 86400), ("Notification", "*", nil), ("Stop", nil, nil),
        ("SubagentStart", nil, nil), ("SubagentStop", nil, nil), ("PreCompact", "manual|auto", nil),
        ("PostToolUseFailure", "*", nil), ("StopFailure", nil, nil),
    ]

    static var defaultConfigDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
    }
    static func settingsURL(_ dir: URL = defaultConfigDir) -> URL { dir.appendingPathComponent("settings.json") }

    /// Claude Code config directories Island knows about: ~/.claude, $CLAUDE_CONFIG_DIR when the
    /// app was launched with it, other ~/.claude-* folders that look like Claude configs (people
    /// run one per account), and folders the user added in Settings. Deduplicated after symlinks.
    static func knownConfigDirs() -> [URL] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var dirs = [defaultConfigDir]
        if let env = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !env.isEmpty {
            dirs.append(URL(fileURLWithPath: (env as NSString).expandingTildeInPath, isDirectory: true))
        }
        for name in (try? fm.contentsOfDirectory(atPath: home.path)) ?? [] where name.hasPrefix(".claude") && name != ".claude" {
            let d = home.appendingPathComponent(name, isDirectory: true)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: d.path, isDirectory: &isDir), isDir.boolValue else { continue }
            if fm.fileExists(atPath: d.appendingPathComponent("settings.json").path)
                || fm.fileExists(atPath: d.appendingPathComponent("projects").path) { dirs.append(d) }
        }
        dirs += AppSettings.shared.extraConfigDirs.map { URL(fileURLWithPath: $0, isDirectory: true) }
        var seen = Set<String>()
        return dirs.filter { seen.insert($0.resolvingSymlinksInPath().standardizedFileURL.path).inserted }
    }

    static var command: String {
        // `exec` so that when Claude Code kills a hook (e.g. the user answered in the terminal) the
        // signal reaches the bridge itself, not just the shell wrapper.
        "/bin/sh -c '[ -x \"$HOME/\(marker)\" ] && exec \"$HOME/\(marker)\" --source claude; exit 0'"
    }

    /// Copies the bundled bridge to ~/.island-replica/bin so hook commands survive app moves.
    static func installBridgeBinary() {
        let fm = FileManager.default
        let candidates = [
            Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/island-bridge"),
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("island-bridge"),
        ].compactMap { $0 }
        guard let src = candidates.first(where: { fm.fileExists(atPath: $0.path) }) else { return }
        try? fm.createDirectory(at: IslandPaths.binDir, withIntermediateDirectories: true)
        let dst = IslandPaths.installedBridge
        if fm.contentsEqual(atPath: src.path, andPath: dst.path) { return }
        try? fm.removeItem(at: dst)
        try? fm.copyItem(at: src, to: dst)
        chmod(dst.path, 0o755)
    }

    struct UnreadableSettings: LocalizedError {
        var path = "~/.claude/settings.json"
        var errorDescription: String? {
            "\(path) could not be parsed as a JSON object. Fix it by hand; Island will not overwrite it."
        }
    }

    private static func loadForWrite(_ dir: URL = defaultConfigDir) throws -> OrderedJSON {
        try JSONConfigFile.loadForWrite(settingsURL(dir))
    }

    private static func load(_ dir: URL = defaultConfigDir) -> OrderedJSON { (try? loadForWrite(dir)) ?? .object([]) }

    private static func save(_ new: OrderedJSON, original: OrderedJSON, in configDir: URL = defaultConfigDir) throws {
        try JSONConfigFile.save(new, original: original, to: settingsURL(configDir))
    }

    // MARK: hooks

    private static func commands(in entry: OrderedJSON) -> [String] {
        (entry["hooks"]?.array ?? []).compactMap { $0["command"]?.string }
    }

    private static func containsMarker(_ v: OrderedJSON?) -> Bool {
        (v?.array ?? []).contains { commands(in: $0).contains { $0.contains(marker) } }
    }

    static var isInstalled: Bool { isInstalled(in: defaultConfigDir) }

    static func isInstalled(in dir: URL) -> Bool {
        guard let hooks = load(dir)["hooks"] else { return false }
        return events.allSatisfy { containsMarker(hooks[$0.name]) }
    }

    /// Number of Island hook events registered in `dir` (for diagnostics: partial installs).
    static func installedEventCount(in dir: URL) -> Int {
        guard let hooks = load(dir)["hooks"] else { return 0 }
        return events.filter { containsMarker(hooks[$0.name]) }.count
    }

    /// Our entries exist but were written by an older version (different command text).
    static func isOutdated(in dir: URL) -> Bool {
        guard case .object(let entries)? = load(dir)["hooks"] else { return false }
        return entries.contains { e in
            (e.value.array ?? []).contains { commands(in: $0).contains { $0.contains(marker) && $0 != command } }
        }
    }

    static var conflictingPermissionHook: String? { conflictingPermissionHook(in: defaultConfigDir) }

    /// Other tools with a PermissionRequest hook would race with ours.
    static func conflictingPermissionHook(in dir: URL) -> String? {
        for entry in load(dir)["hooks"]?["PermissionRequest"]?.array ?? [] {
            if let c = commands(in: entry).first(where: { !$0.contains(marker) }) { return c }
        }
        return nil
    }

    static func install(in dir: URL = defaultConfigDir) throws {
        installBridgeBinary()
        let original = try loadForWrite(dir)
        var root = original
        var hooks = root["hooks"].flatMap { $0.isObject ? $0 : nil } ?? .object([])
        // Upgrade our own entries written by older versions (command text changed), in place.
        if case .object(let entries) = hooks {
            for (name, value) in entries {
                guard let arr = value.array else { continue }
                hooks[name] = .array(arr.map { entry in
                    guard let hs = entry["hooks"]?.array else { return entry }
                    var e = entry
                    e["hooks"] = .array(hs.map { h in
                        guard let c = h["command"]?.string, c.contains(marker), c != command else { return h }
                        var h = h; h["command"] = .string(command); return h
                    })
                    return e
                })
            }
        }
        for e in events where !containsMarker(hooks[e.name]) {
            var hook: OrderedJSON = .object([("type", .string("command")), ("command", .string(command))])
            if let t = e.timeout { hook["timeout"] = .number(String(t)) }
            var entry: OrderedJSON = .object([])
            if let m = e.matcher { entry["matcher"] = .string(m) }
            entry["hooks"] = .array([hook])
            hooks[e.name] = .array((hooks[e.name]?.array ?? []) + [entry])
        }
        root["hooks"] = hooks
        try save(root, original: original, in: dir)
    }

    static func uninstall(in dir: URL = defaultConfigDir) throws {
        let original = try loadForWrite(dir)
        var root = original
        guard case .object(let entries)? = root["hooks"] else { return }
        var kept: [(key: String, value: OrderedJSON)] = []
        for (name, value) in entries {
            guard let arr = value.array else { kept.append((name, value)); continue }
            let filtered: [OrderedJSON] = arr.compactMap { entry in
                guard let hs = entry["hooks"]?.array else { return entry }
                let rest = hs.filter { $0["command"]?.string?.contains(marker) != true }
                if rest.isEmpty { return nil }
                var e = entry
                e["hooks"] = .array(rest)
                return e
            }
            if !filtered.isEmpty { kept.append((name, .array(filtered))) }
        }
        root["hooks"] = .object(kept)
        try save(root, original: original, in: dir)
    }

    // MARK: status line usage bridge

    static let statuslineWrapper = IslandPaths.binDir.appendingPathComponent("island-statusline")

    /// Matches only our own wrapper. A bare "island-statusline" substring would also match other
    /// tools' wrappers (e.g. ~/.vibe-island/bin/vibe-island-statusline) and drop the user's status line.
    static func isOurWrapper(_ command: String?) -> Bool {
        command?.contains(".island-replica/bin/island-statusline") == true || command == statuslineWrapper.path
    }

    static var usageBridgeInstalled: Bool { isOurWrapper(load()["statusLine"]?["command"]?.string) }

    /// The wrapped status line command lives in Island's own folder, not in settings.json, so
    /// Claude Code never sees a key outside its settings schema. (Older versions stored it in
    /// `statusLine.islandOriginal`; that key is read once and removed.)
    static var originalStatusLineFile: URL { IslandPaths.home.appendingPathComponent("statusline-original") }

    private static func storedOriginal(_ sl: OrderedJSON?) -> String? {
        if let s = try? String(contentsOf: originalStatusLineFile, encoding: .utf8) { return s }
        return sl?["islandOriginal"]?.string
    }

    /// Wraps the existing status line command: tees stdin into the usage cache, then runs the original.
    static func installUsageBridge() throws {
        installBridgeBinary()
        let originalRoot = try loadForWrite()
        var root = originalRoot
        let current = root["statusLine"]
        var original = current?["command"]?.string ?? ""
        // Already wrapped: keep the real original instead of wrapping the wrapper (infinite recursion).
        if isOurWrapper(original) { original = storedOriginal(current) ?? "" }
        try FileManager.default.createDirectory(at: IslandPaths.home, withIntermediateDirectories: true)
        try original.write(to: originalStatusLineFile, atomically: true, encoding: .utf8)
        let script = """
        #!/bin/bash
        # Island usage bridge (managed). Original status line command is preserved below.
        input=$(cat)
        printf '%s' "$input" | "$HOME/\(marker)" --statusline-cache 2>/dev/null || :
        ORIGINAL=\(shellQuote(original))
        [ -n "$ORIGINAL" ] && printf '%s' "$input" | /bin/sh -c "$ORIGINAL"
        exit 0
        """
        try script.write(to: statuslineWrapper, atomically: true, encoding: .utf8)
        chmod(statuslineWrapper.path, 0o755)
        // Keep any other statusLine keys (padding, etc.) the user set.
        var sl = current.flatMap { $0.isObject ? $0 : nil } ?? .object([])
        sl["type"] = .string("command")
        sl["command"] = .string(statuslineWrapper.path)
        sl["islandOriginal"] = nil
        root["statusLine"] = sl
        try save(root, original: originalRoot)
        UsageReader.shared.refreshBridgeState()
    }

    static func removeUsageBridge() throws {
        let originalRoot = try loadForWrite()
        var root = originalRoot
        guard var sl = root["statusLine"], isOurWrapper(sl["command"]?.string) else { return }
        if let orig = storedOriginal(sl), !orig.isEmpty {
            sl["command"] = .string(orig)
            sl["islandOriginal"] = nil
            root["statusLine"] = sl
        } else {
            root["statusLine"] = nil
        }
        try save(root, original: originalRoot)
        try? FileManager.default.removeItem(at: originalStatusLineFile)
        UsageReader.shared.refreshBridgeState()
    }

    private static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}

/// Safe edits of an agent's JSON config file: parse failures never overwrite, key order and
/// numbers are preserved, writes happen only on change, and the newest 5 backups are kept.
enum JSONConfigFile {
    static let backupsKept = 5

    /// Millisecond stamp, so two saves in the same second each keep their own backup.
    static func backupStamp() -> Int { Int(Date().timeIntervalSince1970 * 1000) }

    /// Missing or blank file → empty object. Present but unparseable → throws, so we never clobber it.
    static func loadForWrite(_ url: URL) throws -> OrderedJSON {
        guard FileManager.default.fileExists(atPath: url.path) else { return .object([]) }
        let data = try Data(contentsOf: url)
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return .object([]) }
        guard let obj = try? OrderedJSON.parse(data), obj.isObject else {
            throw HookInstaller.UnreadableSettings(path: (url.path as NSString).abbreviatingWithTildeInPath)
        }
        return obj
    }

    static func load(_ url: URL) -> OrderedJSON { (try? loadForWrite(url)) ?? .object([]) }

    static func save(_ new: OrderedJSON, original: OrderedJSON, to link: URL) throws {
        guard new != original else { return }
        // Write through symlinks (dotfiles setups) instead of replacing the link with a plain file.
        let url = link.resolvingSymlinksInPath()
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        let prefix = url.lastPathComponent + ".island-backup-"
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if fm.fileExists(atPath: url.path) {
            let stamp = backupStamp()
            try? fm.copyItem(at: url, to: dir.appendingPathComponent("\(prefix)\(stamp)"))
            let names = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix(prefix) }
            let newestFirst = names.sorted { (Int($0.dropFirst(prefix.count)) ?? 0) > (Int($1.dropFirst(prefix.count)) ?? 0) }
            for name in newestFirst.dropFirst(backupsKept) { try? fm.removeItem(at: dir.appendingPathComponent(name)) }
        }
        try Data(new.serialized().utf8).write(to: url, options: .atomic)
    }
}
