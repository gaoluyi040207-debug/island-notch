import AppKit
import SwiftUI

/// Polls the modifier state so shortcut hints appear while ⌘ is held (no input-monitoring permission needed).
final class ModifierState: ObservableObject {
    static let shared = ModifierState()
    @Published private(set) var commandHeld = false
    private var timer: Timer?
    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            let held = NSEvent.modifierFlags.contains(.command)
            if held != self?.commandHeld { withAnimation(.easeOut(duration: 0.12)) { self?.commandHeld = held } }
        }
    }
}

/// Approval / answer buttons: full-width, on the shared themed style (glass or black, with haptics).
struct IslandButtonStyle: ButtonStyle {
    enum Kind { case secondary, primary, danger }
    var kind: Kind
    func makeBody(configuration: Configuration) -> some View {
        let role: NookButtonStyle.Role = kind == .primary ? .primary : kind == .danger ? .danger : .secondary
        return NookButtonStyle(role: role, shape: .rounded(9), expand: true, pressScale: 0.97, minHeight: 28)
            .makeBody(configuration: configuration)
            .font(.system(size: 12.5, weight: .semibold))
    }
}

struct KeyHint: View {
    var text: String
    @ObservedObject private var mods = ModifierState.shared
    var body: some View {
        if mods.commandHeld {
            Text(text).font(Theme.mono(10, .medium)).opacity(0.55).transition(.opacity)
        }
    }
}

/// A card that pops open can land under a pointer that was about to click the app below, turning
/// that click into an approval. Its controls stay disabled (dimmed) for a moment after it appears,
/// like the delay on browser permission prompts.
struct ArmAfterAppear: ViewModifier {
    static let delay: Duration = .milliseconds(800)
    @State private var armed = false
    func body(content: Content) -> some View {
        content
            .disabled(!armed)
            .task {
                try? await Task.sleep(for: Self.delay)
                withAnimation(.easeOut(duration: 0.15)) { armed = true }
            }
    }
}

// MARK: - Approval

struct ApprovalView: View {
    let interaction: PendingInteraction
    let tool: String
    let input: JSONValue
    let cwd: String
    var source = "claude"
    @ObservedObject var vm: IslandViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Theme.alert)
                Text(tool).font(Theme.mono(13, .semibold)).foregroundStyle(Theme.alertBright)
                if let pending = pendingCount, pending > 1 {
                    Text("\(pending) pending").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.tertiaryText)
                }
            }
            ToolPreview(tool: tool, input: input, cwd: cwd)
            GlassGroup(spacing: 8) { HStack(spacing: 8) {
                Button { vm.decide(interaction, .deny(message: "Denied via Island")) } label: {
                    HStack(spacing: 5) { Text("Deny"); KeyHint(text: "⌘N") }
                }.buttonStyle(IslandButtonStyle(kind: .secondary))
                Button { vm.decide(interaction, .allow()) } label: {
                    HStack(spacing: 5) { Text("Allow Once"); KeyHint(text: "⌘Y") }
                }.buttonStyle(IslandButtonStyle(kind: .primary))
                if source == "codex" {
                    // Codex holds its own prompt back while Island has the request; this hands it back.
                    // (Codex rejects "bypass"/"always allow" replies from hooks, so they aren't offered.)
                    Button { vm.answerInTerminal(interaction) } label: {
                        Text("Answer in Terminal")
                    }.buttonStyle(IslandButtonStyle(kind: .secondary))
                } else {
                    Button { vm.decide(interaction, .allow(permissions: Permissions.bypass)) } label: {
                        HStack(spacing: 5) { Text("Bypass"); KeyHint(text: "⇧⌘B") }
                    }.buttonStyle(IslandButtonStyle(kind: .danger))
                }
            } }
        }
    }

    private var pendingCount: Int? { vm.store.pending.filter(\.isBlocking).count }
}

struct ToolPreview: View {
    let tool: String
    let input: JSONValue
    let cwd: String

