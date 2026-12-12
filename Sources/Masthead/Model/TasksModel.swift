import AppKit
import MastheadCore
import EventKit

enum TaskAccess: String {
    case notAsked
    case allowed
    case denied
}

/// Where tasks are kept: an Apple Reminders list, or (for a test copy) a file.
@MainActor
protocol TaskStore: AnyObject {
    var access: TaskAccess { get }
    func requestAccess() async -> TaskAccess
    /// Open tasks.
    func load() async -> [TaskItem]
    /// Adds the task, or changes the one with its id. Returns it as stored (with its real id).
    @discardableResult func save(_ task: TaskItem) throws -> TaskItem
    func delete(id: String) throws
    /// Called when something else changed the tasks, such as the Reminders app or an iPhone.
    var onChange: (() -> Void)? { get set }
}

/// Tasks in a Reminders list named "Masthead", so they reach the iPhone through iCloud. No alarms are set: the notch
/// pops them up on the Mac, and the Reminders app would otherwise show its own banner too.
@MainActor
final class RemindersTaskStore: TaskStore {
    static let listName = "Masthead"
    private let store = EKEventStore()
    private var observer: NSObjectProtocol?
    var onChange: (() -> Void)?

    init() {
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onChange?() }
        }
    }

    var access: TaskAccess {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: return .allowed
        case .notDetermined: return .notAsked
        default: return .denied
        }
    }

    func requestAccess() async -> TaskAccess {
        do {
            _ = try await store.requestFullAccessToReminders()
        } catch {
            log("Reminders access: \(error)")
        }
        return access
    }

    func load() async -> [TaskItem] {
        guard access == .allowed, let list = try? list() else { return [] }
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: [list])
        return await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { reminders in
                continuation.resume(returning: (reminders ?? []).map(Self.item))
            }
        }
    }

    @discardableResult
    func save(_ task: TaskItem) throws -> TaskItem {
        let reminder = (store.calendarItem(withIdentifier: task.id) as? EKReminder) ?? EKReminder(eventStore: store)
        if reminder.calendar == nil { reminder.calendar = try list() }
        reminder.title = task.title
        reminder.notes = task.notes
        reminder.isCompleted = task.done
        reminder.dueDateComponents = task.due.map { due in
            Calendar.current.dateComponents(task.hasTime ? [.calendar, .timeZone, .year, .month, .day, .hour, .minute] : [.calendar, .year, .month, .day], from: due)
        }
        try store.save(reminder, commit: true)
        return Self.item(reminder)
    }

    func delete(id: String) throws {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else { return }
        try store.remove(reminder, commit: true)
    }

    /// The "Masthead" list, made in the default Reminders account (iCloud when signed in) the first time.
    private func list() throws -> EKCalendar {
        if let id = AppDefaults.store.string(forKey: "remindersListId"), let list = store.calendar(withIdentifier: id) { return renamedIfOld(list) }
        let lists = store.calendars(for: .reminder)
        if let list = lists.first(where: { $0.title == Self.listName }) ?? lists.first(where: { $0.title == LegacyName.appName }) {
            AppDefaults.store.set(list.calendarIdentifier, forKey: "remindersListId")
            return renamedIfOld(list)
        }
        let list = EKCalendar(for: .reminder, eventStore: store)
        list.title = Self.listName
        guard let source = store.defaultCalendarForNewReminders()?.source ?? store.sources.first(where: { $0.sourceType == .local }) else {
            throw NSError(domain: "Masthead", code: 1, userInfo: [NSLocalizedDescriptionKey: "No Reminders account to make the list in"])
        }
        list.source = source
        try store.saveCalendar(list, commit: true)
        AppDefaults.store.set(list.calendarIdentifier, forKey: "remindersListId")
        log("made the \(Self.listName) list in Reminders (\(source.title))")
        return list
    }

    /// A list made while the app was called Crowsnest takes the new name; its tasks stay in it. A list the person
    /// renamed themselves is left alone, and so is the old one when a "Masthead" list already exists.
    private func renamedIfOld(_ list: EKCalendar) -> EKCalendar {
        guard list.title == LegacyName.appName, !store.calendars(for: .reminder).contains(where: { $0.title == Self.listName }) else { return list }
        list.title = Self.listName
        do {
            try store.saveCalendar(list, commit: true)
            log("renamed the \(LegacyName.appName) list in Reminders to \(Self.listName)")
        } catch {
            list.title = LegacyName.appName
            log("could not rename the \(LegacyName.appName) list in Reminders: \(error)")
        }
        return list
    }

    nonisolated static func item(_ reminder: EKReminder) -> TaskItem {
        let components = reminder.dueDateComponents
        return TaskItem(id: reminder.calendarItemIdentifier, title: reminder.title ?? "", notes: reminder.notes,
                        due: components.flatMap { Calendar.current.date(from: $0) }, hasTime: components?.hour != nil, done: reminder.isCompleted)
    }
}

/// A test copy keeps tasks in a file, so tests never touch the person's Reminders.
@MainActor
final class FileTaskStore: TaskStore {
    let path: String
    var onChange: (() -> Void)?
    var access: TaskAccess { .allowed }

    init(path: String) {
        self.path = path
    }

    func requestAccess() async -> TaskAccess { .allowed }

    func load() async -> [TaskItem] {
        all().filter { !$0.done }
    }

    @discardableResult
    func save(_ task: TaskItem) throws -> TaskItem {
        var tasks = all()
        if let index = tasks.firstIndex(where: { $0.id == task.id }) { tasks[index] = task } else { tasks.append(task) }
        try write(tasks)
        return task
    }

    func delete(id: String) throws {
        try write(all().filter { $0.id != id })
    }

