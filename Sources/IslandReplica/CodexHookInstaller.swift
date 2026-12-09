import Foundation

/// Installs Island's hooks for the Codex CLI: entries in $CODEX_HOME/hooks.json (same layout as
/// Claude Code's settings.json "hooks") and `[features] hooks = true` in config.toml.
///
/// Codex differences that shape this:
/// - A PermissionRequest reply may only carry `behavior` (+ `message`); updatedInput /
///   updatedPermissions make the hook fail, so Codex cards offer Allow / Deny / Answer in Terminal.
/// - The hook runs *before* Codex shows its own approval prompt, so the terminal shows nothing
///   while Island holds the request; "Answer in Terminal" hands it back.
/// - Codex asks the user to trust new or changed hooks the next time it starts.
enum CodexHookInstaller {
    static let events: [(name: String, matcher: String?, timeout: Int?)] = [
        ("SessionStart", "startup|resume|clear", nil), ("UserPromptSubmit", nil, nil),
        ("PreToolUse", nil, nil), ("PermissionRequest", nil, 7200), ("PostToolUse", nil, nil),
        ("Stop", nil, nil), ("SubagentStart", nil, nil), ("SubagentStop", nil, nil),
        ("PreCompact", nil, nil), ("Interrupt", nil, nil),
    ]

