import Foundation
import SwiftUI

enum SessionStatus: String {
    case idle, thinking, runningTool, waitingForApproval, question, compacting, waitingForInput, ended

    var label: String {
        switch self {
        case .idle: return "Ready"
        case .thinking: return "Thinking"
        case .runningTool: return "Running tool"
        case .waitingForApproval: return "Needs approval"
        case .question: return "Waiting for answer"
        case .compacting: return "Compacting"
        case .waitingForInput: return "Waiting for input"
        case .ended: return "Ended"
        }
    }

    /// Visual family used for pet colour and glyph.
    var mood: PetMood {
        switch self {
        case .thinking, .runningTool: return .working
        case .waitingForApproval, .question, .waitingForInput: return .needsYou
        case .compacting: return .compacting
        case .ended: return .ended
        case .idle: return .done
        }
    }

    var isActive: Bool { self == .thinking || self == .runningTool || self == .compacting }
    var needsAttention: Bool { self == .waitingForApproval || self == .question }
}

enum PetMood: Equatable {
    case working, needsYou, done, compacting, ended
    var color: Color {
        switch self {
        case .working: return Theme.work
        case .needsYou: return Theme.alert
        case .done: return Theme.idle
        case .compacting: return Theme.explore
        case .ended: return Theme.ended
        }
    }
    var bright: Color {
        switch self {
        case .working: return Theme.workBright
        case .needsYou: return Theme.alertBright
        case .done: return Theme.idleBright
        case .compacting: return Theme.explore
        case .ended: return Theme.ended
        }
    }
}

struct TaskItem: Identifiable, Equatable {
    enum State: String { case pending, inProgress = "in_progress", completed }
    let id: String
    var content: String
    var state: State
}

struct TerminalInfo: Equatable {
    var termProgram: String?
    var bundleId: String?
    var tty: String?
    var itermSessionId: String?
    var termSessionId: String?
    var tmuxPane: String?
    var tmuxSocket: String?      // first field of $TMUX
    var kittyWindowId: String?
    var kittyListenOn: String?
    var weztermPane: String?

    var displayName: String {
        if let b = bundleId, let name = TerminalInfo.bundleNames[b] { return name }
        switch termProgram {
        case "Apple_Terminal": return "Terminal"
        case "iTerm.app": return "iTerm"
        case "ghostty": return "Ghostty"
        case "WarpTerminal": return "Warp"
        case "WezTerm": return "WezTerm"
        case "vscode": return "VS Code"
        case "kitty": return "Kitty"
        case "tmux": return "tmux"
        case let p?: return p
        default: return "Terminal"
        }
    }

    static let bundleNames: [String: String] = [
        "com.apple.Terminal": "Terminal", "com.googlecode.iterm2": "iTerm", "com.mitchellh.ghostty": "Ghostty",
        "dev.warp.Warp-Stable": "Warp", "com.github.wez.wezterm": "WezTerm", "net.kovidgoyal.kitty": "Kitty",
        "com.microsoft.VSCode": "VS Code", "com.todesktop.230313mzl4w4u92": "Cursor", "io.alacritty": "Alacritty",
        "com.exafunction.windsurf": "Windsurf", "dev.zed.Zed": "Zed",
    ]
}

struct AgentSession: Identifiable, Equatable {
    let id: String
    var source: String
    var cwd: String
    var status: SessionStatus = .idle
    var title: String?
    var firstPrompt: String?
    var lastPrompt: String?
    var lastAssistantMessage: String?
    var activityVerb: String?
    var activityDetail: String?
    var model: String?
    var terminal = TerminalInfo()
    var agentPid: Int32 = 0
    var startedAt = Date()
    var lastActivity = Date()
    var completedAt: Date?
    var unreadCompletion = false
    var runningSubagents = 0
    var tasks: [TaskItem] = []
    var transcriptPath: String?
    var errored = false
    /// How full the context window is; nil until the transcript has a usage record.
    var context: ContextUsage?

    var projectName: String {
        let name = (cwd as NSString).lastPathComponent
        return name.isEmpty ? "~" : name
    }

    var agentName: String {
        switch source {
        case "claude": return "Claude"
        case "codex": return "Codex"
        case "gemini": return "Gemini"
        case "cursor": return "Cursor"
        case "opencode": return "OpenCode"
        default: return source.split(separator: "-").map { $0.capitalized }.joined(separator: "-")
        }
    }

    /// "project · task" headline used on cards.
    func headline(showProject: Bool) -> String {
        let task = title ?? firstPrompt.map(AgentSession.summarize) ?? nil
        switch (showProject, task) {
        case (true, let t?): return "\(projectName) · \(t)"
        case (_, let t?): return t
        default: return projectName
        }
    }

    static func summarize(_ prompt: String) -> String {
        let firstLine = prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? prompt
        let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 60 ? String(trimmed.prefix(57)) + "…" : trimmed
    }

    /// Sort key: attention first, then active, then unread completions, then recency.
    var priority: Int {
        if status.needsAttention { return 0 }
        if status.isActive { return 1 }
        if unreadCompletion { return 2 }
        if status == .waitingForInput { return 3 }
        return 4
    }
}

struct QuestionOption: Equatable { var label: String; var description: String? }
struct QuestionSpec: Equatable {
    var question: String
    var header: String?
    var options: [QuestionOption]
    var multiSelect: Bool
}

enum InteractionKind: Equatable {
    case permission(toolName: String, input: JSONValue)
    case question([QuestionSpec], input: JSONValue)
    case plan(markdown: String, input: JSONValue)
    /// A read-only reminder from a Notification hook; nothing to answer from the island.
    case reminder(message: String)
}

struct PendingInteraction: Identifiable, Equatable {
    let id = UUID()
    let sessionId: String
    let kind: InteractionKind
    let createdAt = Date()
    var permissionSuggestions: JSONValue?

    static func == (a: PendingInteraction, b: PendingInteraction) -> Bool { a.id == b.id }
    var isBlocking: Bool { if case .reminder = kind { return false }; return true }
}

/// Decision the user made for a pending interaction.
enum InteractionDecision {
    case allow(updatedInput: JSONValue? = nil, permissions: JSONValue? = nil)
    case deny(message: String)
    /// Leave it to the agent's own terminal UI.
    case passThrough
}
