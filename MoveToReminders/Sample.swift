import Foundation

/// Built-in sample lists, so the app can be tried (and reviewed) without a Microsoft account.
enum Sample {
    private static func day(_ offset: Int, hour: Int = 0) -> DateTimeZone {
        let date = Calendar.current.date(byAdding: .day, value: offset, to: Calendar.current.startOfDay(for: Date())) ?? Date()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        let time = String(format: "%02d:00:00.0000000", hour)
        return DateTimeZone(dateTime: f.string(from: date) + "T" + time, timeZone: TimeZone.current.identifier)
    }

    private static func task(_ id: String, _ title: String, due: Int? = nil, remindHour: Int? = nil, important: Bool = false,
                             weekly: Bool = false, note: String? = nil, steps: [String] = []) -> TodoTask {
        TodoTask(
            id: "sample-" + id,
            title: title,
            status: "notStarted",
            importance: important ? "high" : "normal",
            isReminderOn: remindHour != nil,
            body: note.map { ItemBody(content: $0, contentType: "text") },
            dueDateTime: due.map { day($0) },
            reminderDateTime: remindHour.map { day(due ?? 0, hour: $0) },
            recurrence: weekly ? Recurrence(pattern: RecurrencePattern(type: "weekly", interval: 1, month: nil, dayOfMonth: nil,
                                                                       daysOfWeek: nil, index: nil), range: nil) : nil,
            checklistItems: steps.isEmpty ? nil : steps.map { ChecklistItem(displayName: $0, isChecked: false) }
        )
    }

    static func rows() -> [ListRow] {
        [
            ListRow(list: TodoList(id: "sample-list-groceries", displayName: "Groceries (sample)", wellknownListName: nil), tasks: [
                task("g1", "Milk and eggs", due: 0),
                task("g2", "Coffee beans", important: true),
                task("g3", "Fruit for the week", due: 1, weekly: true),
                task("g4", "Birthday cake", due: 3, note: "Chocolate, serves 8"),
            ]),
            ListRow(list: TodoList(id: "sample-list-home", displayName: "Home projects (sample)", wellknownListName: nil), tasks: [
                task("h1", "Call the plumber", due: 0, remindHour: 17, important: true),
                task("h2", "Plan the weekend trip", due: 4, note: "Check the weather first", steps: ["Book the train", "Reserve the cabin", "Pack"]),
                task("h3", "Water the plants", due: 2, weekly: true),
            ]),
        ]
    }
}
