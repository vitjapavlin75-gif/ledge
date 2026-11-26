import AppKit
import SwiftUI

struct TodoItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var minute: Int?          // minutes after midnight, if it has a time
    var date: Date?           // the day it's planned for (start of day); nil means today
    var eventID: String?      // the Apple Calendar event Ledge made for it
    var done = false
    var color: Int
    var created = Date()
}

/// A finished (or stopped) focus session, for the Focus tab's numbers.
struct FocusLog: Codable, Equatable {
    var title: String
    var ended: Date
    var minutes: Double
}

struct FocusSession: Codable, Equatable {
    var title: String
    var taskID: UUID?
    var duration: TimeInterval
    var startedAt = Date()
    var pausedAt: Date?
    var pausedTotal: TimeInterval = 0

    var isPaused: Bool { pausedAt != nil }
    func elapsed(at now: Date) -> TimeInterval { (pausedAt ?? now).timeIntervalSince(startedAt) - pausedTotal }
    func remaining(at now: Date) -> TimeInterval { max(0, duration - elapsed(at: now)) }
    func progress(at now: Date) -> Double { duration > 0 ? remaining(at: now) / duration : 0 }
    func ends(at now: Date) -> Date { now.addingTimeInterval(remaining(at: now)) }
}

/// Today's tasks and the focus timer. Saved to ~/Library/Application Support/Ledge/day.json.
@MainActor
final class DayStore: ObservableObject {
    @Published private(set) var tasks: [TodoItem] = []
    @Published private(set) var focus: FocusSession?
    @Published private(set) var finished: FocusSession?        // the session that just ended, for the "done" peek
    @Published private(set) var logs: [FocusLog] = []
    @Published var minutes: Int = UserDefaults.standard.object(forKey: "focusMinutes") as? Int ?? 25 {
        didSet { UserDefaults.standard.set(minutes, forKey: "focusMinutes") }
    }
    var onFinish: (() -> Void)?
    weak var calendar: CalendarStore?
    private var timer: Timer?

    static let palette: [Color] = [
        Color(red: 0.62, green: 0.48, blue: 1.0), Color(red: 1.0, green: 0.62, blue: 0.2),
        Color(red: 1.0, green: 0.35, blue: 0.38), Color(red: 0.3, green: 0.68, blue: 1.0),
        Color(red: 0.3, green: 0.85, blue: 0.55), Color(red: 1.0, green: 0.45, blue: 0.8),
    ]

