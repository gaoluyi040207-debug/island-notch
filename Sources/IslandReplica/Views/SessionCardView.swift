import SwiftUI

/// Tags that every listed session has in common (e.g. all "Claude · Opus 5.5 · Terminal").
/// Repeating them on each row says nothing and truncates titles, so rows hide them unless hovered.
struct SharedTags {
    var agent = false, model = false, terminal = false
    init(_ sessions: [AgentSession]) {
        guard sessions.count > 1, let first = sessions.first else { return }
        agent = sessions.allSatisfy { $0.agentName == first.agentName }
        model = sessions.allSatisfy { $0.model == first.model }
        terminal = sessions.allSatisfy { $0.terminal.displayName == first.terminal.displayName }
    }
}

struct SessionCardView: View {
    let session: AgentSession
    let interaction: PendingInteraction?
    let isTop: Bool
    let isSelected: Bool
    let showCompletion: Bool
    var shared = SharedTags([])
    @ObservedObject var vm: IslandViewModel
    @State private var hover = false

    private var fs: CGFloat { CGFloat(vm.settings.contentFontSize) }
    private var mood: PetMood {
        if session.unreadCompletion && session.status == .idle { return .done }
        return session.status.mood
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            summary
                .contentShape(Rectangle())
                .hapticTap { vm.jump(to: session) }
            if let interaction {
                interactionBlock(interaction)
                    .modifier(ArmAfterAppear())
                    .id(interaction.id) // fresh @State for each new question/plan
                    .transition(.layer)
            } else if showCompletion, let msg = session.lastAssistantMessage {
                CompletionDetailView(prompt: session.lastPrompt, message: msg, errored: session.errored, fontSize: fs)
                    .transition(.layer)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(isSelected ? 0.09 : (hover && interaction == nil ? 0.055 : 0)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Theme.hairline.opacity(isSelected ? 1 : 0)))
        )
        .animation(.easeOut(duration: 0.15), value: hover)
        .onHover { hover = $0 }
        .contextMenu {
            Button("Jump to Session") { vm.jump(to: session) }
            Button("Copy Working Directory") {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(session.cwd, forType: .string)
            }
            Divider()
            Button("Archive") { vm.store.archive(session.id) }
        }
        .animation(Theme.islandSpring, value: interaction?.id)
        .animation(Theme.islandSpring, value: showCompletion)
    }

    // MARK: summary row

    private var summary: some View {
        HStack(alignment: .center, spacing: 12) {
            PixelPet(mood: mood, cell: 2.5)
                .frame(width: 34, alignment: .center)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(session.headline(showProject: vm.settings.showProjectName))
                        .font(.system(size: fs, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    tags
                }
                if let p = session.lastPrompt {
                    (Text("You: ").foregroundColor(Theme.tertiaryText) + Text(oneLine(p)).foregroundColor(Theme.secondaryText))
                        .font(.system(size: fs - 1))
                        .lineLimit(1)
                }
                if interaction == nil, let line = activityLine {
                    line.font(.system(size: fs - 1)).lineLimit(1)
                }
                if interaction == nil, vm.settings.showContextUsage, let c = session.context, c.level == .nearlyFull || c.level == .full,
                   session.status != .compacting {
                    ContextWarning(usage: c, agent: session.agentName, fontSize: fs - 2)
                }
                if vm.settings.showSubagents, session.runningSubagents > 0 {
                    HStack(spacing: 6) {
                        PixelPet(mood: .working, cell: 1.5, showGlyph: false, glow: false)
                        Text(session.runningSubagents == 1 ? "Running 1 agent" : "Running \(session.runningSubagents) agents")
                            .font(.system(size: fs - 2)).foregroundStyle(Theme.tertiaryText)
                    }
                }
                if vm.settings.showTasks, !session.tasks.isEmpty, interaction == nil {
                    TaskListView(tasks: session.tasks, fontSize: fs - 2)
                        .padding(.top, 3)
                }
            }
        }
    }

    private var activityLine: Text? {
        switch session.status {
        case .runningTool:
            let verb = Text(session.activityVerb ?? "Working").font(Theme.mono(fs - 1, .medium)).foregroundColor(mood.bright)
            guard let d = session.activityDetail else { return verb }
            return verb + Text(" ") + Text(oneLine(d)).foregroundColor(Theme.tertiaryText)
        case .thinking:
            return Text("Thinking...").foregroundColor(Theme.tertiaryText)
        case .compacting:
            return Text("Compacting context...").foregroundColor(Theme.explore)
        case .waitingForInput:
            return Text("Waiting for input").foregroundColor(Theme.alertBright)
        case .waitingForApproval:
            return Text("Needs approval").foregroundColor(Theme.alertBright)
        case .question:
            return Text("Waiting for answer").foregroundColor(Theme.alertBright)
        case .idle, .ended:
            if let m = session.lastAssistantMessage {
                let first = m.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? m
                let more = m.trimmingCharacters(in: .whitespacesAndNewlines).count > first.count
                return Text(first.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "") + (more ? "..." : "")).foregroundColor(session.errored ? Theme.alertBright.opacity(0.8) : .white.opacity(0.45))
            }
            return nil
        }
    }

    @ViewBuilder private var tags: some View {
        let reveal = hover || isSelected
        HStack(spacing: 5) {
            if !shared.agent || reveal {
                Tag(text: session.agentName, fg: Theme.claudeOrange, bg: Theme.claudeOrange.opacity(0.16))
            }
            if vm.settings.showModel, let m = session.model, !shared.model || reveal { Tag(text: m) }
            if vm.settings.showTerminalTag, !shared.terminal || reveal { Tag(text: session.terminal.displayName) }
            if vm.settings.showContextUsage, let c = session.context {
                ContextTag(usage: c, agent: session.agentName, detailed: reveal)
            }
            if session.unreadCompletion && session.status == .idle {
                Circle().fill(session.errored ? Theme.alert : Theme.idle).frame(width: 7, height: 7).padding(.horizontal, 5)
            } else {
                Tag(text: Self.duration(since: session.startedAt), fg: .white.opacity(0.45), bg: .white.opacity(0.07))
            }
            if isTop || hover || isSelected {
                Tag(text: "⌃G ↗", fg: Color(hex: 0x7DD3FC), bg: Color(hex: 0x0EA5E9).opacity(0.22))
                    .hapticTap { vm.jump(to: session) }
            }
        }
        .fixedSize()
    }

    @ViewBuilder private func interactionBlock(_ p: PendingInteraction) -> some View {
        switch p.kind {
        case .permission(let tool, let input):
            ApprovalView(interaction: p, tool: tool, input: input, cwd: session.cwd, source: session.source, vm: vm)
        case .question(let qs, let input):
            QuestionView(interaction: p, questions: qs, input: input, agentName: session.agentName, vm: vm)
        case .plan(let md, _):
            PlanReviewView(interaction: p, markdown: md, agentName: session.agentName, vm: vm)
        case .reminder(let message):
            ReminderView(interaction: p, message: message, session: session, vm: vm)
        }
    }

    private func oneLine(_ s: String) -> String {
        s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }

    static func duration(since d: Date) -> String {
        let s = Int(Date().timeIntervalSince(d))
        if s < 60 { return "<1m" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { return "\(s / 3600)h" }
        return "\(s / 86400)d"
    }
}

