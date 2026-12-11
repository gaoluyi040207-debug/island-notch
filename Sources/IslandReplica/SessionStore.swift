import AppKit
import Foundation
import IslandShared

/// Owns all sessions and pending interactions; turns hook events into state.
final class SessionStore: ObservableObject {
    @Published private(set) var sessions: [String: AgentSession] = [:]
    @Published private(set) var pending: [PendingInteraction] = []

    /// Diagnostics: the most recent hook event received, and how many arrived since launch.
    struct EventRecord { let date: Date; let event: String; let project: String; let terminal: String }
    @Published private(set) var lastEvent: EventRecord?
    @Published private(set) var eventCount = 0

    /// Callbacks into the presentation layer.
    var onInteractionArrived: ((PendingInteraction) -> Void)?
    var onCompletion: ((AgentSession) -> Void)?
    var onSound: ((SoundCategory) -> Void)?

    private var connections: [UUID: SocketServer.Connection] = [:]
    private var promptTimes: [Date] = []
    private var sweepTimer: Timer?

    /// The app's store, for Settings → Diagnostics.
    static weak var current: SessionStore?

    init() {
        SessionStore.current = self
        sweepTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.sweep() }
    }

    var orderedSessions: [AgentSession] {
        sessions.values.sorted {
            $0.priority != $1.priority ? $0.priority < $1.priority : $0.lastActivity > $1.lastActivity
        }
    }

    func pendingFor(_ sessionId: String) -> PendingInteraction? {
        pending.first { $0.sessionId == sessionId && $0.isBlocking } ?? pending.first { $0.sessionId == sessionId }
    }

    // MARK: ingest

    func ingest(_ env: WireEnvelope, connection: SocketServer.Connection) {
        guard let payload = JSONValue.parse(env.payloadJSON),
              let event = payload["hook_event_name"]?.string else {
            connection.respond(stdout: "{}"); return
        }
        eventCount += 1
        lastEvent = EventRecord(date: Date(), event: event,
                                project: ((payload["cwd"]?.string ?? "") as NSString).lastPathComponent,
                                terminal: env.env["TERM_PROGRAM"] ?? env.env["__CFBundleIdentifier"] ?? "unknown")
        let rawId = payload["session_id"]?.string ?? payload["conversation_id"]?.string ?? "unknown"
        let sid = env.source == "claude" ? rawId : "\(env.source):\(rawId)"

        if event == "SessionEnd" {
            removeSession(sid)
            return
        }
        // Codex: Esc/Ctrl-C ends the turn without a Stop. Settle it quietly (no sound, no reveal).
        if event == "Interrupt", var s = sessions[sid] {
            s.status = .idle
            s.activityVerb = nil; s.activityDetail = nil
            s.runningSubagents = 0
            s.lastActivity = Date()
            resolveStale(sessionId: sid, reason: "interrupted")
            sessions[sid] = s
            return
        }

        var s = sessions[sid] ?? AgentSession(id: sid, source: env.source, cwd: payload["cwd"]?.string ?? NSHomeDirectory())
        let isNew = sessions[sid] == nil
        defer { refreshContext(sid, force: isNew || event == "Stop" || event == "SessionStart") }
        if let cwd = payload["cwd"]?.string { s.cwd = cwd }
        if let t = payload["transcript_path"]?.string { s.transcriptPath = t }
        if env.agentPid > 1 { s.agentPid = env.agentPid }
        mergeTerminal(&s, env)
        if let m = payload["model"]?.string ?? payload["model"]?["display_name"]?.string { s.model = prettyModel(m) }
        s.lastActivity = Date()
        if s.status == .ended { s.status = .idle }
        // The last turn finished (Stop) and no new prompt has started one.
        let turnClosed = s.status == .idle || s.status == .waitingForInput

        switch event {
        case "SessionStart":
            s.status = .idle
            if isNew { onSound?(.sessionStart) }

        case "UserPromptSubmit":
            let prompt = payload["prompt"]?.string ?? ""
            if !prompt.isEmpty {
                s.lastPrompt = prompt
                if s.firstPrompt == nil { s.firstPrompt = prompt }
            }
            s.status = .thinking
            s.activityVerb = nil; s.activityDetail = nil
            s.unreadCompletion = false; s.errored = false
            s.lastAssistantMessage = nil
            // A new prompt means whatever the terminal was asking has been dealt with there.
            resolveStale(sessionId: sid, reason: "new prompt") { !$0.isBlocking }
            trackSpam()
            onSound?(.taskAcknowledge)

        case "PreToolUse":
            let tool = payload["tool_name"]?.string ?? "Tool"
            let input = payload["tool_input"] ?? .null
            // A tool call that starts well after a read-only "needs approval" reminder means the
            // user answered (or rejected) in the terminal: rejections fire no hook of their own.
            // Parallel calls start together, so a fresh reminder (<2 s) is left alone.
            // Subagents share the session id and keep calling tools while the main agent waits,
            // so only the main agent's own tool calls (no agent_id) count as "moved on".
            if payload["agent_id"] == nil {
                resolveStale(sessionId: sid, reason: "agent moved on") {
                    !$0.isBlocking && Date().timeIntervalSince($0.createdAt) > 2
                }
            }
            if !pending.contains(where: { $0.sessionId == sid }), s.status == .waitingForApproval { s.status = .runningTool }
            // A background subagent's tool call after Stop must not reopen the finished turn.
            if !(turnClosed && payload["agent_id"] != nil) {
                s.status = .runningTool
                s.activityVerb = tool
                s.activityDetail = ToolDescriber.detail(tool: tool, input: input, cwd: s.cwd)
            }
            if tool == "TodoWrite", let todos = input["todos"]?.array { s.tasks = parseTodos(todos) }
            if tool == "Task" || tool == "Agent" { /* counted via SubagentStart */ }

        case "PostToolUse", "PostToolUseFailure":
            // This tool ran → its approval (and any read-only reminder) was settled elsewhere.
            // Requests for other, parallel tool calls stay pending.
            let tool = payload["tool_name"]?.string
            let input = payload["tool_input"] ?? .null
            resolveStale(sessionId: sid, reason: "answered elsewhere") { p in
                switch p.kind {
                case .reminder: return true
                case .permission(let t, let i): return t == tool && i == input
                case .question(_, let i): return tool == "AskUserQuestion" && i == input
                case .plan(_, let i): return tool == "ExitPlanMode" && i == input
                }
            }
            // Only an open turn goes back to "Thinking". A PostToolUse that lands after Stop (e.g. a
            // run_in_background Bash, or hook delivery racing the Stop) would otherwise pin the
            // session on Thinking forever: nothing else resets it and the idle sweep skips active ones.
            if !turnClosed, !pending.contains(where: { $0.sessionId == sid && $0.isBlocking }) { s.status = .thinking }

        case "PermissionRequest":
            handlePermission(&s, payload: payload, connection: connection)

        case "Notification":
            let type = payload["notification_type"]?.string ?? ""
            let message = payload["message"]?.string ?? ""
            if type == "idle_prompt" || message.localizedCaseInsensitiveContains("waiting for your input") {
                if !s.status.needsAttention { s.status = .waitingForInput }
                onSound?(.idleReminder)
            } else if type == "permission_prompt" || message.localizedCaseInsensitiveContains("permission") {
                if !pending.contains(where: { $0.sessionId == sid && $0.isBlocking }) {
                    s.status = .waitingForApproval
                    let p = PendingInteraction(sessionId: sid, kind: .reminder(message: message.isEmpty ? "Needs approval" : message))
                    pending.append(p)
                    sessions[sid] = s
                    onSound?(.inputRequired)
                    onInteractionArrived?(p)
                }
            }

        case "Stop", "StopFailure", "SubagentStop":
            break

        case "PreCompact":
            s.status = .compacting
            s.activityVerb = nil
            s.activityDetail = "Compacting context..."
            onSound?(.resourceLimit)

        case "SubagentStart":
            s.runningSubagents += 1

        default:
            break
        }

        if event == "SubagentStop" { s.runningSubagents = max(0, s.runningSubagents - 1) }

        if event == "Stop" || event == "StopFailure" {
            s.status = .idle
            s.activityVerb = nil; s.activityDetail = nil
            s.completedAt = Date()
            s.runningSubagents = 0
            s.errored = event == "StopFailure"
            if let m = payload["last_assistant_message"]?.string, !m.isEmpty {
                s.lastAssistantMessage = m
            } else if env.source == "claude", let tp = s.transcriptPath, let m = TranscriptReader.lastAssistantText(path: tp) {
                s.lastAssistantMessage = m
            }
            if env.source == "claude", let tp = s.transcriptPath, let model = TranscriptReader.lastModel(path: tp) { s.model = prettyModel(model) }
            s.unreadCompletion = true
            resolveStale(sessionId: sid, reason: "turn ended")
            sessions[sid] = s
            onSound?(s.errored ? .taskError : .taskComplete)
            onCompletion?(s)
            return
        }

        sessions[sid] = s
        if isNew, s.model == nil, env.source == "claude", let tp = s.transcriptPath, let model = TranscriptReader.lastModel(path: tp) {
            sessions[sid]?.model = prettyModel(model)
        }
    }

    private func handlePermission(_ s: inout AgentSession, payload: JSONValue, connection: SocketServer.Connection) {
        let tool = payload["tool_name"]?.string ?? "Tool"
        let input = payload["tool_input"] ?? .null
        let kind: InteractionKind
        if tool == "AskUserQuestion", let qs = input["questions"]?.array, !qs.isEmpty {
            kind = .question(qs.map(parseQuestion), input: input)
            s.status = .question
        } else if tool == "ExitPlanMode" {
            kind = .plan(markdown: input["plan"]?.string ?? "", input: input)
            s.status = .waitingForApproval
        } else {
            kind = .permission(toolName: tool, input: input)
            s.status = .waitingForApproval
            s.activityVerb = tool
            s.activityDetail = ToolDescriber.detail(tool: tool, input: input, cwd: s.cwd)
        }
        // Drop read-only reminders for the same session; the real request supersedes them.
        pending.removeAll { $0.sessionId == s.id && !$0.isBlocking }
        var p = PendingInteraction(sessionId: s.id, kind: kind)
        p.permissionSuggestions = payload["permission_suggestions"]
        connections[p.id] = connection
        let pid = p.id
        connection.onHangup = { [weak self] in self?.connectionDropped(pid) }
        pending.append(p)
        sessions[s.id] = s
        onSound?(.inputRequired)
        onInteractionArrived?(p)
    }

    // MARK: decisions

    func resolve(_ interaction: PendingInteraction, with decision: InteractionDecision) {
        guard let idx = pending.firstIndex(where: { $0.id == interaction.id }) else { return }
        pending.remove(at: idx)
        if let conn = connections.removeValue(forKey: interaction.id) {
            let source = sessions[interaction.sessionId]?.source ?? "claude"
            conn.respond(stdout: HookResponse.permission(decision, source: source))
        }
        if var s = sessions[interaction.sessionId], !decision.isPassThrough,
           !pending.contains(where: { $0.sessionId == s.id && $0.isBlocking }) {
            s.status = .thinking
            sessions[s.id] = s
        }
    }

    func dismissReminder(_ interaction: PendingInteraction) {
        pending.removeAll { $0.id == interaction.id }
    }

    private func connectionDropped(_ id: UUID) {
        guard let p = pending.first(where: { $0.id == id }) else { return }
        connections[id] = nil
        pending.removeAll { $0.id == id }
        if var s = sessions[p.sessionId], s.status.needsAttention, !pending.contains(where: { $0.sessionId == s.id }) {
            s.status = .thinking
            sessions[s.id] = s
        }
    }

    private func resolveStale(sessionId: String, reason: String,
                              where matches: (PendingInteraction) -> Bool = { _ in true }) {
        let stale = pending.filter { $0.sessionId == sessionId && matches($0) }
        guard !stale.isEmpty else { return }
        let ids = Set(stale.map(\.id))
        for p in stale { connections.removeValue(forKey: p.id)?.respond(stdout: "") }
        pending.removeAll { ids.contains($0.id) }
    }

    // MARK: session lifecycle

    func markRead(_ id: String) {
        guard sessions[id]?.unreadCompletion == true else { return }
        sessions[id]?.unreadCompletion = false
    }

    func archive(_ id: String) { removeSession(id) }

    func removeSession(_ id: String) {
        resolveStale(sessionId: id, reason: "session ended")
        sessions[id] = nil
        contextReadAt[id] = nil
    }

    private func sweep() {
        let timeout = TimeInterval(AppSettings.shared.idleTimeoutMinutes * 60)
        for s in sessions.values {
            let pidDead = s.agentPid > 1 && kill(s.agentPid, 0) != 0 && errno == ESRCH
                && Date().timeIntervalSince(s.lastActivity) > 120 && !s.status.needsAttention
            let stale = timeout > 0 && Date().timeIntervalSince(s.lastActivity) > timeout && !s.status.isActive
            if pidDead || (stale && !s.status.needsAttention) { removeSession(s.id) }
        }
    }

    private func trackSpam() {
        let now = Date()
        promptTimes = promptTimes.filter { now.timeIntervalSince($0) < 10 } + [now]
        if promptTimes.count >= 3 { onSound?(.userSpam); promptTimes.removeAll() }
    }

    // MARK: parsing helpers

    private func mergeTerminal(_ s: inout AgentSession, _ env: WireEnvelope) {
        let e = env.env
        if let v = e["TERM_PROGRAM"] { s.terminal.termProgram = v }
        if let v = e["__CFBundleIdentifier"] { s.terminal.bundleId = v }
        if let v = e["ITERM_SESSION_ID"], TerminalJumper.isValidITermEnvValue(v) { s.terminal.itermSessionId = v }
        if let v = e["TERM_SESSION_ID"] { s.terminal.termSessionId = v }
        if let v = e["TMUX_PANE"] { s.terminal.tmuxPane = v }
        if let v = e["TMUX"], let sock = v.split(separator: ",").first { s.terminal.tmuxSocket = String(sock) }
        if let v = e["KITTY_WINDOW_ID"] { s.terminal.kittyWindowId = v }
        if let v = e["KITTY_LISTEN_ON"] { s.terminal.kittyListenOn = v }
        if let v = e["WEZTERM_PANE"] { s.terminal.weztermPane = v }
        if let t = env.tty, TerminalJumper.isValidTTY(t) { s.terminal.tty = t }
    }

    private func parseQuestion(_ q: JSONValue) -> QuestionSpec {
        QuestionSpec(
            question: q["question"]?.string ?? "",
            header: q["header"]?.string,
            options: (q["options"]?.array ?? []).map {
                QuestionOption(label: $0["label"]?.string ?? $0.string ?? "", description: $0["description"]?.string)
            },
            multiSelect: q["multiSelect"]?.bool ?? false)
    }

    private func parseTodos(_ todos: [JSONValue]) -> [TaskItem] {
        todos.enumerated().map { i, t in
            TaskItem(id: t["id"]?.string ?? "\(i)",
                     content: t["content"]?.string ?? t["subject"]?.string ?? "",
                     state: TaskItem.State(rawValue: t["status"]?.string ?? "") ?? .pending)
        }
    }

    // MARK: context usage

    private var contextReadAt: [String: Date] = [:]
    private let contextQueue = DispatchQueue(label: "island.context-usage", qos: .utility)

    /// Re-reads how full the session's context is from its transcript, off the main thread.
    /// Tool calls can arrive many times a second, so reads are throttled to one per 2 s per session.
    private func refreshContext(_ sid: String, force: Bool) {
        guard let s = sessions[sid], let path = s.transcriptPath else { return }
        let now = Date()
        if !force, let last = contextReadAt[sid], now.timeIntervalSince(last) < 2 { return }
        contextReadAt[sid] = now
        let source = s.source
        contextQueue.async { [weak self] in
            guard let usage = TranscriptReader.contextUsage(path: path, source: source) else { return }
            DispatchQueue.main.async {
                guard let self, self.sessions[sid] != nil, self.sessions[sid]?.context != usage else { return }
                self.sessions[sid]?.context = usage
            }
        }
    }

    private func prettyModel(_ raw: String) -> String {
        // claude-opus-4-5-20251101 → Opus 4.5 ; already-pretty names pass through.
        let lower = raw.lowercased()
        guard lower.hasPrefix("claude-") else { return raw }
        let parts = lower.dropFirst(7).split(separator: "-")
        guard let family = parts.first else { return raw }
        let nums = parts.dropFirst().filter { $0.count <= 2 && Int($0) != nil }
        return ([family.capitalized] + [nums.joined(separator: ".")]).filter { !$0.isEmpty }.joined(separator: " ")
    }
}

