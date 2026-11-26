import AppKit
import SwiftUI

// MARK: - Week tab: today and the next six days

struct WeekView: View {
    @ObservedObject var day: DayStore
    @ObservedObject var cal: CalendarStore
    @ObservedObject var model: NotchModel
    @State private var selected = DayStore.today

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                ForEach(day.weekDays, id: \.self) { d in
                    DayColumn(date: d, items: agenda(on: d, day: day, cal: cal), day: day, cal: cal, selected: d == selected) {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { selected = d }
                        model.focusAddField += 1
                    }
                    .onTapGesture { withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { selected = d } }
                }
            }
            HStack(spacing: 8) {
                AddTaskField(day: day, cal: cal, model: model, target: selected)
                if cal.enabled, !cal.hasAccess {
                    Button(cal.needsAsk ? "Connect Calendar" : "Calendar access…") { cal.requestAccess() }
                        .buttonStyle(PillStyle(tint: .accentBlue))
                }
            }
        }
    }
}

/// The "Add a task" line. `target` nil means today (or whatever day you type, e.g. "Gym friday 18:00").
struct AddTaskField: View {
    @ObservedObject var day: DayStore
    @ObservedObject var cal: CalendarStore
    @ObservedObject var model: NotchModel
    let target: Date?
    @State private var draft = ""
    @FocusState private var typing: Bool

    private var dayName: String {
        guard let target, target != DayStore.today else { return "today" }
        return target == Calendar.current.date(byAdding: .day, value: 1, to: DayStore.today) ? "tomorrow"
            : target.formatted(.dateTime.weekday(.wide))
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "plus.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(Color.white.opacity(typing ? 0.9 : 0.4))
                .onTapGesture { typing = true }
            TextField("Add a task", text: $draft,
                      prompt: Text("Add a task for \(dayName), e.g. Gym 17:30").foregroundStyle(Color.white.opacity(0.4)))
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($typing)
                .onSubmit(submit)
            if !draft.trimmingCharacters(in: .whitespaces).isEmpty {
                Button("Add", action: submit).buttonStyle(PillStyle(tint: .accentBlue))
            }
            if cal.hasAccess {
                Button { cal.saveTasks.toggle() } label: {
                    Image(systemName: cal.saveTasks ? "calendar.badge.checkmark" : "calendar")
                }
                .buttonStyle(PillStyle(selected: cal.saveTasks))
                .help(cal.saveTasks ? "Tasks with a time also go into Apple Calendar. Click to stop."
                                    : "Click to also put tasks with a time into Apple Calendar")
            }
            if model.hotKeyOK && !typing && draft.isEmpty {
                Text("⌥ Space")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.08)))
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(typing ? 0.08 : 0.04)))
        .onChange(of: model.focusAddField) { typing = true }
    }

    private func submit() {
        day.add(draft, on: target)
        draft = ""
        typing = true
    }
}

struct DayColumn: View {
    let date: Date
    let items: [AgendaItem]
    @ObservedObject var day: DayStore
    @ObservedObject var cal: CalendarStore
    let selected: Bool
    let onAdd: () -> Void
    @State private var hover = false

