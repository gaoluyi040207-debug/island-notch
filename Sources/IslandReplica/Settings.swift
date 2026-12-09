import Foundation
import SwiftUI

/// Which screen the island lives on. `.named` remembers one display by name across reconnects.
enum DisplayChoice: String, CaseIterable, Identifiable {
    case builtIn, main, mouse, named
    var id: String { rawValue }
    var title: String {
        switch self {
        case .builtIn: return "Built-in display (notch)"
        case .main: return "Main display (menu bar)"
        case .mouse: return "Display with the pointer"
        case .named: return "Specific display"
        }
    }
}

/// When to also post a macOS notification for approvals, questions and finished turns.
enum NotifyMode: String, CaseIterable, Identifiable {
    case off, away, always
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: return "Never"
        case .away: return "When the island isn't on my screen"
        case .always: return "Always"
        }
    }
}

enum IslandLayout: String, CaseIterable, Identifiable {
    case clean, detailed
    var id: String { rawValue }
    var title: String { self == .clean ? "Clean" : "Detailed" }
    var subtitle: String { self == .clean ? "More space for menu bar" : "Session titles & status at a glance" }
}

enum UsageValueMode: String, CaseIterable, Identifiable {
    case used, remaining
    var id: String { rawValue }
    var title: String { self == .used ? "Used" : "Remaining" }
}

enum SoundCategory: String, CaseIterable, Identifiable {
    case sessionStart, taskAcknowledge, inputRequired, taskComplete, taskError, resourceLimit, idleReminder, userSpam
    var id: String { rawValue }
    var title: String {
        switch self {
        case .sessionStart: return "Session Start"
        case .taskAcknowledge: return "Task Acknowledge"
        case .inputRequired: return "Approval Needed"
        case .taskComplete: return "Task Complete"
        case .taskError: return "Task Error"
        case .resourceLimit: return "Context Limit"
        case .idleReminder: return "Idle Reminder"
        case .userSpam: return "Spam Detection"
        }
    }
    var detail: String {
        switch self {
        case .sessionStart: return "New Claude / Codex / Gemini session"
        case .taskAcknowledge: return "You submitted a prompt"
        case .inputRequired: return "Permission or question pending"
        case .taskComplete: return "AI finished its turn"
        case .taskError: return "Turn failure or API error"
        case .resourceLimit: return "Context window almost full"
        case .idleReminder: return "AI is waiting for your input"
        case .userSpam: return "3+ prompts in 10 seconds"
        }
    }
    var section: String {
        switch self {
        case .sessionStart, .taskAcknowledge, .taskComplete, .taskError: return "Session"
        case .inputRequired, .idleReminder: return "Interactions"
        case .resourceLimit, .userSpam: return "System"
        }
    }
    var defaultEnabled: Bool { self != .taskAcknowledge && self != .userSpam }
}

