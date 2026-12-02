import EventKit
import Foundation

/// Writes To Do lists and tasks into Apple Reminders.
/// Remembers what it already copied, so running it again only brings over new tasks.
@MainActor
final class RemindersWriter: ObservableObject {
    let store = EKEventStore()
    @Published private(set) var hasAccess = EKEventStore.authorizationStatus(for: .reminder) == .fullAccess

    /// Re-read the permission (it can change in Settings while the app is open).
    func refreshAccess() { hasAccess = EKEventStore.authorizationStatus(for: .reminder) == .fullAccess }

    private let defaults = UserDefaults.standard
    private static let listMapKey = "listMap"        // To Do list id → Reminders list id
    private static let copiedKey = "copiedTaskIDs"    // To Do task ids already copied

    func requestAccess() async -> Bool {
        hasAccess = (try? await store.requestFullAccessToReminders()) ?? false
        return hasAccess
    }

    var copiedIDs: Set<String> { Set(defaults.stringArray(forKey: Self.copiedKey) ?? []) }

    /// Tasks from this list that haven't been copied yet.
    func newTasks(_ tasks: [TodoTask], includeCompleted: Bool) -> [TodoTask] {
        let done = copiedIDs
        return tasks.filter { !done.contains($0.id) && (includeCompleted || !$0.isCompleted) }
    }

    /// Copies tasks into a Reminders list named after the To Do list. Returns how many were added.
    func copy(_ tasks: [TodoTask], from list: TodoList, progress: (Int) -> Void) async throws -> Int {
        let calendar = try reminderList(for: list)
        var done = copiedIDs
        var pending: [String] = []
        var added = 0
        do {
            for task in tasks where !done.contains(task.id) {
                try store.save(makeReminder(task, in: calendar), commit: false)
                pending.append(task.id)
                if pending.count == 25 {
                    try store.commit()
                    done.formUnion(pending); added += pending.count; pending = []
                    defaults.set(Array(done), forKey: Self.copiedKey)
                    progress(added)
                    await Task.yield()   // let the screen update
                }
            }
            try store.commit()
            done.formUnion(pending); added += pending.count
            defaults.set(Array(done), forKey: Self.copiedKey)
            progress(added)
            return added
        } catch {
            store.reset()   // drop uncommitted reminders so a retry can't duplicate them
            throw error
        }
    }

    /// Forget what was copied (so everything can be copied again).
    func forgetHistory() {
        defaults.removeObject(forKey: Self.copiedKey)
        defaults.removeObject(forKey: Self.listMapKey)
    }

    // MARK: - Lists

    private func reminderList(for list: TodoList) throws -> EKCalendar {
        var map = defaults.dictionary(forKey: Self.listMapKey) as? [String: String] ?? [:]
        if let id = map[list.id], let existing = store.calendar(withIdentifier: id) { return existing }

        guard let source = store.defaultCalendarForNewReminders()?.source
                ?? store.sources.first(where: { $0.sourceType == .calDAV || $0.sourceType == .local }) else {
            throw WriteError.noAccount
        }
        let taken = Set(store.calendars(for: .reminder).map(\.title))
        var name = list.wellknownListName == "defaultList" ? "Tasks" : list.displayName
        if taken.contains(name) { name += " (To Do)" }
        var n = 2
        let base = name
        while taken.contains(name) { name = "\(base) \(n)"; n += 1 }

        let calendar = EKCalendar(for: .reminder, eventStore: store)
        calendar.title = name
        calendar.source = source
        try store.saveCalendar(calendar, commit: true)
        map[list.id] = calendar.calendarIdentifier
        defaults.set(map, forKey: Self.listMapKey)
        return calendar
    }

    // MARK: - Tasks

    private func makeReminder(_ task: TodoTask, in calendar: EKCalendar) -> EKReminder {
        let r = EKReminder(eventStore: store)
        r.calendar = calendar
        let title = task.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        r.title = title.isEmpty ? "Untitled task" : title

        var notes = task.plainNotes
        let steps = (task.checklistItems ?? []).map { ($0.isChecked == true ? "☑ " : "☐ ") + $0.displayName }
        if !steps.isEmpty { notes += (notes.isEmpty ? "" : "\n\n") + steps.joined(separator: "\n") }
        if !notes.isEmpty { r.notes = notes }

        if task.importance == "high" { r.priority = 1 }

        // To Do due dates are whole days.
        if let due = task.dueDateTime?.day {
            r.dueDateComponents = due
            if let rule = Self.rule(task.recurrence) { r.addRecurrenceRule(rule) }
        }
        if task.isReminderOn == true, let when = task.reminderDateTime?.date {
            r.addAlarm(EKAlarm(absoluteDate: when))
        }
        if task.isCompleted { r.isCompleted = true }
        return r
    }

