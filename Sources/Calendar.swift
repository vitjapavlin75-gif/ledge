import AppKit
import SwiftUI
import EventKit

struct CalEvent: Identifiable, Equatable {
    let id: String            // unique per occurrence
    let eventID: String
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
    let color: Color
    let calendar: String

    var startMinute: Int {
        let c = Calendar.current.dateComponents([.hour, .minute], from: start)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }
    var timeText: String { allDay ? "All day" : start.formatted(date: .omitted, time: .shortened) }
}

/// Your Apple Calendar events for today and the coming week, read with EventKit.
@MainActor
final class CalendarStore: ObservableObject {
    let store = EKEventStore()
    @Published private(set) var status = EKEventStore.authorizationStatus(for: .event)
    @Published private(set) var events: [CalEvent] = []
    @Published var enabled = UserDefaults.standard.object(forKey: "calendarOn") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: "calendarOn"); if enabled { start() } else { events = [] } }
    }
    /// Tasks you add with a time also go into Apple Calendar.
    @Published var saveTasks = UserDefaults.standard.object(forKey: "calendarSaveTasks") as? Bool ?? false {
        didSet { UserDefaults.standard.set(saveTasks, forKey: "calendarSaveTasks") }
    }
    private var observing = false

    var hasAccess: Bool { status == .fullAccess }
    var needsAsk: Bool { status == .notDetermined }

    func start() {
        status = EKEventStore.authorizationStatus(for: .event)
        if !observing {
            observing = true
            NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reload() }
            }
            NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reload() }
            }
        }
        if enabled, needsAsk { requestAccess() } else { reload() }
    }

    /// Asks macOS for access the first time; after a "Don't Allow" it can only be changed in System Settings.
    func requestAccess() {
        guard needsAsk else { openSettings(); return }
        NSApp.activate(ignoringOtherApps: true)   // so the permission prompt comes to the front
        store.requestFullAccessToEvents { _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.status = EKEventStore.authorizationStatus(for: .event)
                    self.store.reset()
                    self.reload()
                }
            }
        }
    }

    func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    func reload() {
        status = EKEventStore.authorizationStatus(for: .event)
        guard enabled, hasAccess else { if !events.isEmpty { events = [] }; return }
        let from = DayStore.today
        guard let to = Calendar.current.date(byAdding: .day, value: 8, to: from) else { return }
        let found = store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil))
        let list = found.compactMap { e -> CalEvent? in
            guard let id = e.eventIdentifier, e.status != .canceled else { return nil }
            return CalEvent(id: "\(id)|\(e.startDate.timeIntervalSince1970)", eventID: id,
                            title: e.title?.isEmpty == false ? e.title! : "Untitled event",
                            start: e.startDate, end: e.endDate, allDay: e.isAllDay,
                            color: Color(cgColor: e.calendar.cgColor), calendar: e.calendar.title)
        }
        .sorted { ($0.allDay ? 0 : 1, $0.start) < ($1.allDay ? 0 : 1, $1.start) }
        if list != events { withAnimation(.easeOut(duration: 0.2)) { events = list } }
    }

    func events(on day: Date) -> [CalEvent] {
        guard let next = Calendar.current.date(byAdding: .day, value: 1, to: day) else { return [] }
        return events.filter { $0.start < next && $0.end > day }
    }

    /// Today's events that haven't finished yet.
    var remainingToday: [CalEvent] {
        let now = Date()
        return events(on: DayStore.today).filter { $0.allDay || $0.end > now }
    }

    /// Puts a 30-minute event in your default calendar. Returns its id.
    func addEvent(title: String, day: Date, minute: Int) -> String? {
        guard enabled, hasAccess, let cal = store.defaultCalendarForNewEvents,
              let start = Calendar.current.date(byAdding: .minute, value: minute, to: day) else { return nil }
        let e = EKEvent(eventStore: store)
        e.title = title
        e.startDate = start
        e.endDate = start.addingTimeInterval(30 * 60)
        e.calendar = cal
        do { try store.save(e, span: .thisEvent); return e.eventIdentifier } catch { return nil }
    }

    func moveEvent(_ id: String, byDays days: Int) {
        guard hasAccess, let e = store.event(withIdentifier: id),
              let s = Calendar.current.date(byAdding: .day, value: days, to: e.startDate),
              let en = Calendar.current.date(byAdding: .day, value: days, to: e.endDate) else { return }
        e.startDate = s; e.endDate = en
        try? store.save(e, span: .thisEvent)
    }

    func removeEvent(_ id: String) {
        guard hasAccess, let e = store.event(withIdentifier: id) else { return }
        try? store.remove(e, span: .thisEvent)
    }

    /// Opens the event in the Calendar app.
    func open(_ e: CalEvent) {
        let id = e.eventID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? e.eventID
        if let url = URL(string: "ical://ekevent/\(id)?method=show&options=more"), NSWorkspace.shared.open(url) { return }
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
            NSWorkspace.shared.openApplication(at: app, configuration: .init()) { _, _ in }
        }
    }
}