    private struct Saved: Codable { var tasks: [TodoItem]; var focus: FocusSession?; var logs: [FocusLog]? }
    private let file: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Ledge", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("day.json")
    }()

    init() {
        if let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Saved.self, from: d) {
            let today = Self.today
            tasks = s.tasks.filter { !$0.done || $0.date == today }   // ticked-off tasks go away the next day
            focus = s.focus
            let cutoff = Date().addingTimeInterval(-60 * 86400)
            logs = (s.logs ?? []).filter { $0.ended > cutoff }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkFocus() }
        }
    }

    // MARK: tasks

    /// Today's tasks (unfinished ones from earlier days roll over): timed ones by time, then the rest in the order added.
    var upcoming: [TodoItem] { Self.sorted(tasks.filter { ($0.date ?? Self.today) <= Self.today }) }

    func tasks(on day: Date) -> [TodoItem] {
        day == Self.today ? upcoming : Self.sorted(tasks.filter { $0.date == day })
    }

    /// Today and the six days after it.
    var weekDays: [Date] {
        (0..<7).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: Self.today) }
    }

    /// Rough free time left today: what's left until midnight, minus half an hour per open task.
    var freeHours: Int {
        max(0, (1440 - Self.minuteNow - 30 * openCount) / 60)
    }

    private static func sorted(_ list: [TodoItem]) -> [TodoItem] {
        list.sorted { a, b in
            switch (a.minute, b.minute) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.created < b.created
            }
        }
    }
    var openCount: Int { upcoming.filter { !$0.done }.count }

    /// The next timed task that hasn't started yet, other than the one you're focusing on.
    var next: TodoItem? {
        let now = Self.minuteNow
        return upcoming.first { !$0.done && ($0.minute ?? -1) >= now && $0.id != focus?.taskID }
    }

    /// "Gym 17:30", "Call mom at 4pm" and "Pay rent @ 9:15am" all get a time;
    /// "tomorrow" or a weekday ("Gym friday 18:00") puts it on that day.
    func add(_ text: String, on day: Date? = nil) {
        var title = text.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return }
        var date = day ?? Self.today
        if let d = Self.takeDay(&title) { date = d }
        var minute: Int?
        let pattern = #"\s+(?:at\s+|@\s*)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)?$"#
        if let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
           let m = re.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) {
            func group(_ i: Int) -> String? { Range(m.range(at: i), in: title).map { String(title[$0]) } }
            let hasMinutes = group(2) != nil, ampm = group(3)?.lowercased()
            if hasMinutes || ampm != nil, var h = Int(group(1) ?? ""), let mm = Int(group(2) ?? "0"), mm < 60 {
                if ampm == "pm", h < 12 { h += 12 }
                if ampm == "am", h == 12 { h = 0 }
                if h < 24 {
                    minute = h * 60 + mm
                    title = String(title[..<title.index(title.startIndex, offsetBy: m.range.location)])
                }
            }
        }
        if let d = Self.takeDay(&title) { date = d }
        guard !title.isEmpty else { return }
        var item = TodoItem(title: title, minute: minute, date: date, color: tasks.count % Self.palette.count)
        if let minute, let cal = calendar, cal.saveTasks {
            item.eventID = cal.addEvent(title: title, day: date, minute: minute)
        }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { tasks.append(item) }
        save()
    }

    /// Strips a trailing "today", "tomorrow" or weekday name from `title` and returns that day.
    private static func takeDay(_ title: inout String) -> Date? {
        let words = title.split(separator: " ")
        guard let last = words.last?.lowercased() else { return nil }
        let cal = Calendar.current
        var found: Date?
        if last == "today" { found = today }
        else if ["tomorrow", "tmrw", "tmr"].contains(last) { found = cal.date(byAdding: .day, value: 1, to: today) }
        else {
            let names = cal.weekdaySymbols.map { $0.lowercased() }
            let short = cal.shortWeekdaySymbols.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }
            if let i = names.firstIndex(of: last) ?? short.firstIndex(of: last) {
                found = cal.nextDate(after: today.addingTimeInterval(-1), matching: DateComponents(weekday: i + 1),
                                     matchingPolicy: .nextTime)
            }
        }
        guard let found else { return nil }
        var rest = words.dropLast()
        if rest.last?.lowercased() == "on" { rest = rest.dropLast() }
        title = rest.joined(separator: " ")
        return found
    }

    func move(_ t: TodoItem, by days: Int) {
        guard let i = tasks.firstIndex(where: { $0.id == t.id }),
              let d = Calendar.current.date(byAdding: .day, value: days, to: tasks[i].date ?? Self.today) else { return }
        let old = tasks[i].date ?? Self.today, new = max(d, Self.today)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { tasks[i].date = new }
        if let id = tasks[i].eventID, let n = Calendar.current.dateComponents([.day], from: old, to: new).day, n != 0 {
            calendar?.moveEvent(id, byDays: n)
        }
        save()
    }

    func toggle(_ t: TodoItem) {
        guard let i = tasks.firstIndex(where: { $0.id == t.id }) else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
            tasks[i].done.toggle()
            if tasks[i].done, (tasks[i].date ?? Self.today) < Self.today { tasks[i].date = Self.today }
        }
        save()
        if tasks[i].done {
            if let f = focus, f.taskID == t.id { log(f, minutes: f.elapsed(at: Date()) / 60); focus = nil }
            NSSound(named: "Pop")?.play()
        }
    }

    func delete(_ t: TodoItem) {
        if let id = t.eventID { calendar?.removeEvent(id) }
        withAnimation(.easeOut(duration: 0.2)) { tasks.removeAll { $0.id == t.id } }
        save()
    }

    func clearDone() {
        withAnimation { tasks.removeAll { $0.done } }
        save()
    }

    // MARK: focus

    func startFocus(on t: TodoItem? = nil) {
        let pick = t ?? upcoming.first { !$0.done }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            finished = nil
            focus = FocusSession(title: pick?.title ?? "Focus", taskID: pick?.id, duration: TimeInterval(minutes * 60))
        }
        save()
    }

    func togglePause() {
        guard var f = focus else { return }
        if let p = f.pausedAt { f.pausedTotal += Date().timeIntervalSince(p); f.pausedAt = nil }
        else { f.pausedAt = Date() }
        withAnimation(.easeInOut(duration: 0.2)) { focus = f }
        save()
    }

    /// "Done": ends the session and ticks off its task.
    func completeFocus() {
        if let f = focus { log(f, minutes: f.elapsed(at: Date()) / 60) }
        let f = focus ?? finished
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { focus = nil; finished = nil }
        if let id = f?.taskID, let t = tasks.first(where: { $0.id == id }), !t.done { toggle(t) }
        save()
    }

    func stopFocus() {
        if let f = focus { log(f, minutes: f.elapsed(at: Date()) / 60) }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { focus = nil; finished = nil }
        save()
    }

    func extend(minutes add: Int) {
        if var f = focus ?? finished {
            if finished != nil { f = FocusSession(title: f.title, taskID: f.taskID, duration: 0) }
            f.duration += TimeInterval(add * 60)
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { focus = f; finished = nil }
            save()
        }
    }

    private func checkFocus() {
        guard let f = focus, !f.isPaused, f.remaining(at: Date()) <= 0 else { return }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { focus = nil; finished = f }
        log(f, minutes: f.duration / 60)
        save()
        NSSound(named: "Glass")?.play()
        onFinish?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            if self?.finished == f { withAnimation { self?.finished = nil } }
        }
    }

    private func log(_ f: FocusSession, minutes: Double) {
        guard minutes >= 1 else { return }
        logs.append(FocusLog(title: f.title, ended: Date(), minutes: minutes))
    }

    func focusMinutes(on day: Date) -> Double {
        logs.filter { Calendar.current.isDate($0.ended, inSameDayAs: day) }.reduce(0) { $0 + $1.minutes }
    }
    var sessionsToday: Int { logs.filter { Calendar.current.isDateInToday($0.ended) }.count }

    /// Days in a row with some focus, counting today only once you've focused today.
    var streak: Int {
        let cal = Calendar.current
        var d = focusMinutes(on: Self.today) > 0 ? Self.today : cal.date(byAdding: .day, value: -1, to: Self.today)!
        var n = 0
        while focusMinutes(on: d) > 0, n < 365 {
            n += 1
            d = cal.date(byAdding: .day, value: -1, to: d)!
        }
        return n
    }

    /// The last seven days, oldest first.
    var lastWeek: [Date] {
        (0..<7).reversed().compactMap { Calendar.current.date(byAdding: .day, value: -$0, to: Self.today) }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(Saved(tasks: tasks, focus: focus, logs: logs)) { try? d.write(to: file, options: .atomic) }
    }

    static var today: Date { Calendar.current.startOfDay(for: Date()) }

    static var minuteNow: Int {
        let c = Calendar.current.dateComponents([.hour, .minute], from: Date())
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    static func clock(minute: Int) -> String {
        var d = DateComponents(); d.hour = minute / 60; d.minute = minute % 60
        let date = Calendar.current.date(from: d) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }
}