    private var isToday: Bool { date == DayStore.today }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(isToday ? "Today" : date.formatted(.dateTime.weekday(.abbreviated)))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(isToday ? 0.95 : 0.55))
                Spacer(minLength: 0)
                if hover || selected {
                    Button(action: onAdd) { Image(systemName: "plus").font(.system(size: 9, weight: .bold)) }
                        .buttonStyle(PressStyle())
                        .foregroundStyle(Color.white.opacity(0.7))
                        .help("Add a task to this day")
                }
                Text(date.formatted(.dateTime.day()))
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundStyle(isToday ? Color.white : Color.white.opacity(0.75))
                    .frame(minWidth: 20, minHeight: 20)
                    .background(Circle().fill(isToday ? Color.accentBlue : .clear))
            }
            ForEach(items.prefix(5)) { item in
                switch item {
                case .task(let t): taskLine(t)
                case .event(let e): eventLine(e)
                }
            }
            if items.count > 5 {
                Text("+\(items.count - 5) more").font(.system(size: 9, weight: .medium)).foregroundStyle(Color.white.opacity(0.45))
            }
            if items.isEmpty {
                Text("Free").font(.system(size: 10)).foregroundStyle(Color.white.opacity(0.3))
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(selected ? 0.12 : 0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(selected ? 0.25 : 0), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }

    private func taskLine(_ t: TodoItem) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(DayStore.palette[t.color % DayStore.palette.count].opacity(t.done ? 0.35 : 1))
                .frame(width: 6, height: 6)
            Text(t.title)
                .font(.system(size: 10))
                .strikethrough(t.done)
                .foregroundStyle(Color.white.opacity(t.done ? 0.35 : 0.85))
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { day.toggle(t) }
        .contextMenu {
            Button(t.done ? "Mark as not done" : "Mark as done") { day.toggle(t) }
            Button("Move to the next day") { day.move(t, by: 1) }
            if !isToday { Button("Move to the day before") { day.move(t, by: -1) } }
            Divider()
            Button("Delete") { day.delete(t) }
        }
        .help(t.minute.map { "\(DayStore.clock(minute: $0)) · double-click to tick off" } ?? "Double-click to tick off")
    }

    private func eventLine(_ e: CalEvent) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 1.5).fill(e.color).frame(width: 3, height: 11)
                .padding(.horizontal, 1.5)
            Text(e.title)
                .font(.system(size: 10))
                .foregroundStyle(Color.white.opacity(0.75))
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { cal.open(e) }
        .contextMenu { Button("Open in Calendar") { cal.open(e) } }
        .help("\(e.timeText) · \(e.calendar) · double-click to open in Calendar")
    }
}

// MARK: - Focus tab: the timer plus how you've been doing

struct FocusTab: View {
    @ObservedObject var day: DayStore

    var body: some View {
        HStack(spacing: 14) {
            FocusCard(day: day).frame(width: 250)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Stat(title: "Today", value: minutesText(day.focusMinutes(on: DayStore.today)))
                    Stat(title: "Sessions", value: "\(day.sessionsToday)")
                    Stat(title: "Streak", value: day.streak == 1 ? "1 day" : "\(day.streak) days")
                }
                WeekBars(day: day)
                if let last = day.logs.last {
                    HStack(spacing: 6) {
                        Image(systemName: "clock.arrow.circlepath").font(.system(size: 10))
                        Text("Last: \(last.title) · \(minutesText(last.minutes)) · \(last.ended.formatted(date: .omitted, time: .shortened))")
                            .lineLimit(1)
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.45))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

func minutesText(_ m: Double) -> String {
    let m = Int(m.rounded())
    return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
}

struct Stat: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(Color.white.opacity(0.5))
            Text(value).font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit())
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06)))
    }
}

/// Minutes focused on each of the last seven days.
struct WeekBars: View {
    @ObservedObject var day: DayStore

    var body: some View {
        let days = day.lastWeek
        let values = days.map { day.focusMinutes(on: $0) }
        let top = max(values.max() ?? 0, 30)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Last 7 days").font(.system(size: 11, weight: .semibold))
                Spacer()
                Text(minutesText(values.reduce(0, +)) + " total").font(.system(size: 10)).foregroundStyle(Color.white.opacity(0.5))
            }
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(Array(days.enumerated()), id: \.offset) { i, d in
                    let isToday = d == DayStore.today
                    VStack(spacing: 4) {
                        GeometryReader { g in
                            VStack {
                                Spacer(minLength: 0)
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(isToday ? Color.accentBlue : Color.white.opacity(0.35))
                                    .frame(height: max(3, g.size.height * values[i] / top))
                            }
                        }
                        Text(d.formatted(.dateTime.weekday(.narrow)))
                            .font(.system(size: 9, weight: isToday ? .bold : .medium))
                            .foregroundStyle(Color.white.opacity(isToday ? 0.9 : 0.45))
                    }
                    .help("\(d.formatted(.dateTime.weekday(.wide))): \(minutesText(values[i]))")
                }
            }
            .frame(maxHeight: .infinity)
        }
    }
}
