import Foundation

/// One calendar event as the notch shows it. Read from EventKit in the app, or from a file in a test copy.
public struct AgendaEvent: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var location: String?
    /// The meeting's video link (Zoom, Meet, Teams…), found in its URL, location or notes.
    public var joinURL: URL?
    /// The calendar's name and colour (web hex, e.g. "#1BADF8").
    public var calendar: String?
    public var colorHex: String?

    public init(id: String, title: String, start: Date, end: Date, isAllDay: Bool = false, location: String? = nil,
                joinURL: URL? = nil, calendar: String? = nil, colorHex: String? = nil) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.location = location
        self.joinURL = joinURL
        self.calendar = calendar
        self.colorHex = colorHex
    }
}

public enum Agenda {
    /// Hosts of video calls, matched on the link's host (and the path for Slack huddles).
    static let callHosts = ["zoom.us", "zoom.com", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com",
                            "whereby.com", "around.co", "meet.jit.si", "gotomeeting.com", "chime.aws", "app.slack.com/huddle",
                            "facetime.apple.com", "bluejeans.com", "discord.gg"]

    /// The first video-call link in the event's own URL, then its location, then its notes. Only https links to a known
    /// call service count, so a random link in the notes never becomes the Join button.
    public static func joinLink(url: URL?, location: String?, notes: String?) -> URL? {
        if let url, isCall(url) { return url }
        for text in [location, notes].compactMap({ $0 }) {
            if let found = links(in: text).first(where: isCall) { return found }
        }
        return nil
    }

    static func isCall(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        let path = url.path.lowercased()
        return callHosts.contains { pattern in
            // The host is always checked on its own, so a look-alike in another site's path never counts.
            let pieces = pattern.split(separator: "/", maxSplits: 1).map(String.init)
            guard host == pieces[0] || host.hasSuffix("." + pieces[0]) else { return false }
            guard pieces.count > 1 else { return true }
            return path == "/" + pieces[1] || path.hasPrefix("/" + pieces[1] + "/")
        }
    }

    static func links(in text: String) -> [URL] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return detector.matches(in: text, range: range).compactMap(\.url)
    }

    /// The event that matters now: one under way (the latest to start), else the next to start. All-day events and
    /// events already over never count.
    public static func upNext(_ events: [AgendaEvent], now: Date) -> AgendaEvent? {
        let timed = events.filter { !$0.isAllDay && $0.end > now }
        if let current = timed.filter({ $0.start <= now }).max(by: { $0.start < $1.start }) { return current }
        return timed.filter { $0.start > now }.min { $0.start < $1.start }
    }

    /// The events still to come or under way, all-day ones first, then by start.
    public static func remaining(_ events: [AgendaEvent], now: Date) -> [AgendaEvent] {
        events.filter { $0.end > now }.sorted { ($0.isAllDay ? 0 : 1, $0.start) < ($1.isAllDay ? 0 : 1, $1.start) }
    }

    /// "in 12 min", "in 1 h 5 min", "now · 20 min left", "all day".
    public static func countdown(_ event: AgendaEvent, now: Date) -> String {
        if event.isAllDay { return "all day" }
        if event.start <= now {
            let left = Int((event.end.timeIntervalSince(now) / 60).rounded(.up))
            return "now · \(duration(left)) left"
        }
        let minutes = Int((event.start.timeIntervalSince(now) / 60).rounded(.up))
        return "in \(duration(minutes))"
    }

    static func duration(_ minutes: Int) -> String {
        if minutes < 60 { return "\(max(minutes, 1)) min" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    /// The events that should get their heads-up now: starting within `lead` seconds and not yet announced.
    public static func dueHeadsUp(_ events: [AgendaEvent], now: Date, lead: TimeInterval, announced: Set<String>) -> [AgendaEvent] {
        events.filter { !$0.isAllDay && !announced.contains(key($0)) && $0.start > now && $0.start.timeIntervalSince(now) <= lead }
    }

    /// An event's heads-up key: its id and start, so a moved meeting is announced again.
    public static func key(_ event: AgendaEvent) -> String {
        "\(event.id)@\(Int(event.start.timeIntervalSince1970))"
    }
}
