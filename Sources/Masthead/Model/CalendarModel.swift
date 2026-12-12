import AppKit
import MastheadCore
import EventKit

/// Where events come from: the Mac's calendars (EventKit), or a file for a test copy.
@MainActor
protocol CalendarSource: AnyObject {
    var access: TaskAccess { get }
    func requestAccess() async -> TaskAccess
    func events(from start: Date, to end: Date) -> [AgendaEvent]
    /// Called when something else changed the calendars, such as the Calendar app or a sync.
    var onChange: (() -> Void)? { get set }
}

/// Every calendar the Mac knows (iCloud, Google, Exchange… as added in System Settings → Internet Accounts), read-only.
/// Events you declined are left out.
@MainActor
final class EventKitCalendarSource: CalendarSource {
    private let store = EKEventStore()
    private var observer: NSObjectProtocol?
    var onChange: (() -> Void)?

    init() {
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onChange?() }
        }
    }

    var access: TaskAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return .allowed
        case .notDetermined: return .notAsked
        default: return .denied
        }
    }

    func requestAccess() async -> TaskAccess {
        do {
            _ = try await store.requestFullAccessToEvents()
        } catch {
            log("Calendar access: \(error)")
        }
        return access
    }

    func events(from start: Date, to end: Date) -> [AgendaEvent] {
        guard access == .allowed else { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate).compactMap { event in
            if event.status == .canceled { return nil }
            if event.attendees?.first(where: \.isCurrentUser)?.participantStatus == .declined { return nil }
            return AgendaEvent(id: event.eventIdentifier ?? event.calendarItemIdentifier,
                               title: event.title?.isEmpty == false ? event.title : "Busy",
                               start: event.startDate, end: event.endDate, isAllDay: event.isAllDay,
                               location: event.location?.isEmpty == false ? event.location : nil,
                               joinURL: Agenda.joinLink(url: event.url, location: event.location, notes: event.notes),
                               calendar: event.calendar?.title,
                               colorHex: event.calendar?.cgColor.flatMap(Self.hex))
        }
    }

    private static func hex(_ color: CGColor) -> String? {
        guard let rgb = NSColor(cgColor: color)?.usingColorSpace(.sRGB) else { return nil }
        return String(format: "#%02X%02X%02X", Int(rgb.redComponent * 255), Int(rgb.greenComponent * 255), Int(rgb.blueComponent * 255))
    }
}

/// A test copy reads events from a JSON file (MASTHEAD_CALENDAR_FILE), never the person's calendars. Dates are ISO 8601,
/// or "+30" / "-10" for minutes from when the file is read.
@MainActor
final class FileCalendarSource: CalendarSource {
    let path: String
    var onChange: (() -> Void)?
    var access: TaskAccess { .allowed }

    init(path: String) { self.path = path }

    func requestAccess() async -> TaskAccess { .allowed }

    func events(from start: Date, to end: Date) -> [AgendaEvent] {
        guard let data = FileManager.default.contents(atPath: path),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        let now = Date()
        func date(_ value: Any?) -> Date? {
            guard let text = value as? String else { return nil }
            if let minutes = Double(text), text.hasPrefix("+") || text.hasPrefix("-") { return now.addingTimeInterval(minutes * 60) }
            return ISO8601DateFormatter().date(from: text)
        }
        return raw.compactMap { item in
            guard let title = item["title"] as? String, let from = date(item["start"]), let to = date(item["end"]) else { return nil }
            let location = item["location"] as? String
            return AgendaEvent(id: item["id"] as? String ?? title, title: title, start: from, end: to, isAllDay: item["allDay"] as? Bool ?? false,
                               location: location, joinURL: Agenda.joinLink(url: nil, location: location, notes: item["notes"] as? String),
                               calendar: item["calendar"] as? String, colorHex: item["color"] as? String)
        }
        .filter { $0.end > start && $0.start < end }
    }
}

/// Today's and tomorrow's events for the Calendar page, the "Up next" line on Today, and a heads-up a minute before.
@MainActor
final class CalendarModel: ObservableObject {
    @Published private(set) var events: [AgendaEvent] = []
    @Published private(set) var access: TaskAccess
    /// Ticks every 30 seconds so countdowns move.
    @Published private(set) var now = Date()

    let source: CalendarSource
    /// A meeting is about to start: the notch pops it up with its join link.
    var onHeadsUp: ((AgendaEvent) -> Void)?
    /// How long before a meeting the heads-up comes.
    static let headsUpLead: TimeInterval = 60
    private var announced: Set<String> = []
    private var timer: Timer?

    init(source: CalendarSource) {
        self.source = source
        access = source.access
        source.onChange = { [weak self] in self?.reload() }
        if access == .allowed { reload() }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    static func make(testMode: Bool) -> CalendarModel {
        if testMode {
            let path = TestHooks.environment["MASTHEAD_CALENDAR_FILE"] ?? NSTemporaryDirectory() + "masthead-test-calendar-\(getpid()).json"
            return CalendarModel(source: FileCalendarSource(path: path))
        }
        return CalendarModel(source: EventKitCalendarSource())
    }

    /// Asks macOS for calendar access; only ever from a click on the Calendar page.
    func requestAccess() {
        Task {
            access = await source.requestAccess()
            if access == .allowed { reload() }
        }
    }

    func reload() {
        if access != source.access { access = source.access }
        guard access == .allowed else {
            if !events.isEmpty { events = [] }
            return
        }
        now = Date()
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 2, to: start) ?? now.addingTimeInterval(2 * 86_400)
        let loaded = source.events(from: start, to: end).sorted { ($0.start, $0.title) < ($1.start, $1.title) }
        if loaded != events { events = loaded }
        checkHeadsUp()
    }

    private func tick() {
        // A new day: load again so tomorrow becomes today.
        if !Calendar.current.isDate(now, inSameDayAs: Date()) { reload() } else { now = Date() }
        checkHeadsUp()
    }

    private func checkHeadsUp() {
        // Nothing is marked announced before someone listens (the first load runs inside init).
        guard onHeadsUp != nil else { return }
        for event in Agenda.dueHeadsUp(events, now: Date(), lead: Self.headsUpLead + 30, announced: announced) {
            announced.insert(Agenda.key(event))
            onHeadsUp?(event)
        }
    }

    var upNext: AgendaEvent? { Agenda.upNext(events, now: now) }

    /// What's left of today, and tomorrow, for the page.
    var today: [AgendaEvent] { Agenda.remaining(events, now: now).filter { Calendar.current.isDateInToday($0.start) || $0.start < now } }
    var tomorrow: [AgendaEvent] { events.filter { Calendar.current.isDateInTomorrow($0.start) } }

    /// Timed events still to come today, for the tab's number.
    var laterTodayCount: Int { today.filter { !$0.isAllDay }.count }

    func join(_ event: AgendaEvent) {
        guard let url = event.joinURL else { return }
        NSWorkspace.shared.open(url)
    }

    /// Opens the Calendar app; there is no public link to one event.
    func openCalendarApp() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }
}
