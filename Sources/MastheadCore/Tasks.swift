import Foundation

/// A task in the notch. Kept in an Apple Reminders list (a test copy keeps them in a file).
public struct TaskItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var notes: String?
    public var due: Date?
    /// False for a day without a time ("tomorrow"): it shows on that day but never pops up.
    public var hasTime: Bool
    public var done: Bool

    public init(id: String = UUID().uuidString, title: String, notes: String? = nil, due: Date? = nil, hasTime: Bool = false, done: Bool = false) {
        self.id = id
        self.title = title
        self.notes = notes
        self.due = due
        self.hasTime = hasTime
        self.done = done
    }
}

/// "review PR tomorrow 5pm" → title "review PR", due tomorrow at 17:00.
public struct ParsedTask: Equatable, Sendable {
    public let title: String
    public let due: Date?
    public let hasTime: Bool
    /// The words that were read as the date, e.g. "tomorrow 5pm", for the preview under the field.
    public let dateText: String?
}

public enum TaskParser {
    private static let timeWords = try! NSRegularExpression(
        pattern: #"(\d{1,2}(:\d{2})?\s*(am|pm|a\.m\.|p\.m\.))|(\b\d{1,2}:\d{2}\b)|\b(noon|midnight|tonight|morning|afternoon|evening)\b|\bin \d+\s*(min|mins|minute|minutes|hour|hours|hr|hrs)\b"#,
        options: [.caseInsensitive])
    private static let dayWords = try! NSRegularExpression(
        pattern: #"\b(today|tonight|tomorrow|mon|tue|wed|thu|fri|sat|sun|monday|tuesday|wednesday|thursday|friday|saturday|sunday|next|jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec|\d{1,2}/\d{1,2}|\d{4}-\d{2}-\d{2})\b"#,
        options: [.caseInsensitive])
    /// "9:00" or "17:30" with no am or pm after it.
    private static let bareTime = try! NSRegularExpression(pattern: #"(?<![\d:])(\d{1,2}):(\d{2})(?![\d:])(?!\s*(?:am|pm|a\.m\.|p\.m\.))"#, options: [.caseInsensitive])
    /// "in 20 minutes", "in 2 hours": counted from now, not a clock time.
    private static let relativeTime = try! NSRegularExpression(pattern: #"\bin \d+\s*(min|mins|minute|minutes|hour|hours|hr|hrs)\b"#, options: [.caseInsensitive])
    /// Small words left hanging once the date is taken out: "call mom at" → "call mom".
    private static let danglers: Set<String> = ["at", "on", "by", "due", "for", "@", "-", "–", ","]

    /// Reads a date in plain words anywhere in the text and takes it out of the title. A bare time that has already
    /// passed today means tomorrow.
    public static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> ParsedTask {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let whole = NSRange(trimmed.startIndex..., in: trimmed)
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
              let match = detector.matches(in: trimmed, options: [], range: whole).last,
              let date = match.date, let range = Range(match.range, in: trimmed) else {
            return ParsedTask(title: trimmed, due: nil, hasTime: false, dateText: nil)
        }
        let words = String(trimmed[range])
        let wordsRange = NSRange(words.startIndex..., in: words)
        let hasTime = timeWords.firstMatch(in: words, range: wordsRange) != nil
        let hasDay = dayWords.firstMatch(in: words, range: wordsRange) != nil
        var due = date
        if hasTime {
            // A bare "9:00" is read on the 24-hour clock, as the notch shows times. macOS would guess morning or
            // evening from the time of day, so the same words meant different things before and after nine.
            var hour = calendar.component(.hour, from: date), minute = calendar.component(.minute, from: date)
            if let bare = bareTime.firstMatch(in: words, range: wordsRange),
               let h = Int((words as NSString).substring(with: bare.range(at: 1))), let m = Int((words as NSString).substring(with: bare.range(at: 2))), h < 24, m < 60 {
                hour = h
                minute = m
            }
            let relative = relativeTime.firstMatch(in: words, range: wordsRange) != nil
            if hasDay {
                due = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: date) ?? date
            } else if !relative, let today = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now) {
                // Only a time: that time today, or tomorrow once it has passed.
                due = today < now ? calendar.date(byAdding: .day, value: 1, to: today) ?? today : today
            }
        } else {
            due = calendar.startOfDay(for: date)
        }
        var title = (trimmed[..<range.lowerBound] + " " + trimmed[range.upperBound...])
            .split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        while let last = title.last, danglers.contains(last.lowercased()) { title.removeLast() }
        while let first = title.first, danglers.contains(first.lowercased()) { title.removeFirst() }
        let cleaned = title.joined(separator: " ")
        return ParsedTask(title: cleaned.isEmpty ? trimmed : cleaned, due: due, hasTime: hasTime, dateText: words)
    }
}

