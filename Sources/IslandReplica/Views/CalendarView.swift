import SwiftUI

/// Calendar section: agenda on the left (grouped by day, with Join buttons for meeting links),
/// month grid on the right. Clicking a day shows that day's agenda.
struct CalendarView: View {
    @ObservedObject private var cal = CalendarService.shared
    @State private var selected = Calendar.current.startOfDay(for: Date())
    @State private var month = Date()

    var body: some View {
        Group {
            switch cal.access {
            case .granted:
                HStack(alignment: .top, spacing: 18) {
                    AgendaColumn(selected: selected, groups: agenda)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    MonthGrid(month: $month, selected: $selected, busy: cal.busyDays)
                        .frame(width: 236)
                }
            case .denied:
                CalendarPrompt(text: "Island can't read your calendars",
                               detail: "Turn on Calendar access for Island in System Settings.",
                               button: "Open Settings") { cal.openPrivacySettings() }
            case .unknown:
                CalendarPrompt(text: "See your events in the notch",
                               detail: "Island reads your calendars on this Mac only.",
                               button: "Allow Calendar Access") { cal.activate() }
            }
        }
        .frame(height: 168, alignment: .top)
        .padding(.horizontal, 6)
        .padding(.bottom, 4)
        .onAppear {
            cal.reload(month: month, focus: selected) // records what's shown, then loads once access is known
            cal.activate()
        }
        .onChange(of: month) { _, m in cal.reload(month: m) }
        .onChange(of: selected) { _, d in cal.reload(focus: d) }
    }

    /// The selected day first, then the next days that have events (up to 4 days).
    private var agenda: [(day: Date, events: [CalendarService.Event])] {
        let c = Calendar.current
        var out: [(Date, [CalendarService.Event])] = [(selected, cal.events(on: selected))]
        var d = selected
        for _ in 0..<21 where out.count < 4 {
            d = c.date(byAdding: .day, value: 1, to: d) ?? d
            let ev = cal.events(on: d)
            if !ev.isEmpty { out.append((d, ev)) }
        }
        return out.map { (day: $0.0, events: $0.1) }
    }
}

private struct AgendaColumn: View {
    let selected: Date
    let groups: [(day: Date, events: [CalendarService.Event])]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text(selected.formatted(.dateTime.weekday(.abbreviated)).uppercased()).foregroundStyle(Theme.todayRed)
                Text(selected.formatted(.dateTime.day())).foregroundStyle(.white)
                Text("W\(Calendar.current.component(.weekOfYear, from: selected))").foregroundStyle(Theme.quaternaryText)
            }
            .font(.system(size: 13, weight: .bold))
            TimelineView(.periodic(from: .now, by: 60)) { ctx in
                let now = ctx.date
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(Array(groups.enumerated()), id: \.offset) { i, g in
                                if i > 0 {
                                    Text(g.day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()).uppercased())
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(Theme.quaternaryText)
                                        .padding(.top, 4)
                                }
                                DayEvents(day: g.day, events: g.events, now: now)
                            }
                        }
                    }
                    .onAppear { scrollToNow(proxy, now: now) }
                    .onChange(of: selected) { _, _ in scrollToNow(proxy, now: now) }
                }
            }
        }
        .animation(Theme.nookContent, value: selected)
    }

    static let nowID = "now-marker"

    /// Jump to the event happening now, else the now line, so the present is in view on open.
    private func scrollToNow(_ proxy: ScrollViewProxy, now: Date) {
        guard let g = groups.first, Calendar.current.isDate(g.day, inSameDayAs: now) else { return }
        let target: String? = g.events.first { Self.timing($0, now: now) == .current }?.id
            ?? (Self.nowMarkerIndex(g.events, now: now) != nil ? Self.nowID : nil)
        guard let target else { return }
        DispatchQueue.main.async { proxy.scrollTo(target, anchor: .top) }
    }

    static func timing(_ e: CalendarService.Event, now: Date) -> EventTiming {
        if e.allDay { return .upcoming }
        if e.end <= now { return .past }
        return e.start <= now ? .current : .upcoming
    }

    /// Where the now line goes: before the first timed event that hasn't started; after the last
    /// one when everything today has started. Nil when the day has no timed events.
    static func nowMarkerIndex(_ events: [CalendarService.Event], now: Date) -> Int? {
        guard events.contains(where: { !$0.allDay }) else { return nil }
        return events.firstIndex { !$0.allDay && $0.start > now } ?? events.count
    }
}