func countdown(_ s: TimeInterval) -> String {
    let s = Int(s.rounded(.up))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

// MARK: - views

struct FocusRing: View {
    var progress: Double
    var label: String
    var size: CGFloat
    var line: CGFloat = 5
    var dim = false

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.14), lineWidth: line)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Color.white.opacity(dim ? 0.5 : 1), style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 1), value: progress)
            if !label.isEmpty {
                Text(label)
                    .font(.system(size: size * 0.34, weight: .semibold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText(countsDown: true))
            }
        }
        .frame(width: size, height: size)
    }
}

struct FocusLabel: View {
    var paused: Bool
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "scope").font(.system(size: 10, weight: .bold))
            Text(paused ? "Focus · paused" : "Focus")
            Circle().fill(paused ? Color.orange : Color.green).frame(width: 6, height: 6)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Color.white.opacity(0.6))
    }
}

struct ThinBar: View {
    var value: Double
    var color: Color = .white
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.16))
                Capsule().fill(color).frame(width: max(4, g.size.width * min(max(value, 0), 1)))
            }
        }
        .frame(height: 4)
    }
}

/// Round buttons from the peek: grey pause, blue tick.
struct RoundButton: View {
    let symbol: String
    var filled = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(Circle().fill(filled ? Color.accentBlue.opacity(hover ? 0.85 : 1) : Color.white.opacity(hover ? 0.22 : 0.14)))
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .onHover { hover = $0 }
    }
}

extension Color {
    static let accentBlue = Color(red: 0.04, green: 0.52, blue: 1.0)
}

