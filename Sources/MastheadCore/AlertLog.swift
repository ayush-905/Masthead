import Foundation

/// The latest alerts, newest first, kept for a while after their few seconds on screen, so one that was missed can
/// still be read. In memory only.
public struct AlertLog<Alert> {
    public struct Entry {
        public let alert: Alert
        public let at: Date
    }

    public static var maxEntries: Int { 20 }
    /// Older ones are forgotten.
    public static var keepSeconds: TimeInterval { 8 * 3600 }

    public private(set) var entries: [Entry] = []
    /// Alerts after this moment haven't been seen in the open notch yet.
    public private(set) var seenAt: Date

    public init(seenAt: Date = Date()) {
        self.seenAt = seenAt
    }

    public var unseenCount: Int { entries.filter { $0.at > seenAt }.count }

    public func isUnseen(_ entry: Entry) -> Bool { entry.at > seenAt }

    public mutating func add(_ alert: Alert, at: Date = Date()) {
        entries.insert(Entry(alert: alert, at: at), at: 0)
        prune(now: at)
    }

    /// Drops the oldest beyond the limit and everything past its time. Returns whether anything went.
    @discardableResult
    public mutating func prune(now: Date = Date()) -> Bool {
        let kept = Array(entries.filter { now.timeIntervalSince($0.at) <= Self.keepSeconds }.prefix(Self.maxEntries))
        defer { entries = kept }
        return kept.count != entries.count
    }

    /// Returns whether there was anything unseen.
    @discardableResult
    public mutating func markSeen(at now: Date = Date()) -> Bool {
        guard unseenCount > 0 else { return false }
        seenAt = now
        return true
    }

    public mutating func clear() {
        entries = []
    }
}

extension AlertLog.Entry: Identifiable where Alert: Identifiable {
    public var id: Alert.ID { alert.id }
}

/// Which session rows show when there are more sessions than fit: a window that follows the highlighted row.
public enum RowWindow {
    /// The first row to show, kept inside the list.
    public static func clamp(first: Int, count: Int, size: Int) -> Int {
        max(0, min(first, count - size))
    }

    /// Moves the window just enough to show `selected`.
    public static func first(showing selected: Int, first: Int, count: Int, size: Int) -> Int {
        var first = first
        if selected < first { first = selected }
        if selected >= first + size { first = selected - size + 1 }
        return clamp(first: first, count: count, size: size)
    }
}