    private func all() -> [TaskItem] {
        (FileManager.default.contents(atPath: path)).flatMap { try? JSONDecoder().decode([TaskItem].self, from: $0) } ?? []
    }

    private func write(_ tasks: [TaskItem]) throws {
        try JSONEncoder().encode(tasks).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}

/// The notch's tasks and quick notes.
@MainActor
final class TasksModel: ObservableObject {
    /// Open tasks, in the order the Tasks page shows them.
    @Published private(set) var items: [TaskItem] = []
    @Published private(set) var access: TaskAccess
    /// The quick-notes page, saved to a file as you type.
    @Published var notes: String {
        didSet { if notes != oldValue { scheduleNotesSave() } }
    }

    let store: TaskStore
    private let notesPath: String
    private var lastDueCheck = Date()
    private var notesSave: DispatchWorkItem?
    /// A task whose time has come: the notch pops it up.
    var onDue: ((TaskItem) -> Void)?

    init(store: TaskStore, notesPath: String) {
        self.store = store
        self.notesPath = notesPath
        access = store.access
        notes = (try? String(contentsOfFile: notesPath, encoding: .utf8)) ?? ""
        store.onChange = { [weak self] in self?.reload() }
        if access == .allowed { reload() }
    }

    /// The Reminders list for a real app; a file for a test copy (MASTHEAD_TASKS_FILE), never the person's Reminders.
    static func make(testMode: Bool) -> TasksModel {
        let environment = TestHooks.environment
        let support = MastheadPaths.supportFolder
        // A test copy keeps its notes elsewhere, so it never makes the real folder.
        if !testMode {
            try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let notesPath = environment["MASTHEAD_NOTES_FILE"] ?? (testMode ? NSTemporaryDirectory() + "masthead-test-notes-\(getpid()).txt"
                                                                          : support.appendingPathComponent("notes.txt").path)
        if testMode {
            let tasksPath = environment["MASTHEAD_TASKS_FILE"] ?? NSTemporaryDirectory() + "masthead-test-tasks-\(getpid()).json"
            return TasksModel(store: FileTaskStore(path: tasksPath), notesPath: notesPath)
        }
        return TasksModel(store: RemindersTaskStore(), notesPath: notesPath)
    }

    /// Asks macOS for Reminders access; only ever from a click on the Tasks page.
    func requestAccess() {
        Task {
            access = await store.requestAccess()
            if access == .allowed { reload() }
        }
    }

    func reload() {
        if access != store.access { access = store.access }
        guard access == .allowed else { return }
        Task {
            let loaded = TaskSchedule.ordered(await store.load())
            if loaded != items { items = loaded }
        }
    }

    /// Overdue and today's tasks, for the count on the Tasks tab.
    var dueTodayCount: Int {
        let now = Date()
        return items.filter { [.overdue, .today].contains(TaskSchedule.group($0, now: now)) }.count
    }

    /// Adds a task from plain words ("review PR tomorrow 5pm"). Returns what was read, or nil if nothing was added.
    @discardableResult
    func add(_ text: String, notes: String? = nil) -> TaskItem? {
        guard access == .allowed else { return nil }
        let parsed = TaskParser.parse(text)
        guard !parsed.title.isEmpty else { return nil }
        do {
            let saved = try store.save(TaskItem(title: parsed.title, notes: notes, due: parsed.due, hasTime: parsed.hasTime))
            items = TaskSchedule.ordered(items.filter { $0.id != saved.id } + [saved])
            log("task added: \(saved.title)")
            return saved
        } catch {
            log("could not add a task: \(error)")
            return nil
        }
    }

    func complete(_ id: String) {
        change(id) { $0.done = true }
    }

    /// Moves the task's time on; a day-only task gets a time.
    func snooze(_ id: String, minutes: Int) {
        change(id) {
            $0.due = Date().addingTimeInterval(Double(minutes) * 60)
            $0.hasTime = true
        }
    }

    func moveToTomorrowMorning(_ id: String) {
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        change(id) {
            $0.due = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow)
            $0.hasTime = true
        }
    }

    func delete(_ id: String) {
        do {
            try store.delete(id: id)
            items.removeAll { $0.id == id }
        } catch {
            log("could not delete a task: \(error)")
        }
    }

    private func change(_ id: String, _ edit: (inout TaskItem) -> Void) {
        guard var task = items.first(where: { $0.id == id }) else { return }
        edit(&task)
        do {
            let saved = try store.save(task)
            items = TaskSchedule.ordered(items.filter { $0.id != id } + [saved])
        } catch {
            log("could not change a task: \(error)")
        }
    }

    /// Tasks whose time came since the last look: each pops up once.
    func checkDue(now: Date = Date()) {
        let due = TaskSchedule.dueBetween(items, since: lastDueCheck, now: now)
        lastDueCheck = now
        due.forEach { onDue?($0) }
    }

    /// ⌘↩ in the notes: the caret's line becomes a task and leaves the notes.
    @discardableResult
    func noteLineToTask(at location: Int) -> TaskItem? {
        guard let taken = NotesText.takeLine(notes, at: location), let task = add(taken.line) else { return nil }
        notes = taken.rest
        return task
    }

    private func scheduleNotesSave() {
        notesSave?.cancel()
        let text = notes, path = notesPath
        let work = DispatchWorkItem {
            do {
                try text.write(toFile: path, atomically: true, encoding: .utf8)
            } catch {
                log("could not save the notes: \(error)")
            }
        }
        notesSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// Writes the notes now, e.g. when the app quits.
    func saveNotesNow() {
        notesSave?.perform()
        notesSave = nil
    }

    func openReminders() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.reminders") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}