/// Which tasks show, in what order, and which are due to pop up.
public enum TaskSchedule {
    public enum Group: Int, Comparable, Sendable {
        case overdue, today, noDate, later

        public static func < (lhs: Group, rhs: Group) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public static func group(_ task: TaskItem, now: Date = Date(), calendar: Calendar = .current) -> Group {
        guard let due = task.due else { return .noDate }
        if task.hasTime ? due < now : calendar.startOfDay(for: due) < calendar.startOfDay(for: now) { return .overdue }
        return calendar.isDate(due, inSameDayAs: now) ? .today : .later
    }

    /// Open tasks: overdue, then today by time, then those without a date, then later ones by date.
    public static func ordered(_ tasks: [TaskItem], now: Date = Date(), calendar: Calendar = .current) -> [TaskItem] {
        tasks.filter { !$0.done }.sorted { a, b in
            let ga = group(a, now: now, calendar: calendar), gb = group(b, now: now, calendar: calendar)
            if ga != gb { return ga < gb }
            switch (a.due, b.due) {
            case let (x?, y?) where x != y: return x < y
            default: return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
            }
        }
    }

    /// Tasks with a time that fell due after `since` and by `now`: the ones to pop up.
    public static func dueBetween(_ tasks: [TaskItem], since: Date, now: Date) -> [TaskItem] {
        tasks.filter { task in
            guard !task.done, task.hasTime, let due = task.due else { return false }
            return due > since && due <= now
        }
    }

    /// "17:00", "Tomorrow", "Fri 10:00", "3 Dec", "2h overdue". On a 12-hour Mac the times read "5:00 PM".
    public static func label(_ task: TaskItem, now: Date = Date(), calendar: Calendar = .current, twentyFourHour: Bool = ClockStyle.usesTwentyFourHour) -> String? {
        guard let due = task.due else { return nil }
        let time = format(due, ClockStyle.timePattern(twentyFourHour: twentyFourHour), calendar)
        if group(task, now: now, calendar: calendar) == .overdue {
            let minutes = Int(now.timeIntervalSince(due) / 60)
            if !task.hasTime { return "overdue" }
            if minutes < 60 { return "\(max(minutes, 1))m overdue" }
            if minutes < 24 * 60 { return "\(minutes / 60)h overdue" }
            return "\(minutes / (24 * 60))d overdue"
        }
        if calendar.isDate(due, inSameDayAs: now) { return task.hasTime ? time : "Today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(due, inSameDayAs: tomorrow) {
            return task.hasTime ? "Tomorrow \(time)" : "Tomorrow"
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: due)).day ?? 99
        let day = format(due, days < 7 ? "EEE" : "d MMM", calendar)
        return task.hasTime ? "\(day) \(time)" : day
    }
}

/// English day names, like the rest of the notch.
private func format(_ date: Date, _ pattern: String, _ calendar: Calendar) -> String {
    ClockStyle.string(date, pattern: pattern, timeZone: calendar.timeZone)
}

/// The quick-notes text: ⌘↩ on a line turns it into a task.
public enum NotesText {
    /// The line holding `location` (a UTF-16 offset, as text views count), and the text without it. Nil for a blank line.
    public static func takeLine(_ text: String, at location: Int) -> (line: String, rest: String, lineStart: Int)? {
        let ns = text as NSString
        guard location >= 0, location <= ns.length, ns.length > 0 else { return nil }
        // A caret after a final newline sits on an empty last line.
        if location == ns.length, ns.character(at: ns.length - 1) == 0x0A { return nil }
        let lineRange = ns.lineRange(for: NSRange(location: min(location, ns.length - 1), length: 0))
        let line = ns.substring(with: lineRange)
        let content = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return nil }
        let rest = ns.replacingCharacters(in: lineRange, with: "")
        // Leading list marks aren't part of the task: "- [ ] call mom" → "call mom".
        let task = content.replacingOccurrences(of: #"^([-*•]\s*)?(\[[ xX]?\]\s*)?"#, with: "", options: .regularExpression)
        return (task.isEmpty ? content : task, rest, lineRange.location)
    }
}