    var body: some View {
        switch tool {
        case "Edit", "MultiEdit", "Write", "NotebookEdit":
            DiffPreview(diff: FileDiff.make(tool: tool, input: input, cwd: cwd))
        case "apply_patch":
            let patch = input["command"]?.string ?? input.string ?? ""
            VStack(alignment: .leading, spacing: 5) {
                LongInputWarning(text: patch, label: "patch")
                InsetBox {
                    Text(patch)
                        .font(Theme.mono(11.5)).foregroundStyle(Theme.primaryText)
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        case "Bash":
            let command = input["command"]?.string ?? input["command"]?.array?.compactMap(\.string).joined(separator: " ") ?? ""
            VStack(alignment: .leading, spacing: 5) {
                LongInputWarning(text: command, label: "command")
                InsetBox {
                    VStack(alignment: .leading, spacing: 5) {
                        if let d = input["description"]?.string {
                            Text(d).font(.system(size: 11.5)).foregroundStyle(Theme.tertiaryText)
                        }
                        (Text("$ ").foregroundColor(Theme.idle) + Text(command))
                            .font(Theme.mono(12)).foregroundStyle(Theme.primaryText)
                            .textSelection(.enabled)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        default:
            let entries = (input.object ?? [:]).sorted(by: { $0.key < $1.key })
            InsetBox {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(entries.prefix(8), id: \.key) { k, v in
                        (Text(k + ": ").foregroundColor(Theme.tertiaryText) + Text(v.string ?? v.jsonString).foregroundColor(Theme.primaryText))
                            .font(Theme.mono(11.5))
                    }
                    if entries.count > 8 {
                        Text("+\(entries.count - 8) more fields (not shown)")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.alert)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Warns when a tool input is long enough that part of it may be scrolled out of view.
struct LongInputWarning: View {
    let text: String
    let label: String

    var body: some View {
        let lines = text.components(separatedBy: "\n")
        let longLine = lines.contains { $0.count > 300 }
        if lines.count > 6 || longLine || text.count > 1500 {
            Text("\u{26A0}\u{FE0E} Long \(label): \(lines.count) lines, \(text.count) characters. Scroll to read all of it.")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.alert)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct InsetBox<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView(.vertical, showsIndicators: true) { content }
            .frame(maxHeight: 170)
            .fixedSize(horizontal: false, vertical: true)
            .background(InsetFill())
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline))
    }
}

struct DiffLine: Hashable {
    enum Kind { case context, add, del }
    var kind: Kind
    var number: Int?
    var text: String
}

struct FileDiff {
    var path: String
    var lines: [DiffLine]
    var isNewFile: Bool
    var added: Int { lines.filter { $0.kind == .add }.count }
    var removed: Int { lines.filter { $0.kind == .del }.count }

    static func make(tool: String, input: JSONValue, cwd: String) -> FileDiff {
        let abs = input["file_path"]?.string ?? input["notebook_path"]?.string ?? ""
        let path = abs.hasPrefix(cwd + "/") ? String(abs.dropFirst(cwd.count + 1)) : (abs as NSString).abbreviatingWithTildeInPath
        if tool == "Write" {
            let content = input["content"]?.string ?? ""
            let exists = FileManager.default.fileExists(atPath: abs)
            let lines = content.components(separatedBy: "\n").prefix(60).enumerated().map {
                DiffLine(kind: .add, number: $0.offset + 1, text: $0.element)
            }
            return FileDiff(path: path, lines: Array(lines), isNewFile: !exists)
        }
        var edits: [(String, String)] = []
        if let arr = input["edits"]?.array {
            edits = arr.map { ($0["old_string"]?.string ?? "", $0["new_string"]?.string ?? "") }
        } else {
            edits = [(input["old_string"]?.string ?? "", input["new_string"]?.string ?? input["new_source"]?.string ?? "")]
        }
        let fileText = (try? String(contentsOfFile: abs, encoding: .utf8)) ?? ""
        var out: [DiffLine] = []
        for (old, new) in edits {
            var start = 1
            if !old.isEmpty, let r = fileText.range(of: old) {
                start = fileText[..<r.lowerBound].reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
            }
            out += lineDiff(old.components(separatedBy: "\n"), new.components(separatedBy: "\n"), start: start)
        }
        return FileDiff(path: path, lines: out, isNewFile: false)
    }

    /// LCS line diff (inputs are small hunks).
    static func lineDiff(_ a: [String], _ b: [String], start: Int) -> [DiffLine] {
        let n = a.count, m = b.count
        guard n * m < 250_000 else {
            return a.enumerated().map { DiffLine(kind: .del, number: start + $0.offset, text: $0.element) }
                + b.enumerated().map { DiffLine(kind: .add, number: start + $0.offset, text: $0.element) }
        }
        var dp = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                dp[i][j] = a[i] == b[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
            }
        }
        var i = 0, j = 0, oldNo = start, newNo = start
        var out: [DiffLine] = []
        while i < n || j < m {
            if i < n, j < m, a[i] == b[j] {
                out.append(DiffLine(kind: .context, number: newNo, text: a[i])); i += 1; j += 1; oldNo += 1; newNo += 1
            } else if i < n, j == m || dp[i + 1][j] >= dp[i][j + 1] {
                out.append(DiffLine(kind: .del, number: oldNo, text: a[i])); i += 1; oldNo += 1
            } else {
                out.append(DiffLine(kind: .add, number: newNo, text: b[j])); j += 1; newNo += 1
            }
        }
        return out
    }
}

struct DiffPreview: View {
    let diff: FileDiff

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(diff.path).foregroundStyle(Theme.primaryText).lineLimit(1).truncationMode(.head)
                if diff.isNewFile {
                    Text("new file").foregroundStyle(Theme.idleBright)
                } else {
                    Text("+\(diff.added)").foregroundStyle(Theme.idleBright)
                    Text("-\(diff.removed)").foregroundStyle(Color(hex: 0xF87171))
                }
                Spacer()
            }
            .font(Theme.mono(12, .medium))
            .padding(.horizontal, 11)
            .padding(.vertical, 7)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(diff.lines.enumerated()), id: \.offset) { _, l in row(l) }
                }
            }
            .frame(maxHeight: 150)
            .fixedSize(horizontal: false, vertical: true)
        }
        .background(Theme.insetBackground)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline))
    }

    private func row(_ l: DiffLine) -> some View {
        let (sign, fg, bg): (String, Color, Color) = {
            switch l.kind {
            case .add: return ("+", Theme.idleBright, Color(hex: 0x0F2E17))
            case .del: return ("-", Color(hex: 0xF87171), Color(hex: 0x2E1111))
            case .context: return (" ", .white.opacity(0.5), .clear)
            }
        }()
        return HStack(spacing: 8) {
            Text(l.number.map(String.init) ?? "").foregroundStyle(fg.opacity(0.45)).frame(width: 30, alignment: .trailing)
            Text(sign).foregroundStyle(fg)
            Text(l.text.isEmpty ? " " : l.text).foregroundStyle(fg).lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(Theme.mono(12))
        .padding(.vertical, 2)
        .padding(.trailing, 8)
        .background(bg)
    }
}