private extension InteractionDecision {
    var isPassThrough: Bool { if case .passThrough = self { return true }; return false }
}

/// Builds Claude Code hook stdout for PermissionRequest decisions.
enum HookResponse {
    /// Codex accepts only `behavior` and `message`: updatedInput / updatedPermissions make its
    /// hook fail (and fall back to its own prompt), so they are left out for Codex.
    static func permission(_ decision: InteractionDecision, source: String = "claude") -> String {
        var d: [String: JSONValue]
        switch decision {
        case .allow(let input, let perms):
            d = ["behavior": .string("allow")]
            if source == "claude" {
                if let input { d["updatedInput"] = input }
                if let perms { d["updatedPermissions"] = perms }
            }
        case .deny(let message):
            d = ["behavior": .string("deny"), "message": .string(message)]
        case .passThrough:
            return ""
        }
        let out: JSONValue = .object(["hookSpecificOutput": .object([
            "hookEventName": .string("PermissionRequest"),
            "decision": .object(d),
        ])])
        return out.jsonString
    }
}

/// Short human descriptions of tool calls ("Edit src/auth/middleware.ts").
enum ToolDescriber {
    static func detail(tool: String, input: JSONValue, cwd: String) -> String? {
        func rel(_ p: String?) -> String? {
            guard let p else { return nil }
            if p.hasPrefix(cwd + "/") { return String(p.dropFirst(cwd.count + 1)) }
            return (p as NSString).abbreviatingWithTildeInPath
        }
        switch tool {
        case "Read", "Edit", "MultiEdit", "Write", "NotebookEdit":
            return rel(input["file_path"]?.string ?? input["notebook_path"]?.string)
        case "Bash": return input["description"]?.string ?? input["command"]?.string
        case "apply_patch": return PatchSummary.files(input["command"]?.string ?? input.string ?? "").first.flatMap { rel($0) } ?? "patch"
        case "Grep": return input["pattern"]?.string
        case "Glob": return input["pattern"]?.string
        case "WebFetch": return input["url"]?.string
        case "WebSearch": return input["query"]?.string
        case "Task", "Agent": return input["description"]?.string
        case "Skill": return input["skill"]?.string ?? input["command"]?.string
        case "TodoWrite": return "Updating tasks"
        default:
            return input.object?.values.compactMap(\.string).first
        }
    }