/// User preferences, persisted in UserDefaults. Keys mirror the shipped app's settings screens.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard

    private func load<T>(_ key: String, _ def: T) -> T { (d.object(forKey: key) as? T) ?? def }

    // General / behaviour
    @Published var expandOnHover: Bool { didSet { d.set(expandOnHover, forKey: "expandOnHover") } }
    @Published var hoverDelay: Double { didSet { d.set(hoverDelay, forKey: "hoverDelay") } }
    @Published var autoCollapseOnLeave: Bool { didSet { d.set(autoCollapseOnLeave, forKey: "autoCollapseOnLeave") } }
    @Published var dismissOnOutsideClick: Bool { didSet { d.set(dismissOnOutsideClick, forKey: "dismissOnOutsideClick") } }
    @Published var autoHideWhenIdle: Bool { didSet { d.set(autoHideWhenIdle, forKey: "autoHideWhenIdle") } }
    @Published var hideInFullscreen: Bool { didSet { d.set(hideInFullscreen, forKey: "hideInFullscreen") } }
    @Published var disableClickToJump: Bool { didSet { d.set(disableClickToJump, forKey: "disableClickToJump") } }
    @Published var idleTimeoutMinutes: Int { didSet { d.set(idleTimeoutMinutes, forKey: "idleTimeoutMinutes") } }

    // Notifications
    @Published var autoExpandOnQuestion: Bool { didSet { d.set(autoExpandOnQuestion, forKey: "autoExpandOnQuestion") } }
    @Published var autoExpandOnTaskComplete: Bool { didSet { d.set(autoExpandOnTaskComplete, forKey: "autoExpandOnTaskComplete") } }
    @Published var smartSuppression: Bool { didSet { d.set(smartSuppression, forKey: "smartSuppression") } }
    @Published var completionDwell: Double { didSet { d.set(completionDwell, forKey: "completionDwell") } }

    // Display
    /// Notch look: Liquid Glass (native glass, macOS 26+) or Dark (Black).
    @Published var theme: AppTheme { didSet { d.set(theme.rawValue, forKey: "theme") } }
    @Published var layout: IslandLayout { didSet { d.set(layout.rawValue, forKey: "layout") } }
    @Published var panelWidth: Double { didSet { d.set(panelWidth, forKey: "panelWidth") } }
    @Published var maxPanelHeight: Double { didSet { d.set(maxPanelHeight, forKey: "maxPanelHeight") } }
    @Published var contentFontSize: Double { didSet { d.set(contentFontSize, forKey: "contentFontSize") } }
    @Published var showUsage: Bool { didSet { d.set(showUsage, forKey: "showUsage") } }
    @Published var usageValueMode: UsageValueMode { didSet { d.set(usageValueMode.rawValue, forKey: "usageValueMode") } }
    @Published var showModel: Bool { didSet { d.set(showModel, forKey: "showModel") } }
    @Published var showContextUsage: Bool { didSet { d.set(showContextUsage, forKey: "showContextUsage") } }
    @Published var showTerminalTag: Bool { didSet { d.set(showTerminalTag, forKey: "showTerminalTag") } }
    @Published var showProjectName: Bool { didSet { d.set(showProjectName, forKey: "showProjectName") } }
    @Published var showTasks: Bool { didSet { d.set(showTasks, forKey: "showTasks") } }
    @Published var showSubagents: Bool { didSet { d.set(showSubagents, forKey: "showSubagents") } }
    @Published var ideJumpOpensFolder: Bool { didSet { d.set(ideJumpOpensFolder, forKey: "ideJumpOpensFolder") } }
    @Published var showUsageCollapsed: Bool { didSet { d.set(showUsageCollapsed, forKey: "showUsageCollapsed") } }
    @Published var islandOffset: Double { didSet { d.set(islandOffset, forKey: "islandOffset") } }
    @Published var notifyMode: NotifyMode { didSet { d.set(notifyMode.rawValue, forKey: "notifyMode") } }
    @Published var displayChoice: DisplayChoice { didSet { d.set(displayChoice.rawValue, forKey: "displayChoice") } }
    @Published var preferredDisplayName: String { didSet { d.set(preferredDisplayName, forKey: "preferredDisplayName") } }
    @Published var extraConfigDirs: [String] { didSet { d.set(extraConfigDirs, forKey: "extraConfigDirs") } }
    @Published var notchWidthOverride: Double { didSet { d.set(notchWidthOverride, forKey: "notchWidthOverride") } }
    @Published var notchHeightOverride: Double { didSet { d.set(notchHeightOverride, forKey: "notchHeightOverride") } }

    // System
    /// Temperatures in °F instead of °C. Defaults to the region's usual unit.
    @Published var useFahrenheit: Bool { didSet { d.set(useFahrenheit, forKey: "useFahrenheit") } }

    // Sound
    @Published var soundEnabled: Bool { didSet { d.set(soundEnabled, forKey: "soundEnabled") } }
    @Published var soundVolume: Double { didSet { d.set(soundVolume, forKey: "soundVolume") } }
    @Published var soundCategories: [String: Bool] { didSet { d.set(soundCategories, forKey: "soundCategories") } }

    // Shortcuts
    @Published var keyboardShortcutsEnabled: Bool { didSet { d.set(keyboardShortcutsEnabled, forKey: "keyboardShortcutsEnabled") } }

    private init() {
        expandOnHover = UserDefaults.standard.object(forKey: "expandOnHover") as? Bool ?? true
        hoverDelay = UserDefaults.standard.object(forKey: "hoverDelay") as? Double ?? 0.15
        autoCollapseOnLeave = UserDefaults.standard.object(forKey: "autoCollapseOnLeave") as? Bool ?? true
        dismissOnOutsideClick = UserDefaults.standard.object(forKey: "dismissOnOutsideClick") as? Bool ?? true
        autoHideWhenIdle = UserDefaults.standard.object(forKey: "autoHideWhenIdle") as? Bool ?? false
        hideInFullscreen = UserDefaults.standard.object(forKey: "hideInFullscreen") as? Bool ?? true
        disableClickToJump = UserDefaults.standard.object(forKey: "disableClickToJump") as? Bool ?? false
        idleTimeoutMinutes = UserDefaults.standard.object(forKey: "idleTimeoutMinutes") as? Int ?? 120
        autoExpandOnQuestion = UserDefaults.standard.object(forKey: "autoExpandOnQuestion") as? Bool ?? true
        autoExpandOnTaskComplete = UserDefaults.standard.object(forKey: "autoExpandOnTaskComplete") as? Bool ?? true
        smartSuppression = UserDefaults.standard.object(forKey: "smartSuppression") as? Bool ?? true
        completionDwell = UserDefaults.standard.object(forKey: "completionDwell") as? Double ?? 6
        theme = AppTheme(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? AppTheme.defaultTheme
        layout = IslandLayout(rawValue: UserDefaults.standard.string(forKey: "layout") ?? "") ?? .clean
        panelWidth = UserDefaults.standard.object(forKey: "panelWidth") as? Double ?? 600
        maxPanelHeight = UserDefaults.standard.object(forKey: "maxPanelHeight") as? Double ?? 640
        contentFontSize = UserDefaults.standard.object(forKey: "contentFontSize") as? Double ?? 13
        showUsage = UserDefaults.standard.object(forKey: "showUsage") as? Bool ?? true
        usageValueMode = UsageValueMode(rawValue: UserDefaults.standard.string(forKey: "usageValueMode") ?? "") ?? .used
        showModel = UserDefaults.standard.object(forKey: "showModel") as? Bool ?? true
        showContextUsage = UserDefaults.standard.object(forKey: "showContextUsage") as? Bool ?? true
        showTerminalTag = UserDefaults.standard.object(forKey: "showTerminalTag") as? Bool ?? true
        showProjectName = UserDefaults.standard.object(forKey: "showProjectName") as? Bool ?? true
        showTasks = UserDefaults.standard.object(forKey: "showTasks") as? Bool ?? true
        showSubagents = UserDefaults.standard.object(forKey: "showSubagents") as? Bool ?? true
        ideJumpOpensFolder = UserDefaults.standard.object(forKey: "ideJumpOpensFolder") as? Bool ?? false
        showUsageCollapsed = UserDefaults.standard.object(forKey: "showUsageCollapsed") as? Bool ?? true
        islandOffset = UserDefaults.standard.object(forKey: "islandOffset") as? Double ?? 0
        notifyMode = NotifyMode(rawValue: UserDefaults.standard.string(forKey: "notifyMode") ?? "") ?? .away
        displayChoice = DisplayChoice(rawValue: UserDefaults.standard.string(forKey: "displayChoice") ?? "") ?? .builtIn
        preferredDisplayName = UserDefaults.standard.string(forKey: "preferredDisplayName") ?? ""
        extraConfigDirs = UserDefaults.standard.stringArray(forKey: "extraConfigDirs") ?? []
        notchWidthOverride = UserDefaults.standard.object(forKey: "notchWidthOverride") as? Double ?? 0
        notchHeightOverride = UserDefaults.standard.object(forKey: "notchHeightOverride") as? Double ?? 0
        useFahrenheit = UserDefaults.standard.object(forKey: "useFahrenheit") as? Bool ?? (Locale.current.measurementSystem == .us)
        soundEnabled = UserDefaults.standard.object(forKey: "soundEnabled") as? Bool ?? true
        soundVolume = UserDefaults.standard.object(forKey: "soundVolume") as? Double ?? 0.6
        soundCategories = UserDefaults.standard.dictionary(forKey: "soundCategories") as? [String: Bool] ?? [:]
        keyboardShortcutsEnabled = UserDefaults.standard.object(forKey: "keyboardShortcutsEnabled") as? Bool ?? true
    }

    func isSoundEnabled(_ c: SoundCategory) -> Bool { soundCategories[c.rawValue] ?? c.defaultEnabled }
    func setSound(_ c: SoundCategory, _ on: Bool) { soundCategories[c.rawValue] = on }
}