// MARK: - Question

struct QuestionView: View {
    let interaction: PendingInteraction
    let questions: [QuestionSpec]
    let input: JSONValue
    let agentName: String
    @ObservedObject var vm: IslandViewModel

    @State private var step = 0
    @State private var answers: [String: String] = [:]
    @State private var multi: Set<Int> = []
    @State private var custom = ""

    private var q: QuestionSpec { questions[min(step, questions.count - 1)] }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "bubble.left.and.bubble.right.fill").font(.system(size: 12))
                Text("\(agentName)'s Question").font(.system(size: 13, weight: .semibold))
                if questions.count > 1 {
                    Spacer()
                    Text("Question \(step + 1) of \(questions.count)")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.tertiaryText)
                }
            }
            .foregroundStyle(Theme.alertBright)

            (Text(q.header.map { "[\($0)] " } ?? "").foregroundColor(Theme.alertBright) + Text(q.question).foregroundColor(.white))
                .font(.system(size: 13, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            if q.multiSelect {
                Text("Multi-select").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.tertiaryText)
            }

            VStack(spacing: 7) {
                ForEach(Array(q.options.enumerated()), id: \.offset) { i, opt in
                    OptionRow(index: i + 1, option: opt, multiSelect: q.multiSelect, checked: multi.contains(i)) {
                        choose(i)
                    }
                }
            }

            if q.multiSelect {
                Button("Confirm Selection (\(multi.count))") { confirmMulti() }
                    .buttonStyle(IslandButtonStyle(kind: .primary))
                    .disabled(multi.isEmpty)
            }

            HStack(spacing: 8) {
                TextField("Type or paste an answer...", text: $custom)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .nookField()
                    .onSubmit(submitCustom)
                Button(action: submitCustom) {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 13))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(NookButtonStyle(role: .secondary, shape: .circle, pressScale: 0.88))
                .disabled(custom.isEmpty)
            }

            if questions.count > 1 && step > 0 {
                Button { step -= 1; multi = [] } label: {
                    Text("Previous").font(.system(size: 12)).opacity(0.5).padding(.horizontal, 8).padding(.vertical, 3)
                }
                .buttonStyle(NookButtonStyle(role: .plain, shape: .capsule))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .islandQuestionOption)) { n in
            if let i = n.object as? Int, i - 1 < q.options.count { choose(i - 1) }
        }
    }

    private func choose(_ i: Int) {
        if q.multiSelect {
            if multi.contains(i) { multi.remove(i) } else { multi.insert(i) }
        } else {
            record(q.options[i].label)
        }
    }

    private func confirmMulti() {
        record(multi.sorted().map { q.options[$0].label }.joined(separator: ", "))
    }

    private func submitCustom() {
        let t = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        custom = ""
        record(t)
    }

    private func record(_ answer: String) {
        answers[q.question] = answer
        multi = []
        if step + 1 < questions.count {
            withAnimation(Theme.layerIn) { step += 1 }
        } else {
            vm.decide(interaction, .allow(updatedInput: Answers.updatedInput(input, answers: answers)))
        }
    }
}