    private static let weekdays: [String: EKWeekday] = [
        "sunday": .sunday, "monday": .monday, "tuesday": .tuesday, "wednesday": .wednesday,
        "thursday": .thursday, "friday": .friday, "saturday": .saturday,
    ]
    private static let weekIndex: [String: Int] = ["first": 1, "second": 2, "third": 3, "fourth": 4, "last": -1]

    /// To Do repeat pattern → Reminders repeat rule (nil if it can't be expressed).
    static func rule(_ recurrence: Recurrence?) -> EKRecurrenceRule? {
        guard let p = recurrence?.pattern else { return nil }
        let interval = max(1, p.interval ?? 1)
        let days = (p.daysOfWeek ?? []).compactMap { weekdays[$0.lowercased()] }
        let week = weekIndex[(p.index ?? "first").lowercased()] ?? 1

        var end: EKRecurrenceEnd?
        if let range = recurrence?.range {
            if range.type == "numbered", let count = range.numberOfOccurrences, count > 0 {
                end = EKRecurrenceEnd(occurrenceCount: count)
            } else if range.type == "endDate", let text = range.endDate {
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.dateFormat = "yyyy-MM-dd"
                if let date = f.date(from: text) { end = EKRecurrenceEnd(end: date.addingTimeInterval(86_399)) }
            }
        }

        func make(_ freq: EKRecurrenceFrequency, weekDays: [EKRecurrenceDayOfWeek]? = nil,
                  monthDays: [NSNumber]? = nil, months: [NSNumber]? = nil) -> EKRecurrenceRule {
            EKRecurrenceRule(recurrenceWith: freq, interval: interval, daysOfTheWeek: weekDays,
                             daysOfTheMonth: monthDays, monthsOfTheYear: months, weeksOfTheYear: nil,
                             daysOfTheYear: nil, setPositions: nil, end: end)
        }

        switch p.type {
        case "daily":
            return make(.daily)
        case "weekly":
            return make(.weekly, weekDays: days.isEmpty ? nil : days.map { EKRecurrenceDayOfWeek($0) })
        case "absoluteMonthly":
            return make(.monthly, monthDays: p.dayOfMonth.map { [NSNumber(value: $0)] })
        case "relativeMonthly":
            guard !days.isEmpty else { return make(.monthly) }
            return make(.monthly, weekDays: days.map { EKRecurrenceDayOfWeek($0, weekNumber: week) })
        case "absoluteYearly":
            return make(.yearly)   // the due date already fixes the month and day
        case "relativeYearly":
            return make(.yearly, weekDays: days.isEmpty ? nil : days.map { EKRecurrenceDayOfWeek($0, weekNumber: week) },
                        months: p.month.map { [NSNumber(value: $0)] })
        default:
            return nil
        }
    }

    // MARK: - Today

    /// Unfinished reminders due today or earlier, across all lists.
    func dueToday() async -> [EKReminder] {
        let end = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: end, calendars: nil)
        let found: [EKReminder] = await withCheckedContinuation { cont in
            store.fetchReminders(matching: predicate) { cont.resume(returning: $0 ?? []) }
        }
        return found.sorted {
            let a = $0.dueDateComponents.flatMap { Calendar.current.date(from: $0) } ?? .distantPast
            let b = $1.dueDateComponents.flatMap { Calendar.current.date(from: $0) } ?? .distantPast
            return a < b
        }
    }

    func toggle(_ reminder: EKReminder) throws {
        reminder.isCompleted.toggle()
        try store.save(reminder, commit: true)
    }
}

enum WriteError: LocalizedError {
    case noAccount
    var errorDescription: String? { "There's no Reminders account on this iPhone to add lists to. Check Settings → Reminders." }
}