enum EventTiming { case past, current, upcoming }

/// One day's events; on today, with timing states and the now line. Kept separate so the
/// agenda's view builder stays small enough for the type checker.
private struct DayEvents: View {
    let day: Date
    let events: [CalendarService.Event]
    let now: Date

    private struct Item: Identifiable {
        let id: String
        let event: CalendarService.Event?
    }

    /// Events in order, with a `nil` event standing for the now line.
    private var items: [Item] {
        var out = events.map { Item(id: $0.id, event: $0) }
        if Calendar.current.isDate(day, inSameDayAs: now), let i = AgendaColumn.nowMarkerIndex(events, now: now) {
            out.insert(Item(id: AgendaColumn.nowID, event: nil), at: i)
        }
        return out
    }

    var body: some View {
        if events.isEmpty {
            Text("No events").font(.system(size: 12)).foregroundStyle(Theme.quaternaryText)
                .padding(.vertical, 6)
        }
        ForEach(items) { item in row(item).id(item.id) }
    }

    @ViewBuilder private func row(_ item: Item) -> some View {
        if let e = item.event {
            let today = Calendar.current.isDate(day, inSameDayAs: now)
            EventRow(event: e, timing: today ? AgendaColumn.timing(e, now: now) : .upcoming, now: now)
        } else {
            NowMarker(now: now)
        }
    }
}

/// Red "now" line between today's events, labelled with the current time.
private struct NowMarker: View {
    let now: Date
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Theme.todayRed).frame(width: 7, height: 7)
            Text(now.formatted(.dateTime.hour().minute()))
                .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                .foregroundStyle(Theme.todayRed)
            Capsule().fill(Theme.todayRed).frame(height: 1.5)
        }
        .padding(.leading, 1)
        .padding(.vertical, 1)
    }
}

private struct EventRow: View {
    let event: CalendarService.Event
    var timing: EventTiming = .upcoming
    var now = Date()
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5).fill(event.color).frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.primaryText).lineLimit(1)
                Text(timing == .current ? nowText : timeText)
                    .font(.system(size: 10.5, weight: timing == .current ? .semibold : .regular).monospacedDigit())
                    .foregroundStyle(event.color.opacity(0.9))
            }
            Spacer(minLength: 4)
            if let url = event.joinURL {
                Button { NSWorkspace.shared.open(url) } label: {
                    Text("Join").font(.system(size: 11, weight: .bold))
                        .padding(.horizontal, 10).frame(height: 20)
                }
                .buttonStyle(NookButtonStyle(role: .solid(Color(hex: 0x34C759)), shape: .capsule))
            }
        }
        .padding(.vertical, 5)
        .padding(.leading, 6)
        .padding(.trailing, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(event.color.opacity(timing == .current ? (hover ? 0.38 : 0.3) : (hover ? 0.24 : 0.16))))
        .overlay {
            if timing == .current {
                RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(event.color.opacity(0.6), lineWidth: 1)
            }
        }
        // Finished events step back so what's now and next stands out.
        .opacity(timing == .past ? 0.45 : 1)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
        .hapticTap { CalendarService.shared.openCalendarApp() }
    }

    /// "Now · 20m left" for the event in progress.
    private var nowText: String {
        let m = max(1, Int(event.end.timeIntervalSince(now) / 60))
        return "Now · " + (m < 60 ? "\(m)m left" : "\(m / 60)h \(m % 60)m left")
    }

    private var timeText: String {
        if event.allDay { return "All day" }
        let f = Date.FormatStyle.dateTime.hour().minute()
        return "\(event.start.formatted(f)) – \(event.end.formatted(f))"
    }
}