    static var home: URL {
        if let env = ProcessInfo.processInfo.environment["CODEX_HOME"], !env.isEmpty {
            return URL(fileURLWithPath: (env as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }
    static var hooksURL: URL { home.appendingPathComponent("hooks.json") }
    static var configURL: URL { home.appendingPathComponent("config.toml") }

    /// Codex is present if its home folder exists.
    static var isAvailable: Bool { FileManager.default.fileExists(atPath: home.path) }

    static var command: String {
        "/bin/sh -c '[ -x \"$HOME/\(HookInstaller.marker)\" ] && exec \"$HOME/\(HookInstaller.marker)\" --source codex; exit 0'"
    }

    private static func isOurs(_ c: String) -> Bool { c.contains(HookInstaller.marker) && c.contains("--source codex") }

    private static func ours(in v: OrderedJSON?) -> [String] {
        (v?.array ?? []).flatMap { ($0["hooks"]?.array ?? []).compactMap { $0["command"]?.string }.filter(isOurs) }
    }

    static var installedEventCount: Int {
        let hooks = JSONConfigFile.load(hooksURL)["hooks"]
        return events.filter { !ours(in: hooks?[$0.name]).isEmpty }.count
    }

    static var isOutdated: Bool {
        guard case .object(let entries)? = JSONConfigFile.load(hooksURL)["hooks"] else { return false }
        return entries.contains { e in ours(in: e.value).contains { $0 != command } }
    }

    /// Another tool's PermissionRequest hook (e.g. Vibe Island) would race with ours.
    static var conflictingPermissionHook: String? {
        for entry in JSONConfigFile.load(hooksURL)["hooks"]?["PermissionRequest"]?.array ?? [] {
            if let c = (entry["hooks"]?.array ?? []).compactMap({ $0["command"]?.string }).first(where: { !isOurs($0) }) { return c }
        }
        return nil
    }

    static func install() throws {
        HookInstaller.installBridgeBinary()
        let original = try JSONConfigFile.loadForWrite(hooksURL)
        var root = original
        var hooks = root["hooks"].flatMap { $0.isObject ? $0 : nil } ?? .object([])
        if case .object(let entries) = hooks { // upgrade our own entries in place
            for (name, value) in entries {
                guard let arr = value.array else { continue }
                hooks[name] = .array(arr.map { entry in
                    guard let hs = entry["hooks"]?.array else { return entry }
                    var e = entry
                    e["hooks"] = .array(hs.map { h in
                        guard let c = h["command"]?.string, isOurs(c), c != command else { return h }
                        var h = h; h["command"] = .string(command); return h
                    })
                    return e
                })
            }
        }
        for e in events where ours(in: hooks[e.name]).isEmpty {
            var hook: OrderedJSON = .object([("type", .string("command")), ("command", .string(command))])
            if let t = e.timeout { hook["timeout"] = .number(String(t)) }
            var entry: OrderedJSON = .object([])
            if let m = e.matcher { entry["matcher"] = .string(m) }
            entry["hooks"] = .array([hook])
            hooks[e.name] = .array((hooks[e.name]?.array ?? []) + [entry])
        }
        root["hooks"] = hooks
        try JSONConfigFile.save(root, original: original, to: hooksURL)
        try enableHooksFeature()
    }

    static func uninstall() throws {
        let original = try JSONConfigFile.loadForWrite(hooksURL)
        var root = original
        guard case .object(let entries)? = root["hooks"] else { return }
        var kept: [(key: String, value: OrderedJSON)] = []
        for (name, value) in entries {
            guard let arr = value.array else { kept.append((name, value)); continue }
            let filtered: [OrderedJSON] = arr.compactMap { entry in
                guard let hs = entry["hooks"]?.array else { return entry }
                let rest = hs.filter { !isOurs($0["command"]?.string ?? "") }
                if rest.isEmpty { return nil }
                var e = entry; e["hooks"] = .array(rest); return e
            }
            if !filtered.isEmpty { kept.append((name, .array(filtered))) }
        }
        root["hooks"] = .object(kept)
        try JSONConfigFile.save(root, original: original, to: hooksURL)
        // The [features] flag is left alone: other tools may rely on it.
    }

    // MARK: config.toml [features] hooks

    /// `cannotEdit`: `features` is defined with dotted keys or an inline table, where adding a
    /// `[features]` header or a new line would make config.toml invalid; the user must edit it.
    enum FeatureState { case enabled, disabledByUser, missing, cannotEdit }

    static var hooksFeature: FeatureState {
        let text = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        return featureState(in: text)
    }

    /// Strips a trailing `# comment` that isn't inside a quoted string.
    static func stripComment(_ line: String) -> String {
        var inQuote: Character?
        for (i, ch) in line.enumerated() {
            if let q = inQuote { if ch == q { inQuote = nil } }
            else if ch == "\"" || ch == "'" { inQuote = ch }
            else if ch == "#" { return String(line.prefix(i)) }
        }
        return line
    }

    /// Normalises a dotted TOML key: trims segments and drops quotes (`"features" . hooks` → features.hooks).
    static func normalizeKey(_ k: String) -> String {
        k.split(separator: ".").map {
            $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }.joined(separator: ".")
    }

    /// Table name of a header line (`[ features ] # x` → "features"); array tables get a "[[" prefix.
    static func tableName(_ rawLine: String) -> String? {
        let line = stripComment(rawLine).trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("[["), line.hasSuffix("]]") { return "[[" + normalizeKey(String(line.dropFirst(2).dropLast(2))) }
        guard line.hasPrefix("["), line.hasSuffix("]") else { return nil }
        return normalizeKey(String(line.dropFirst().dropLast()))
    }

    static func featureState(in text: String) -> FeatureState {
        var table = ""
        var definedOutsideHeader = false
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if let name = tableName(String(raw)) { table = name; continue }
            let line = stripComment(String(raw)).trimmingCharacters(in: .whitespaces)
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = normalizeKey(String(line[..<eq]))
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            let full = table.isEmpty ? key : table + "." + key
            if full == "features.hooks" || full == "features.codex_hooks" {
                if table != "features" { definedOutsideHeader = true }
                return value == "true" ? .enabled : .disabledByUser
            }
            if full == "features" { // inline table: features = { hooks = true, ... }
                let inner = value.trimmingCharacters(in: CharacterSet(charactersIn: "{} "))
                for pair in inner.split(separator: ",") {
                    let kv = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                    if kv.count == 2, kv[0] == "hooks" || kv[0] == "codex_hooks" { return kv[1] == "true" ? .enabled : .disabledByUser }
                }
                return .cannotEdit
            }
            if full.hasPrefix("features."), table != "features", !table.hasPrefix("features.") { definedOutsideHeader = true }
        }
        return definedOutsideHeader ? .cannotEdit : .missing
    }

    /// Adds `hooks = true` under the existing [features] table, or appends that table. Never adds a
    /// second [features] header (that breaks Codex startup) and never overrides an explicit false.
    static func enableHooksFeature() throws {
        let fm = FileManager.default
        let text = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        guard featureState(in: text) == .missing else { return }
        var lines = text.isEmpty ? [] : text.components(separatedBy: "\n")
        if let i = lines.firstIndex(where: { tableName($0) == "features" }) {
            lines.insert("hooks = true", at: i + 1)
        } else {
            if let last = lines.last, !last.isEmpty { lines.append("") }
            lines += ["[features]", "hooks = true", ""]
        }
        if fm.fileExists(atPath: configURL.path) {
            try? fm.copyItem(at: configURL, to: home.appendingPathComponent("config.toml.island-backup-\(JSONConfigFile.backupStamp())"))
        }
        // Write through a symlink (dotfiles) instead of replacing it.
        try lines.joined(separator: "\n").write(to: configURL.resolvingSymlinksInPath(), atomically: true, encoding: .utf8)
    }
}