    static func gerund(_ tool: String?) -> String {
        switch tool {
        case "Read"?: return "Reading"
        case "Edit"?, "MultiEdit"?, "NotebookEdit"?, "apply_patch"?: return "Editing"
        case "Write"?: return "Writing"
        case "Bash"?: return "Running"
        case "Grep"?, "WebSearch"?: return "Searching"
        case "Glob"?: return "Finding"
        case "WebFetch"?: return "Fetching"
        case "Task"?, "Agent"?: return "Tasking"
        case "Skill"?: return "Running Skill"
        case nil: return "Thinking..."
        default: return "Working..."
        }
    }
}

/// Reads the tail of a Claude Code JSONL transcript.
enum TranscriptReader {
    static func tail(_ path: String, bytes: Int = 256 * 1024) -> [JSONValue] {
        guard let h = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        let start = size > UInt64(bytes) ? size - UInt64(bytes) : 0
        try? h.seek(toOffset: start)
        let data = h.readDataToEndOfFile()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { JSONValue.parse(String($0)) }
    }

    static func lastAssistantText(path: String) -> String? {
        for entry in tail(path).reversed() where entry["type"]?.string == "assistant" {
            let content = entry["message"]?["content"]?.array ?? []
            let texts = content.compactMap { $0["type"]?.string == "text" ? $0["text"]?.string : nil }
            if !texts.isEmpty { return texts.joined(separator: "\n") }
        }
        return nil
    }

    static func lastModel(path: String) -> String? {
        for entry in tail(path, bytes: 64 * 1024).reversed() {
            if let m = entry["message"]?["model"]?.string, m.hasPrefix("claude") { return m }
        }
        return nil
    }
}

/// Reads file names out of a Codex `apply_patch` body ("*** Update File: path").
enum PatchSummary {
    static func files(_ patch: String) -> [String] {
        let prefixes = ["*** Update File: ", "*** Add File: ", "*** Delete File: "]
        return patch.split(separator: "\n").compactMap { line in
            prefixes.first { line.hasPrefix($0) }.map { String(line.dropFirst($0.count)).trimmingCharacters(in: .whitespaces) }
        }
    }
}