struct OptionRow: View {
    var index: Int
    var option: QuestionOption
    var multiSelect: Bool
    var checked: Bool
    var action: () -> Void
    @State private var hover = false
    @Environment(\.islandTheme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(checked ? Theme.alert : Color(hex: 0xB75B24))
                    if multiSelect && checked {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                    } else {
                        Text("\(index)").font(.system(size: 12, weight: .bold))
                    }
                }
                .foregroundStyle(.white)
                .frame(width: 21, height: 21)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    if let d = option.description, !d.isEmpty {
                        Text(d).font(.system(size: 12)).foregroundStyle(Theme.secondaryText).lineLimit(2)
                    }
                }
                Spacer()
                KeyHint(text: "⌘\(index)")
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.quaternaryText)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .background {
                if theme == .black {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(hex: 0x2A190C).opacity(hover ? 1 : 0.85))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Theme.alert.opacity(hover && theme == .black ? 0.35 : 0), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(NookButtonStyle(role: .tinted(Theme.alert), shape: .rounded(12), pressScale: 0.98))
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.15), value: hover)
    }
}

// MARK: - Plan review

struct PlanReviewView: View {
    let interaction: PendingInteraction
    let markdown: String
    let agentName: String
    @ObservedObject var vm: IslandViewModel
    @State private var feedback = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet.clipboard.fill").font(.system(size: 12))
                Text("Exit Plan Mode").font(.system(size: 13, weight: .semibold))
                Tag(text: "Plan", fg: Theme.explore, bg: Theme.explore.opacity(0.18))
            }
            .foregroundStyle(Theme.alertBright)

            InsetBox {
                MarkdownText(markdown: markdown, fontSize: 12.5)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(spacing: 6) {
                PlanOption(index: 1, title: "Auto Mode", detail: "Claude evaluates each action") {
                    vm.decide(interaction, .allow(permissions: Permissions.acceptEdits))
                }
                PlanOption(index: 2, title: "Bypass Permissions", detail: "Skip all permission prompts") {
                    vm.decide(interaction, .allow(permissions: Permissions.bypass))
                }
                PlanOption(index: 3, title: "Manually Approve", detail: "Review each action · Safest") {
                    vm.decide(interaction, .allow())
                }
            }

            HStack(spacing: 8) {
                TextField("Tell \(agentName) what to change…", text: $feedback)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .nookField()
                    .onSubmit(sendFeedback)
                Button(action: sendFeedback) {
                    Image(systemName: "paperplane.fill").font(.system(size: 13))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(NookButtonStyle(role: .secondary, shape: .circle, pressScale: 0.88))
                .disabled(feedback.isEmpty)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .islandQuestionOption)) { n in
            switch n.object as? Int {
            case 1: vm.decide(interaction, .allow(permissions: Permissions.acceptEdits))
            case 2: vm.decide(interaction, .allow(permissions: Permissions.bypass))
            case 3: vm.decide(interaction, .allow())
            default: break
            }
        }
    }

    private func sendFeedback() {
        let t = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        vm.decide(interaction, .deny(message: t))
    }
}

struct PlanOption: View {
    var index: Int
    var title: String
    var detail: String
    var action: () -> Void
    @State private var hover = false
    @Environment(\.islandTheme) private var theme
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text("\(index)").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 21, height: 21)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color(hex: 0xB75B24)))
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                Text(detail).font(.system(size: 12)).foregroundStyle(Theme.tertiaryText)
                Spacer()
                KeyHint(text: "⌘\(index)")
            }
            .padding(.horizontal, 11).padding(.vertical, 7)
            .background {
                if theme == .black {
                    RoundedRectangle(cornerRadius: 9).fill(Color(hex: 0x2A190C).opacity(hover ? 1 : 0.85))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(NookButtonStyle(role: .tinted(Theme.alert), shape: .rounded(12), pressScale: 0.98))
        .onHover { hover = $0 }
    }
}

// MARK: - Read-only reminder

struct ReminderView: View {
    let interaction: PendingInteraction
    let message: String
    let session: AgentSession
    @ObservedObject var vm: IslandViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.alert)
                Text(message).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.primaryText).lineLimit(2)
            }
            GlassGroup(spacing: 8) { HStack(spacing: 8) {
                Button("Dismiss") { vm.store.dismissReminder(interaction) }
                    .buttonStyle(IslandButtonStyle(kind: .secondary))
                Button("Go to Terminal") { vm.store.dismissReminder(interaction); vm.jump(to: session) }
                    .buttonStyle(IslandButtonStyle(kind: .primary))
            } }
        }
    }
}