// MARK: - one list of events and tasks

enum AgendaItem: Identifiable {
    case event(CalEvent)
    case task(TodoItem)

    var id: String {
        switch self {
        case .event(let e): "e:" + e.id
        case .task(let t): "t:" + t.id.uuidString
        }
    }

    /// All-day events first, then everything with a time, then tasks without one.
    fileprivate var sortKey: (Int, Int, Double) {
        switch self {
        case .event(let e): e.allDay ? (0, 0, e.start.timeIntervalSince1970) : (1, e.startMinute, 0)
        case .task(let t): t.minute.map { (1, $0, t.created.timeIntervalSince1970) } ?? (2, 0, t.created.timeIntervalSince1970)
        }
    }
}

@MainActor
func agenda(on date: Date, day: DayStore, cal: CalendarStore) -> [AgendaItem] {
    let tasks = day.tasks(on: date)
    let linked = Set(tasks.compactMap(\.eventID))           // events Ledge made for a task show as the task
    let events = (date == DayStore.today ? cal.remainingToday : cal.events(on: date)).filter { !linked.contains($0.eventID) }
    return (events.map(AgendaItem.event) + tasks.map(AgendaItem.task)).sorted { $0.sortKey < $1.sortKey }
}

/// Rough free time left today: until midnight, minus your remaining events and half an hour per open task.
@MainActor
func freeHours(day: DayStore, cal: CalendarStore) -> Int {
    let now = Date()
    let busy = cal.remainingToday.filter { !$0.allDay }
        .reduce(0.0) { $0 + $1.end.timeIntervalSince(max($1.start, now)) / 60 }
    return max(0, (1440 - DayStore.minuteNow - 30 * day.openCount - Int(busy)) / 60)
}

/// What's coming up next today, task or event (not the one you're focusing on).
@MainActor
func nextUp(day: DayStore, cal: CalendarStore) -> (title: String, time: String)? {
    let now = DayStore.minuteNow
    for item in agenda(on: DayStore.today, day: day, cal: cal) {
        switch item {
        case .event(let e) where !e.allDay && e.start > Date():
            return (e.title, e.timeText)
        case .task(let t) where !t.done && t.id != day.focus?.taskID && (t.minute ?? -1) >= now:
            return (t.title, DayStore.clock(minute: t.minute!))
        default: continue
        }
    }
    return nil
}

// MARK: - views

struct EventRow: View {
    let event: CalEvent
    @ObservedObject var cal: CalendarStore
    @State private var hover = false

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(event.color).frame(width: 4, height: 17)
                .padding(.horizontal, 5.5)
            Text(event.title)
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.92))
                .lineLimit(1)
            Image(systemName: "calendar").font(.system(size: 9)).foregroundStyle(Color.white.opacity(0.35))
            Spacer(minLength: 6)
            Text(event.allDay ? "All day" : "\(event.timeText)–\(event.end.formatted(date: .omitted, time: .shortened))")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.55))
        }
        .padding(.horizontal, 6)
        .frame(height: 29)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(hover ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { cal.open(event) }
        .help("\(event.calendar) · double-click to open in Calendar")
        .contextMenu { Button("Open in Calendar") { cal.open(event) } }
    }
}

/// Shown in the lists when Calendar isn't connected yet.
struct ConnectCalendarRow: View {
    @ObservedObject var cal: CalendarStore

    var body: some View {
        if cal.enabled && !cal.hasAccess {
            HStack(spacing: 8) {
                Image(systemName: "calendar.badge.exclamationmark").foregroundStyle(Color(red: 1, green: 0.36, blue: 0.33))
                Text(cal.needsAsk ? "See your Apple Calendar events here" : "Ledge can't read your calendar")
                    .font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.65)).lineLimit(1)
                Spacer(minLength: 4)
                Button(cal.needsAsk ? "Connect" : "Open Settings") { cal.requestAccess() }
                    .buttonStyle(PillStyle(tint: .accentBlue))
            }
            .padding(.horizontal, 6)
            .frame(height: 29)
        }
    }
}