struct Tag: View {
    var text: String
    var fg: Color = .white.opacity(0.62)
    var bg: Color = Theme.tagBackground
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(fg)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(bg))
            .lineLimit(1)
    }
}

// MARK: - Context usage

extension ContextUsage {
    var color: Color {
        switch level {
        case .roomy: return Theme.idleBright
        case .filling: return Color(hex: 0xFACC15)
        case .nearlyFull: return Theme.alertBright
        case .full: return Theme.danger
        }
    }

    func explanation(agent: String) -> String {
        "Context: \(ContextUsage.short(used)) of \(ContextUsage.short(limit)) tokens used (\(percent)%). "
            + "This is how much of the conversation \(agent) can keep in mind at once. "
            + "When it fills up, \(agent) compacts: it summarizes older messages to make room, and some detail can be lost."
    }
}

/// A small ring that fills as the context window does, with the percentage. Hovered or selected,
/// it shows the token counts instead.
struct ContextTag: View {
    var usage: ContextUsage
    var agent: String
    var detailed: Bool

    var body: some View {
        let c = usage.color
        HStack(spacing: 4) {
            ZStack {
                Circle().stroke(c.opacity(0.25), lineWidth: 2)
                Circle().trim(from: 0, to: max(usage.fraction, 0.02))
                    .stroke(c, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 10, height: 10)
            Text(detailed ? "\(ContextUsage.short(usage.used)) / \(ContextUsage.short(usage.limit))" : "\(usage.percent)%")
        }
        .font(.system(size: 11, weight: .medium).monospacedDigit())
        .foregroundStyle(usage.level == .roomy ? Color.white.opacity(0.62) : c)
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(c.opacity(0.14)))
        .animation(.easeOut(duration: 0.3), value: usage.fraction)
        .help(usage.explanation(agent: agent))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Context \(usage.percent) percent full")
        .accessibilityHint(usage.explanation(agent: agent))
    }
}

