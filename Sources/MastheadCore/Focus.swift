import Foundation

/// One focus session: a countdown that can be paused and lengthened.
public struct FocusSession: Codable, Equatable, Sendable {
    /// The whole planned length so far, +5 minutes included.
    public private(set) var plannedSeconds: Double
    public private(set) var startedAt: Date
    /// When it ends, while running.
    public private(set) var endsAt: Date?
    /// What is left, while paused.
    public private(set) var pausedRemaining: Double?

    public init(minutes: Int, now: Date = Date()) {
        plannedSeconds = Double(max(minutes, 1)) * 60
        startedAt = now
        endsAt = now.addingTimeInterval(plannedSeconds)
    }

    public var isPaused: Bool { pausedRemaining != nil }

    public func remaining(now: Date = Date()) -> Double {
        if let pausedRemaining { return max(0, pausedRemaining) }
        return max(0, endsAt?.timeIntervalSince(now) ?? 0)
    }

    public func isOver(now: Date = Date()) -> Bool {
        !isPaused && remaining(now: now) <= 0
    }

    /// Time actually spent focusing so far (pauses left out).
    public func focusedSeconds(now: Date = Date()) -> Double {
        max(0, plannedSeconds - remaining(now: now))
    }

    public mutating func pause(now: Date = Date()) {
        guard let endsAt else { return }
        pausedRemaining = max(0, endsAt.timeIntervalSince(now))
        self.endsAt = nil
    }

    public mutating func resume(now: Date = Date()) {
        guard let pausedRemaining else { return }
        endsAt = now.addingTimeInterval(pausedRemaining)
        self.pausedRemaining = nil
    }

    public mutating func add(minutes: Int) {
        let seconds = Double(minutes) * 60
        plannedSeconds += seconds
        if let endsAt { self.endsAt = endsAt.addingTimeInterval(seconds) }
        if let pausedRemaining { self.pausedRemaining = pausedRemaining + seconds }
    }
}

public enum FocusText {
    /// "24:59", or "1:04:59" past an hour. Rounded up, so it reads 25:00 at the start and 0:01 in the last second.
    public static func clock(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded(.up))
        let hours = total / 3600, minutes = (total % 3600) / 60, rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }

    /// "25 min", "1 h", "1 h 5 min".
    public static func length(_ seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "\(max(minutes, 1)) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    /// The alerts held while focusing, counted in a fixed order: "2 finished, 1 failed, 1 note".
    /// Each item is one alert's kind: finished, failed, waiting, stuck, limit, note or wrapUp.
    public static func heldSummary(_ kinds: [String]) -> String? {
        let names: [(String, String, String)] = [
            ("finished", "finished", "finished"), ("failed", "failed", "failed"), ("waiting", "waiting for you", "waiting for you"),
            ("stuck", "stuck", "stuck"), ("limit", "usage alert", "usage alerts"), ("note", "note", "notes"), ("wrapUp", "wrap-up", "wrap-ups"),
            ("pullRequest", "pull request update", "pull request updates"), ("collision", "collision warning", "collision warnings"),
            ("update", "new release", "new releases"),
        ]
        let parts = names.compactMap { key, one, many -> String? in
            let count = kinds.filter { $0 == key }.count
            return count == 0 ? nil : "\(count) \(count == 1 ? one : many)"
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}
