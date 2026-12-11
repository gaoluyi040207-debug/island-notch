import AppKit
import Combine
import EventKit
import SwiftUI

/// Upcoming events from the Mac's calendars (EventKit), for the Calendar section.
final class CalendarService: ObservableObject {
    static let shared = CalendarService()

    struct Event: Identifiable, Equatable {
        let id: String
        let title: String
        let start: Date
        let end: Date
        let allDay: Bool
        let color: Color
        let joinURL: URL?
    }

    enum Access { case unknown, granted, denied }

    @Published private(set) var access: Access = .unknown
    @Published private(set) var events: [Event] = []
    /// Days of the shown month that have at least one event.
    @Published private(set) var busyDays: Set<DateComponents> = []

    private let store = EKEventStore()
    private var bag = Set<AnyCancellable>()
    private var observing = false

    private init() {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: access = .granted
        case .denied, .restricted, .writeOnly: access = .denied
        default: access = .unknown
        }
    }

    /// Asks for access the first time the Calendar section is opened, then loads.
    func activate() {
        if access == .unknown {
            store.requestFullAccessToEvents { [weak self] ok, _ in
                DispatchQueue.main.async {
                    self?.access = ok ? .granted : .denied
                    self?.reload()
                }
            }
        } else {
            reload()
        }
        guard !observing else { return }
        observing = true
        NotificationCenter.default.publisher(for: .EKEventStoreChanged, object: store)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reload() }.store(in: &bag)
    }

    /// Month the Calendar section is showing; store-change reloads keep it.
    private var shownMonth = Date()
    /// Day whose agenda is shown; always inside the loaded range.
    private var focusDay = Date()

    /// Loads events covering the shown month (plus two weeks after it) and the agenda's day (plus three weeks).
    func reload(month: Date? = nil, focus: Date? = nil) {
        if let month { shownMonth = month }
        if let focus { focusDay = focus }
        guard access == .granted else { events = []; busyDays = []; return }
        let cal = Calendar.current
        let monthStart = cal.dateInterval(of: .month, for: shownMonth)?.start ?? cal.startOfDay(for: Date())
        let day = cal.startOfDay(for: focusDay)
        let from = min(monthStart, day)
        let to = max(cal.date(byAdding: .day, value: 45, to: monthStart) ?? monthStart,
                     cal.date(byAdding: .day, value: 22, to: day) ?? day)
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        let found = store.events(matching: predicate)
            .sorted { $0.startDate < $1.startDate }
            .map { e in
                Event(id: (e.eventIdentifier ?? UUID().uuidString) + "\(e.startDate.timeIntervalSince1970)",
                      title: e.title ?? "Untitled", start: e.startDate, end: e.endDate, allDay: e.isAllDay,
                      color: Color(nsColor: e.calendar?.color ?? .systemBlue),
                      joinURL: Self.meetingURL(e))
            }
        events = found
        busyDays = Set(found.map { cal.dateComponents([.year, .month, .day], from: $0.start) })
    }

    func events(on day: Date) -> [Event] {
        let cal = Calendar.current
        return events.filter { cal.isDate($0.start, inSameDayAs: day) || ($0.start < day && $0.end > cal.startOfDay(for: day)) }
    }

    /// Meeting link from the event's URL, location or notes (Zoom, Meet, Teams, Webex…).
    private static func meetingURL(_ e: EKEvent) -> URL? {
        let hosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com", "whereby.com", "facetime.apple.com"]
        func match(_ url: URL) -> Bool {
            guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
            return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
        }
        if let u = e.url, match(u) { return u }
        let text = [e.location, e.notes].compactMap { $0 }.joined(separator: " ")
        guard !text.isEmpty, let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap(\.url).first(where: match)
    }

    func openCalendarApp() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    func openPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
    }
}
