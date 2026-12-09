import Foundation

/// How full a session's context window is: what the model sees on its next turn, against its limit.
struct ContextUsage: Equatable {
    var used: Int
    var limit: Int

    var fraction: Double { limit > 0 ? min(Double(used) / Double(limit), 1) : 0 }
    var percent: Int { Int((fraction * 100).rounded()) }
    var remaining: Int { max(limit - used, 0) }

    enum Level { case roomy, filling, nearlyFull, full }
    /// Claude Code compacts on its own as the window fills, so warn well before 100%.
    var level: Level {
        switch fraction {
        case ..<0.5: return .roomy
        case ..<0.75: return .filling
        case ..<0.9: return .nearlyFull
        default: return .full
        }
    }

    /// "313k", "1.2M".
    static func short(_ tokens: Int) -> String {
        if tokens >= 1_000_000 {
            let m = Double(tokens) / 1_000_000
            return m.truncatingRemainder(dividingBy: 1) < 0.05 ? "\(Int(m))M" : String(format: "%.1fM", m)
        }
        if tokens >= 1000 { return "\(Int((Double(tokens) / 1000).rounded()))k" }
        return "\(tokens)"
    }

    /// Context window of a Claude model. Every current model (Opus/Sonnet 4.6 and later, all 5.x,
    /// Fable, Mythos, Haiku 5.5) has 1M; Haiku 4.5 and older models have 200K unless run as "[1m]".
    static func claudeWindow(model: String?, used: Int) -> Int {
        let m = (model ?? "").lowercased()
        if m.contains("[1m]") { return 1_000_000 }
        let legacy = ["claude-3", "claude-haiku-4-5", "claude-opus-4-5", "claude-opus-4-1", "claude-opus-4-0",
                      "claude-opus-4-2", "claude-sonnet-4-5", "claude-sonnet-4-0", "claude-sonnet-4-2"]
        let limit = legacy.contains { m.hasPrefix($0) } ? 200_000 : 1_000_000
        // Already past 200K means the session runs with the 1M window.
        return used > limit ? 1_000_000 : limit
    }
}

extension TranscriptReader {
    /// Context in use according to the newest usage record in the transcript.
    /// Claude Code: the last main-thread assistant message's input + cached + output tokens.
    /// Codex: the last `token_count` event, which also states the model's window.
    static func contextUsage(path: String, source: String) -> ContextUsage? {
        if let u = scanUsage(path: path, bytes: 128 * 1024, source: source) {
            missSize[path] = nil
            return u
        }
        // Tool results can make single lines huge, so look further back, but only once per real
        // change: a session with no usage record yet would otherwise re-read 2 MB every refresh.
        let size = ((try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? NSNumber)?.uint64Value ?? 0
        if let missed = missSize[path], size < missed + 256 * 1024 { return nil }
        if let u = scanUsage(path: path, bytes: 2 * 1024 * 1024, source: source) {
            missSize[path] = nil
            return u
        }
        missSize[path] = size
        return nil
    }

    /// File size at the last full scan that found nothing. Only touched from SessionStore's serial context queue.
    private static var missSize: [String: UInt64] = [:]

    private static func scanUsage(path: String, bytes: Int, source: String) -> ContextUsage? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > UInt64(bytes) ? size - UInt64(bytes) : 0)
        let text = String(decoding: h.readDataToEndOfFile(), as: UTF8.self)
        // Parse only candidate lines, newest first.
        for line in text.split(separator: "\n").reversed() {
            if source == "codex" {
                guard line.contains("\"token_count\""), let e = JSONValue.parse(String(line)) else { continue }
                let info = e["payload"]?["info"] ?? e["info"]
                guard let last = info?["last_token_usage"], let window = info?["model_context_window"]?.double else { continue }
                let used = last["total_tokens"]?.double
                    ?? ((last["input_tokens"]?.double ?? 0) + (last["output_tokens"]?.double ?? 0))
                return ContextUsage(used: Int(used), limit: Int(window))
            }
            guard line.contains("\"usage\""), line.contains("\"assistant\""), let e = JSONValue.parse(String(line)),
                  e["type"]?.string == "assistant", e["isSidechain"]?.bool != true,
                  let u = e["message"]?["usage"] else { continue }
            let used = [u["input_tokens"], u["cache_read_input_tokens"], u["cache_creation_input_tokens"], u["output_tokens"]]
                .compactMap { $0?.double }.reduce(0, +)
            guard used > 0 else { continue } // synthetic messages carry empty usage
            let model = e["message"]?["model"]?.string
            return ContextUsage(used: Int(used), limit: ContextUsage.claudeWindow(model: model, used: Int(used)))
        }
        return nil
    }
}