/// Left half of the Today tab.
struct FocusCard: View {
    @ObservedObject var day: DayStore

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            VStack(alignment: .leading, spacing: 0) {
                if let f = day.focus {
                    FocusRing(progress: f.progress(at: ctx.date), label: "\(Int((f.remaining(at: ctx.date) / 60).rounded(.up)))",
                              size: 58, dim: f.isPaused)
                    Spacer(minLength: 8)
                    FocusLabel(paused: f.isPaused)
                    Text(f.title).font(.system(size: 14, weight: .semibold)).lineLimit(2).padding(.top, 2)
                    Text("\(countdown(f.remaining(at: ctx.date))) left · ends \(f.ends(at: ctx.date).formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(Color.white.opacity(0.5)).padding(.top, 2)
                    Spacer(minLength: 10)
                    HStack(spacing: 8) {
                        Button { day.togglePause() } label: {
                            Label(f.isPaused ? "Resume" : "Pause", systemImage: f.isPaused ? "play.fill" : "pause.fill")
                        }
                        .buttonStyle(PillStyle())
                        Button { day.completeFocus() } label: { Label("Done", systemImage: "checkmark") }
                            .buttonStyle(PillStyle(tint: .accentBlue))
                        Spacer(minLength: 0)
                        Button { day.stopFocus() } label: { Image(systemName: "xmark") }
                            .buttonStyle(PillStyle())
                            .help("Stop without finishing")
                    }
                } else {
                    FocusRing(progress: 1, label: "\(day.minutes)", size: 58, dim: true)
                    Spacer(minLength: 8)
                    Text(day.finished != nil ? "Session finished" : "Ready to focus")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.white.opacity(0.55))
                    Text(day.upcoming.first(where: { !$0.done })?.title ?? "Pick a task, or just start")
                        .font(.system(size: 14, weight: .semibold)).lineLimit(2).padding(.top, 2)
                    Spacer(minLength: 10)
                    HStack(spacing: 6) {
                        ForEach([15, 25, 50], id: \.self) { m in
                            Button { day.minutes = m } label: { Text("\(m)m") }
                                .buttonStyle(PillStyle(selected: day.minutes == m))
                        }
                        Spacer(minLength: 0)
                        Button { day.startFocus() } label: { Label("Start", systemImage: "play.fill") }
                            .buttonStyle(PillStyle(tint: .accentBlue))
                    }
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.07))
                    RadialGradient(colors: [Color(red: 0.45, green: 0.4, blue: 0.95).opacity(0.35), .clear],
                                   center: .topTrailing, startRadius: 0, endRadius: 170)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            )
        }
    }
}

/// Right half of the Today tab: today's calendar events and tasks in one list.
struct TaskList: View {
    @ObservedObject var day: DayStore
    @ObservedObject var cal: CalendarStore
    @ObservedObject var model: NotchModel

    var body: some View {
        let items = agenda(on: DayStore.today, day: day, cal: cal)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Next").font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(day.openCount == 0 && items.isEmpty ? "All clear"
                     : "\(day.openCount) left · \(freeHours(day: day, cal: cal)) h free")
                    .font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.5))
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 4)

            ConnectCalendarRow(cal: cal)
            if items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "checklist").font(.system(size: 20))
                    Text("Nothing else today. Type a task below and press Return.").font(.system(size: 11))
                }
                .foregroundStyle(Color.white.opacity(0.4))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        ForEach(items) { item in
                            switch item {
                            case .event(let e): EventRow(event: e, cal: cal)
                            case .task(let t): TaskRow(task: t, day: day, focused: day.focus?.taskID == t.id)
                            }
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
            }

            AddTaskField(day: day, cal: cal, model: model, target: nil)
                .padding(.top, 6)
        }
    }
}

struct TaskRow: View {
    let task: TodoItem
    @ObservedObject var day: DayStore
    let focused: Bool
    @State private var hover = false

    var body: some View {
        let color = DayStore.palette[task.color % DayStore.palette.count]
        HStack(spacing: 10) {
            Button { day.toggle(task) } label: {
                ZStack {
                    Circle().strokeBorder(color, lineWidth: 1.6)
                    if task.done {
                        Circle().fill(color)
                        Image(systemName: "checkmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(.black)
                    }
                }
                .frame(width: 15, height: 15)
                .contentShape(Circle())
            }
            .buttonStyle(PressStyle())

            Text(task.title)
                .font(.system(size: 12, weight: focused ? .semibold : .regular))
                .strikethrough(task.done)
                .foregroundStyle(Color.white.opacity(task.done ? 0.35 : 0.92))
                .lineLimit(1)
            if focused {
                Image(systemName: "scope").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.green)
            }
            Spacer(minLength: 6)
            if hover && !task.done && !focused {
                Button { day.startFocus(on: task) } label: {
                    Image(systemName: "play.circle.fill").font(.system(size: 14))
                }
                .buttonStyle(PressStyle())
                .foregroundStyle(Color.white.opacity(0.7))
                .help("Focus on this")
            }
            if let m = task.minute {
                Text(DayStore.clock(minute: m))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(task.done ? 0.3 : 0.55))
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 29)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(hover ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .contextMenu {
            Button("Focus on this") { day.startFocus(on: task) }
            Button(task.done ? "Mark as not done" : "Mark as done") { day.toggle(task) }
            Button("Move to tomorrow") { day.move(task, by: 1) }
            Divider()
            Button("Delete") { day.delete(task) }
        }
    }
}
