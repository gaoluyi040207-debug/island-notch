import SwiftUI

/// Sections of the open notch, in NotchNook's top-bar order. Agents is the Vibe Island feature;
/// System and Clipboard come last so the older sections keep their ⌃⌥ number shortcuts.
enum NookTab: String, CaseIterable, Identifiable {
    case nook, music, calendar, tray, agents, system, clipboard, windows

    var id: String { rawValue }

    var title: String {
        switch self {
        case .nook: return "Nook"
        case .music: return "Music"
        case .calendar: return "Calendar"
        case .tray: return "Tray"
        case .agents: return "Agents"
        case .system: return "System"
        case .clipboard: return "Clipboard"
        case .windows: return "Windows"
        }
    }

    var icon: String {
        switch self {
        case .nook: return "square.grid.2x2.fill"
        case .music: return "play.fill"
        case .calendar: return "calendar"
        case .tray: return "tray.fill"
        case .agents: return "sparkles"
        case .system: return "gauge.with.dots.needle.67percent"
        case .clipboard: return "doc.on.clipboard"
        case .windows: return "square.split.2x2"
        }
    }

    /// Fixed panel width for the section; nil uses the Agents width from Settings.
    var width: CGFloat? {
        switch self {
        case .nook: return 780
        case .music: return 430
        case .calendar: return 580
        case .tray: return 560
        case .agents: return nil
        case .system: return 760
        case .clipboard: return 680
        case .windows: return 720
        }
    }
}
