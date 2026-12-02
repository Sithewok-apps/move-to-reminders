import Foundation

/// To Do data from Microsoft Graph (read-only).
struct TodoList: Identifiable, Hashable, Decodable {
    let id: String
    let displayName: String
    let wellknownListName: String?
}

struct DateTimeZone: Decodable, Hashable {
    let dateTime: String
    let timeZone: String

    /// Graph sends e.g. "2026-12-05T05:00:00.0000000" plus a zone name (usually "UTC").
    var date: Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        f.timeZone = TimeZone(identifier: timeZone) ?? TimeZone(identifier: "UTC")
        return f.date(from: String(dateTime.prefix(19)))
    }

    /// The calendar day of a To Do due date (To Do due dates are whole days, stored as local midnight).
    var day: DateComponents? {
        let parts = dateTime.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var c = DateComponents(year: parts[0], month: parts[1], day: parts[2])
        // If Graph ignored our time zone and sent UTC, local midnight east of UTC shows as the previous evening.
        let zone = timeZone.lowercased()
        if zone == "utc" || zone == "etc/utc", let hour = Int(dateTime.dropFirst(11).prefix(2)), hour >= 12,
           let d = Calendar(identifier: .gregorian).date(from: c),
           let next = Calendar(identifier: .gregorian).date(byAdding: .day, value: 1, to: d) {
            c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: next)
        }
        return c
    }
}

struct RecurrencePattern: Decodable, Hashable {
    let type: String
    let interval: Int?
    let month: Int?
    let dayOfMonth: Int?
    let daysOfWeek: [String]?
    let index: String?
}

struct RecurrenceRange: Decodable, Hashable {
    let type: String
    let endDate: String?
    let numberOfOccurrences: Int?
}

struct Recurrence: Decodable, Hashable {
    let pattern: RecurrencePattern
    let range: RecurrenceRange?
}

struct ItemBody: Decodable, Hashable {
    let content: String?
    let contentType: String?
}

struct ChecklistItem: Decodable, Hashable {
    let displayName: String
    let isChecked: Bool?
}

struct TodoTask: Identifiable, Hashable, Decodable {
    let id: String
    let title: String?
    let status: String?
    let importance: String?
    let isReminderOn: Bool?
    let body: ItemBody?
    let dueDateTime: DateTimeZone?
    let reminderDateTime: DateTimeZone?
    let recurrence: Recurrence?
    let checklistItems: [ChecklistItem]?

    var isCompleted: Bool { status == "completed" }

    /// The note text without HTML.
    var plainNotes: String {
        guard let content = body?.content?.trimmingCharacters(in: .whitespacesAndNewlines), !content.isEmpty else { return "" }
        guard body?.contentType?.lowercased() == "html" else { return content }
        var s = content.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "</p>", with: "\n")
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (entity, char) in [("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'")] {
            s = s.replacingOccurrences(of: entity, with: char)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum GraphError: LocalizedError {
    case http(Int, String)
    var errorDescription: String? {
        switch self {
        case .http(401, _): return "Your Microsoft sign-in expired. Please sign in again."
        case .http(let code, let message): return "Microsoft returned an error (\(code)). \(message)"
        }
    }
}

struct Graph {
    let token: (_ forceRefresh: Bool) async throws -> String
    private static let base = "https://graph.microsoft.com/v1.0"

    private struct Page<T: Decodable>: Decodable {
        let value: [T]
        let next: String?
        enum CodingKeys: String, CodingKey { case value, next = "@odata.nextLink" }
    }
    private struct ErrorReply: Decodable {
        struct Inner: Decodable { let message: String? }
        let error: Inner?
    }

    private func all<T: Decodable>(_ first: String) async throws -> [T] {
        var out: [T] = []
        var next: String? = first
        var retries = 0
        var refreshed = false
        while let url = next.flatMap(URL.init(string:)) {
            var req = URLRequest(url: url)
            req.setValue("Bearer \(try await token(refreshed))", forHTTPHeaderField: "Authorization")
            // Ask for dates in this device's time zone.
            req.setValue("outlook.timezone=\"\(TimeZone.current.identifier)\"", forHTTPHeaderField: "Prefer")
            let (data, response) = try await URLSession.shared.data(for: req)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status == 401 && !refreshed {             // token went stale: refresh once and retry
                refreshed = true
                continue
            }
            if (status == 429 || status == 503) && retries < 5 {   // throttled: wait as asked, then retry
                retries += 1
                let wait = min(30, max(1, Double(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 2))
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                continue
            }
            retries = 0
            refreshed = false
            guard (200..<300).contains(status) else {
                let message = (try? JSONDecoder().decode(ErrorReply.self, from: data))?.error?.message ?? ""
                throw GraphError.http(status, message)
            }
            let page = try JSONDecoder().decode(Page<T>.self, from: data)
            out += page.value
            next = page.next
        }
        return out
    }

    func lists() async throws -> [TodoList] {
        try await all(Self.base + "/me/todo/lists")
    }

    func tasks(in list: TodoList) async throws -> [TodoTask] {
        let id = list.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? list.id
        return try await all(Self.base + "/me/todo/lists/\(id)/tasks?$expand=checklistItems&$top=100")
    }
}