/// One line under a session whose context is three-quarters full or more.
struct ContextWarning: View {
    var usage: ContextUsage
    var agent: String
    var fontSize: CGFloat

    var body: some View {
        let advice = usage.level == .full
            ? "\(agent) will compact soon. Start a new session for a fresh context."
            : "Getting full. \(agent) compacts automatically near the limit."
        (Text(Image(systemName: "gauge.with.dots.needle.67percent")) + Text(" Context \(usage.percent)% full · ").fontWeight(.semibold)
         + Text(advice).foregroundColor(Theme.tertiaryText))
            .font(.system(size: fontSize))
            .foregroundStyle(usage.color)
            .lineLimit(1)
            .help(usage.explanation(agent: agent))
    }
}

struct TaskListView: View {
    var tasks: [TaskItem]
    var fontSize: CGFloat

    var body: some View {
        let done = tasks.filter { $0.state == .completed }.count
        let active = tasks.filter { $0.state == .inProgress }.count
        VStack(alignment: .leading, spacing: 3) {
            (Text("Tasks ").foregroundColor(Theme.secondaryText).fontWeight(.semibold)
             + Text("(\(done) done, \(active) in progress, \(tasks.count - done - active) open)").foregroundColor(Theme.tertiaryText))
                .font(.system(size: fontSize))
            let visible = Array(tasks.filter { $0.state != .completed }.prefix(4))
            ForEach(visible) { t in
                HStack(spacing: 6) {
                    Image(systemName: t.state == .inProgress ? "circle.lefthalf.filled" : "circle")
                        .font(.system(size: fontSize - 1))
                        .foregroundStyle(t.state == .inProgress ? Theme.workBright : Theme.quaternaryText)
                    Text(t.content).font(.system(size: fontSize))
                        .foregroundStyle(t.state == .inProgress ? Theme.primaryText : Theme.secondaryText).lineLimit(1)
                }
            }
            if done > 0 {
                Text("… +\(done) completed").font(.system(size: fontSize)).foregroundStyle(Theme.quaternaryText)
            }
        }
    }
}

struct CompletionDetailView: View {
    var prompt: String?
    var message: String
    var errored: Bool
    var fontSize: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if let prompt {
                    (Text("You:  ").foregroundColor(Theme.tertiaryText)
                     + Text(prompt.replacingOccurrences(of: "\n", with: " ")).foregroundColor(Theme.primaryText))
                        .lineLimit(1)
                }
                Spacer()
                Text(errored ? "Failed" : "Done").foregroundStyle(errored ? Theme.alertBright : .white.opacity(0.42))
            }
            .font(.system(size: fontSize - 1, weight: .medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(InsetFill(header: true))

            ScrollView(.vertical, showsIndicators: false) {
                MarkdownText(markdown: message, fontSize: fontSize - 0.5)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220)
            .fixedSize(horizontal: false, vertical: true)
        }
        .background(InsetFill())
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.hairline))
    }
}

/// Lightweight block Markdown: headings, bullets, numbered lists, fenced code, inline styles.
struct MarkdownText: View {
    var markdown: String
    var fontSize: CGFloat

    private enum Block: Hashable { case text(String), bullet(String), heading(String), code(String), spacer }

    private var blocks: [Block] {
        var out: [Block] = []
        var code: [String]? = nil
        for raw in markdown.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if let c = code { out.append(.code(c.joined(separator: "\n"))); code = nil } else { code = [] }
                continue
            }
            if code != nil { code!.append(raw); continue }
            if line.isEmpty { if out.last != .spacer && !out.isEmpty { out.append(.spacer) }; continue }
            if line.hasPrefix("#") { out.append(.heading(line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces))) }
            else if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") { out.append(.bullet(String(line.dropFirst(2)))) }
            else { out.append(.text(line)) }
        }
        if let c = code { out.append(.code(c.joined(separator: "\n"))) }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
                switch b {
                case .text(let t): inline(t)
                case .heading(let t): inline(t).fontWeight(.bold)
                case .bullet(let t):
                    HStack(alignment: .firstTextBaseline, spacing: 5) { Text("•").foregroundStyle(Theme.secondaryText); inline(t) }
                case .code(let c):
                    Text(c).font(Theme.mono(fontSize - 1.5)).foregroundStyle(Theme.primaryText)
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.05)))
                case .spacer: Color.clear.frame(height: 6)
                }
            }
        }
        .font(.system(size: fontSize))
        .foregroundStyle(Theme.primaryText)
        .textSelection(.enabled)
    }

    private func inline(_ s: String) -> Text {
        if let a = try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(a)
        }
        return Text(s)
    }
}