private struct MonthGrid: View {
    @Binding var month: Date
    @Binding var selected: Date
    let busy: Set<DateComponents>
    private let c = Calendar.current

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                NookIconButton(system: "chevron.left", size: 22, iconSize: 10, tint: .white.opacity(0.7)) { shift(-1) }
                Spacer()
                Text(month.formatted(.dateTime.month(.abbreviated)).uppercased()).foregroundStyle(Theme.todayRed)
                Text(month.formatted(.dateTime.year())).foregroundStyle(Theme.quaternaryText)
                Spacer()
                NookIconButton(system: "chevron.right", size: 22, iconSize: 10, tint: .white.opacity(0.7)) { shift(1) }
            }
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(Theme.secondaryText)
            let cols = Array(repeating: GridItem(.fixed(30), spacing: 3), count: 7)
            LazyVGrid(columns: cols, spacing: 1) {
                // Symbols repeat (S, T), so key the header cells by position.
                ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, s in
                    Text(s).font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.tertiaryText).frame(height: 16)
                }
                ForEach(Array(days.enumerated()), id: \.offset) { _, d in
                    if let d { DayCell(date: d, selected: c.isDate(d, inSameDayAs: selected), busy: isBusy(d)) { pick(d) } }
                    else { Color.clear.frame(height: 20) }
                }
            }
        }
    }

    private func pick(_ d: Date) {
        withAnimation(Theme.nookContent) { selected = c.startOfDay(for: d) }
    }

    private func shift(_ n: Int) {
        withAnimation(Theme.nookContent) { month = c.date(byAdding: .month, value: n, to: month) ?? month }
    }

    private func isBusy(_ d: Date) -> Bool { busy.contains(c.dateComponents([.year, .month, .day], from: d)) }

    /// Weekday headers starting from the locale's first weekday.
    private var weekdaySymbols: [String] {
        let s = c.veryShortStandaloneWeekdaySymbols
        let first = c.firstWeekday - 1
        return Array(s[first...] + s[..<first])
    }

    /// Days of the month, padded with nils so the first lands under its weekday.
    private var days: [Date?] {
        guard let interval = c.dateInterval(of: .month, for: month),
              let count = c.range(of: .day, in: .month, for: month)?.count else { return [] }
        let lead = (c.component(.weekday, from: interval.start) - c.firstWeekday + 7) % 7
        return Array(repeating: nil, count: lead) + (0..<count).map { c.date(byAdding: .day, value: $0, to: interval.start) }
    }
}

private struct DayCell: View {
    let date: Date
    let selected: Bool
    let busy: Bool
    let action: () -> Void

    var body: some View {
        let today = Calendar.current.isDateInToday(date)
        let weekend = Calendar.current.isDateInWeekend(date)
        Button(action: action) {
            ZStack {
                if today { Circle().fill(Theme.todayRed) }
                else if selected { Circle().strokeBorder(Color.white.opacity(0.5), lineWidth: 1.2) }
                Text("\(Calendar.current.component(.day, from: date))")
                    .font(.system(size: 11.5, weight: today ? .bold : .medium).monospacedDigit())
                    .foregroundStyle(today ? .white : .white.opacity(weekend ? 0.45 : 0.85))
            }
            .frame(width: 21, height: 21)
            .overlay(alignment: .bottom) {
                if busy && !today { Circle().fill(.white.opacity(0.55)).frame(width: 3, height: 3).offset(y: 2) }
            }
            .frame(height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(NookButtonStyle(role: .plain, shape: .circle, pressScale: 0.88))
    }
}

private struct CalendarPrompt: View {
    let text: String
    let detail: String
    let button: String
    let action: () -> Void
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "calendar").font(.system(size: 24, weight: .semibold)).foregroundStyle(Theme.todayRed)
            Text(text).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
            Text(detail).font(.system(size: 12)).foregroundStyle(Theme.tertiaryText)
            NookPillButton(title: button, tint: .white, action: action).padding(.top, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
