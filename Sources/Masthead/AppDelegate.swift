import AppKit
import Combine
import MastheadCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    /// A test copy: no panels, menu icon, shortcut or sounds; it listens on its own socket (MASTHEAD_SOCKET) and is
    /// the only copy that takes the debug-* commands. The round-trip test starts one so it never touches real
    /// sessions. Only a build with test hooks can be one (see TestHooks); the app that ships never is.
    static let testMode = TestHooks.environment["MASTHEAD_TEST_MODE"] == "1"
    /// A test copy that also draws its panels, for pictures of cards that need test answers.
    static let testPanels = testMode && TestHooks.environment["MASTHEAD_TEST_PANELS"] == "1"

    private let preferences = Preferences()
    private lazy var model = AppModel(activity: AppDelegate.openActivityLog(), preferences: preferences, silent: AppDelegate.testMode && !AppDelegate.testPanels,
                                       sessionsPath: SessionStore.path(testMode: AppDelegate.testMode))
    private let keepAwake = KeepAwake()
    /// Tasks (a Reminders list; a file in a test copy) and the quick notes.
    private lazy var tasks: TasksModel = {
        let tasks = TasksModel.make(testMode: Self.testMode)
        tasks.onDue = { [weak self] task in self?.model.showReminder(task) }
        return tasks
    }()
    private var dueTimer: Timer?
    /// Today's and tomorrow's meetings (every calendar on the Mac; a file in a test copy), with a heads-up before each.
    private lazy var calendar: CalendarModel = {
        let calendar = CalendarModel.make(testMode: Self.testMode)
        calendar.onHeadsUp = { [weak self] event in self?.model.showMeeting(event) }
        return calendar
    }()
    /// What Spotify or Music is playing. A test copy hears nothing and sends nothing.
    private lazy var media = MediaModel(testMode: Self.testMode)
    /// The focus timer; while it runs, alerts that can wait are held.
    private lazy var focus: FocusModel = {
        let focus = FocusModel(preferences: preferences, testMode: Self.testMode)
        focus.onFinish = { [weak self] session, held, finished in self?.model.showFocusDone(session, held: held, finished: finished) }
        return focus
    }()
    private var focusHotKey: HotKey?
    private var allowHotKey: HotKey?
    private var denyHotKey: HotKey?
    /// How long a request must have been on show before the answer keys work.
    private static let answerKeyDelay = 0.8
    /// Clipboard history: the last copies, in memory only. A test copy watches a private board, never the real clipboard.
    private lazy var clipboard: ClipboardModel = ClipboardModel.make(testMode: Self.testMode)
    private var clipboardHotKey: HotKey?
    /// Your pull requests and review requests, from GitHub through gh. A test copy reads a file instead.
    private lazy var pullRequests: PullRequestsModel = {
        let pullRequests = PullRequestsModel(testMode: Self.testMode)
        pullRequests.onChanges = { [weak self] changes in self?.model.showPullRequestChanges(changes) }
        pullRequests.sessionFolders = { [weak self] in Array(Set(self?.model.sessions.compactMap(\.cwd) ?? [])) }
        return pullRequests
    }()
    /// The daily look for a newer release on GitHub. It only tells you; a test copy never asks GitHub.
    private lazy var updates = UpdatesModel(model: model, preferences: preferences)
    /// The list position used by the `debug-clipboard press` test command (a headless test copy has no notch).
    private var testClipboardCursor = ClipboardCursor()
    private lazy var clipWatcher = ClipWatcher(
        onScan: { [weak self] scan in
            guard let self else { return }
            scan.moved.forEach { self.model.moveClip(from: $0.from, to: $0.to) }
            scan.added.forEach { self.model.addClip(path: $0.path, kind: $0.kind, announce: true) }
            // Something in the folder changed: a clip's file may have been deleted.
            self.model.pruneClips()
        },
        onProblem: { [weak self] folder in self?.model.screenshotFolderProblem = folder }
    )
    private var subscriptions: Set<AnyCancellable> = []
    private var minuteTimer: Timer?
    private var settingsWindow: NSWindow?
    private var wrapUpWindow: NSWindow?
    /// The day the evening wrap-up was last offered, so it comes once a day.
    private var wrapUpOfferedDay: String? {
        get { AppDefaults.store.string(forKey: "wrapUpOfferedDay") }
        set { AppDefaults.store.set(newValue, forKey: "wrapUpOfferedDay") }
    }
    private var server: HookServer?
    private var controllers: [NotchPanelController] = []
    private var statusItem: NSStatusItem?
    private var hotKey: HotKey?
    private var monitors: [Any] = []
    private var hoverWork: [ObjectIdentifier: DispatchWorkItem] = [:]
    private var pruneTimer: Timer?
    private var setupWindow: NSWindow?
    private var activityWindow: NSWindow?
    private var hookProblems: [ClaudeSettings.Problem] = []
    private lazy var setupModel: SetupModel = {
        let setup = SetupModel(hookPath: Self.hookPath)
        setup.onCheck = { [weak self] problems in self?.hookProblems = problems }
        return setup
    }()

    /// The helper inside this app bundle; the hooks point here.
    static var hookPath: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/notch-hook").path
    }

    private lazy var actions = NotchActions(
        choose: { [weak self] id, choice in self?.choose(id, choice) },
        sendBack: { [weak self] id, notes in self?.sendBack(id, notes) },
        jumpToSession: { [weak self] id in self?.jump(to: id) },
        movePending: { [weak self] offset in self?.model.selectPending(offset: offset) },
        answerQuestion: { [weak self] id, index in self?.answerQuestion(id, index) },
        moveQuestion: { [weak self] offset in self?.model.selectQuestion(offset: offset) },
        reply: { [weak self] sessionId, text in self?.reply(to: sessionId, text) },
        canReply: { [weak self] sessionId in JumpBack.canType(context: self?.model.session(sessionId)?.context) },
        needsTouchID: { [weak self] approval in self?.preferences.needsTouchID(approval) ?? false },
        unfold: { [weak self] id in self?.model.unfold(id) },
        openSetup: { [weak self] in self?.showSetup() },
        openWrapUp: { [weak self] in self?.showWrapUp() },
        copyClip: { [weak self] clip, announce in self?.copy(clip, announce: announce) },
        revealClip: { clip in NSWorkspace.shared.activateFileViewerSelecting([clip.url]) },
        removeClip: { [weak self] id in self?.model.removeClip(id) },
        clearClips: { [weak self] in self?.model.clearClips() },
        dropFiles: { [weak self] providers in
            ClipPasteboard.fileURLs(in: providers) { urls in self?.addFiles(urls) }
        },
        pickOption: { [weak self] id, option in self?.model.pickOption(id, option); self?.handBackKeyboardIfDone() },
        setOtherAnswer: { [weak self] id, text in self?.model.setOtherAnswer(id, text) },
        showQuestion: { [weak self] id, page in self?.model.showQuestion(id, page) },
        advanceQuestions: { [weak self] id in self?.model.advanceQuestions(id); self?.handBackKeyboardIfDone() },
        answerInApp: { [weak self] id in self?.answerInApp(id) },
        openNotch: { [weak self] in self?.openNotch(page: .sessions) },
        copyClipboardEntry: { [weak self] id in
            // The picked row jumps to the top, so the second click of a double-click would land on another entry.
            guard (NSApp.currentEvent?.clickCount ?? 1) < 2 else { return }
            self?.copyClipboardEntry(id)
        },
        setClipboardPaused: { [weak self] paused in self?.preferences.clipboardPaused = paused },
        turnOnClipboard: { [weak self] in
            self?.preferences.clipboardPaused = false
            self?.preferences.clipboardEnabled = true
        },
        openPullRequest: { [weak self] url in
            NSWorkspace.shared.open(url)
            self?.controllers.forEach { controller in
                if controller.state.pinned { controller.state.pinned = false }
                controller.giveBackFocus()
            }
        },
        turnOnPullRequests: { [weak self] in self?.preferences.pullRequestsEnabled = true }
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)
        NSApp.setActivationPolicy(.accessory)

        if !Self.testMode || Self.testPanels {
            buildPanels()
            NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                                   name: NSApplication.didChangeScreenParametersNotification, object: nil)
        }
        if !Self.testMode {
            installStatusItem()
            setupModel.refresh()
        }
        // A copy that draws panels (the demo) also needs the pointer and the shortcut, so its cards can be clicked.
        if !Self.testMode || Self.testPanels {
            installHotKey()
            installMouseTracking()
        }
        pruneTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.prune() }
        }
        minuteTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.everyMinute() }
        }
        // Tasks whose time has come pop up within 15 seconds.
        dueTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tasks.checkDue() }
        }
        // Keep the Mac awake while agents work; a test copy never holds the assertion.
        model.$sessions.combineLatest(model.$pending, model.$questions)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.updateKeepAwake() } }
            .store(in: &subscriptions)
        // The answer keys exist only while a plain request (not a question card) waits, so they take nothing from
        // other apps the rest of the time.
        model.$pending.combineLatest(model.$selectedPending, preferences.$globalAnswerKeys)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.updateAnswerKeys() } }
            .store(in: &subscriptions)
        preferences.$keepAwake
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.updateKeepAwake() } }
            .store(in: &subscriptions)
        preferences.$clipsEnabled
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.updateClipWatcher() } }
            .store(in: &subscriptions)
        preferences.$focusSound
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.focus.soundChanged() } }
            .store(in: &subscriptions)
        // The clipboard watcher follows its two settings; this also creates it in a test copy that draws nothing.
        preferences.$clipboardEnabled.combineLatest(preferences.$clipboardPaused)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled, paused in MainActor.assumeIsolated { self?.clipboard.update(enabled: enabled, paused: paused) } }
            .store(in: &subscriptions)
        // The rail on every screen follows Settings → Notch pages.
        preferences.$hiddenPages
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.showPages() } }
            .store(in: &subscriptions)
        preferences.$pullRequestsEnabled
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in MainActor.assumeIsolated { self?.pullRequests.update(enabled: enabled) } }
            .store(in: &subscriptions)
        // While focusing, alerts that can wait are held and counted for the summary at the end.
        model.holdAlert = { [weak self] toast in
            guard let self, let kind = Self.holdableKind(toast.kind) else { return false }
            return self.focus.hold(kind)
        }
        startServer()
    }

    func applicationWillTerminate(_ notification: Notification) {
        tasks.saveNotesNow()
        model.saveSessionsNow()
        server?.stop()
        keepAwake.update(hold: false)
    }

    /// Alerts that can wait while focusing. Needs-you alerts, reminders and new screenshots always show; permission
    /// requests and questions are cards, not alerts, so they always come too.
    static func holdableKind(_ kind: Toast.Kind) -> String? {
        switch kind {
        case .finished: return "finished"
        case .failed: return "failed"
        case .waiting: return "waiting"
        case .stuck: return "stuck"
        case .limit: return "limit"
        case .note: return "note"
        case .wrapUp: return "wrapUp"
        case .pullRequest: return "pullRequest"
        case .collision: return "collision"
        case .update: return "update"
        case .needsYou, .clip, .reminder, .focusDone, .copied, .meeting: return nil
        }
    }

    // MARK: Clipboard history

    /// Puts a history entry back on the clipboard (a digit, Return, a click or the menu), says so, and hands the
    /// keyboard back to the app behind, so ⌘V goes there and not to the notch.
    private func copyClipboardEntry(_ id: UUID) {
        guard clipboard.copyAgain(id) != nil else { return }
        model.showClipboardCopied()
        for controller in controllers {
            if controller.state.pinned { controller.state.pinned = false }
            controller.giveBackFocus()
        }
    }

    /// What a key on the Clipboard page does, applied to the given list position.
    private func applyClipboardEffect(_ effect: ClipboardKeyEffect, cursor: ClipboardCursor) -> ClipboardCursor {
        let entries = clipboard.entries
        switch effect {
        case .copy(let index):
            if entries.indices.contains(index) { copyClipboardEntry(entries[index].id) }
            return cursor
        case .remove(let index):
            if entries.indices.contains(index) { clipboard.remove(entries[index].id) }
            return ClipboardKeys.clamp(cursor, count: clipboard.entries.count)
        case .cursor(let moved):
            return moved
        case .none:
            return cursor
        }
    }

    /// Opens the notch on the screen with the pointer, on that page, with the keyboard.
    private func openNotch(page: NotchPage) {
        guard let controller = controllerUnderMouse() else { return }
        for other in controllers where other !== controller { other.state.pinned = false }
        // The Clipboard page keeps its shortcut even when hidden from the rail; another hidden page stays hidden.
        if page == .clipboard { controller.state.page = page } else { controller.state.open(page) }
        controller.state.pinned = true
        controller.focus()
    }

    private func updateKeepAwake() {
        keepAwake.update(hold: !Self.testMode && preferences.keepAwake && model.hasActiveWork)
    }

    /// Watches the Screenshot app's folder while the setting is on. A test copy watches only a folder it was given.
    private func updateClipWatcher() {
        let testFolderGiven = TestHooks.environment[ScreenCaptures.folderVariable] != nil
        let wanted = preferences.clipsEnabled && (!Self.testMode || testFolderGiven)
        clipWatcher.watch(wanted ? ScreenCaptures.folder() : nil)
    }

    private func copy(_ clip: Clip, announce: Bool) {
        ClipPasteboard.copy(clip)
        log("copied clip \(clip.name)")
        if announce { model.showCopied(clip) }
    }

    /// Files dropped on the notch (or sent by the test command) wait in Clips.
    private func addFiles(_ urls: [URL]) {
        for url in urls.prefix(ClipShelf.limit).reversed() where FileManager.default.fileExists(atPath: url.path) {
            model.addClip(path: url.standardizedFileURL.path, kind: ScreenCaptures.kind(of: url) ?? .file, announce: false)
        }
    }

    /// The forecast moves with the clock, and the wrap-up is offered once a day at the chosen hour.
    private func everyMinute() {
        model.refreshForecast()
        updateKeepAwake()
        // Follows the Screenshot app's "Save to" folder when it changes.
        updateClipWatcher()
        // Picks up tasks changed on the iPhone or in the Reminders app, and moves "today" on at midnight.
        tasks.reload()
        if !Self.testMode { updates.lookIfDue() }
        guard !Self.testMode, preferences.wrapUpEnabled else { return }
        let now = Date()
        let today = LocalDay.string(now)
        guard Calendar.current.component(.hour, from: now) >= preferences.wrapUpHour, wrapUpOfferedDay != today else { return }
        wrapUpOfferedDay = today
        model.offerWrapUp()
    }

    private static func openActivityLog() -> ActivityLog? {
        do {
            return try ActivityLog(path: ActivityLog.defaultPath)
        } catch {
            log("activity log unavailable: \(error)")
            return nil
        }
    }

    // MARK: Panels

    @objc private func screensChanged() {
        buildPanels()
    }

    private func showPages() {
        let pages = preferences.visiblePages
        controllers.forEach { $0.state.showPages(pages) }
    }

    private func buildPanels() {
        controllers.forEach { $0.close() }
        controllers = NSScreen.screens.map { NotchPanelController(screen: $0, app: model, tasks: tasks, focus: focus, clipboard: clipboard, pullRequests: pullRequests,
                                                                     calendar: calendar, media: media, actions: actions) }
        showPages()
        for controller in controllers {
            // A click in the open notch keeps it open (to type a task or a note) until esc or a click elsewhere.
            controller.panel.onMouseDown = { [weak controller] in
                MainActor.assumeIsolated {
                    guard let controller, controller.mode == .dashboard else { return }
                    controller.state.pinned = true
                }
            }
            controller.panel.keyHandler = { [weak self, weak controller] event in
                MainActor.assumeIsolated {
                    guard let self, let controller else { return false }
                    return self.handleKey(event, controller)
                }
            }
            log("panel \(controller.statusLine)")
        }
    }

    private func controllerUnderMouse() -> NotchPanelController? {
        let point = NSEvent.mouseLocation
        return controllers.first { NSMouseInRect(point, $0.screen.frame, false) } ?? controllers.first
    }

    /// The shortcut opens the notch on the screen with the pointer and gives it the keyboard; again closes it.
    private func toggleNotch() {
        guard let controller = controllerUnderMouse() else { return }
        if controller.state.pinned && controller.panel.isKeyWindow {
            close(controller)
            return
        }
        for other in controllers where other !== controller { other.state.pinned = false }
        controller.state.pinned = true
        controller.focus()
    }

    private func close(_ controller: NotchPanelController) {
        controller.state.pinned = false
        controller.giveBackFocus()
    }

    // MARK: Actions

    /// Allow and Always on a request that needs it ask for Touch ID (or the Mac password) first. Deny never does.
    /// Every way of allowing comes through here: the buttons, the keys in the notch and the keys from any app.
    private func choose(_ id: UUID, _ choice: ApprovalChoice) {
        guard let approval = model.pending.first(where: { $0.id == id }) else { return }
        if choice != .deny {
            // A request the folded card shows only part of is never allowed unseen: the first press unfolds it.
            if approval.hidesText, !model.isUnfolded(id) {
                model.unfold(id)
                return
            }
            // Nor one that has only just come on show (or been unfolded): a click or key meant for the card before
            // it, or pressed twice, lands on nothing.
            guard model.hasBeenOnShow(id, for: Self.answerKeyDelay) else { return }
        }
        guard choice != .deny, preferences.needsTouchID(approval) else {
            finish(id, choice, message: nil)
            return
        }
        TouchID.confirm(reason: "approve \(approval.summary.title.lowercased()) in \(approval.payload.projectName): \(String(approval.summary.detail.prefix(80)))") { [weak self] approved, problem in
            guard let self else { return }
            if approved {
                self.finish(id, choice, message: nil)
            } else {
                log("Touch ID did not approve: \(problem ?? "cancelled")")
            }
        }
    }

    private func updateAnswerKeys() {
        let wanted = preferences.globalAnswerKeys && !Self.testMode && model.currentApproval.map { $0.questions == nil } == true
        guard wanted != (allowHotKey != nil || denyHotKey != nil) else { return }
        if wanted {
            allowHotKey = HotKey(keyCode: HotKey.allow.keyCode, modifiers: HotKey.allow.modifiers) { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.answerFromAnywhere(allow: true) } }
            }
            denyHotKey = HotKey(keyCode: HotKey.deny.keyCode, modifiers: HotKey.deny.modifiers) { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.answerFromAnywhere(allow: false) } }
            }
            if allowHotKey == nil || denyHotKey == nil { log("could not register \(HotKey.allow.label) / \(HotKey.deny.label); another app may own them") }
        } else {
            allowHotKey = nil
            denyHotKey = nil
        }
        HotKey.answerKeysOn = allowHotKey != nil && denyHotKey != nil
    }

    /// Answers the request on show. Not in its first moment on show, so a key already on its way down can never
    /// answer a request that was not read: the time counts from when the card became the one on show, not from when
    /// the request arrived, since it may have waited behind another. Allow still asks for Touch ID where the card would.
    private func answerFromAnywhere(allow: Bool) {
        guard let current = model.currentApproval, current.questions == nil,
              model.hasBeenOnShow(current.id, for: Self.answerKeyDelay) else { return }
        if allow {
            choose(current.id, .allow)
        } else if current.plan != nil {
            sendBack(current.id, "")
        } else {
            choose(current.id, .deny)
        }
    }

    private func sendBack(_ id: UUID, _ notes: String) {
        finish(id, .deny, message: notes)
    }

    private func finish(_ id: UUID, _ choice: ApprovalChoice, message: String?) {
        model.answer(id, choice, message: message)
        handBackKeyboardIfDone()
    }

    private func answerQuestion(_ id: UUID, _ index: Int) {
        model.answerQuestion(id, option: index)
        handBackKeyboardIfDone()
    }

    /// With nothing left to answer, hand the keyboard back to the terminal.
    private func handBackKeyboardIfDone() {
        if model.pending.isEmpty && model.questions.isEmpty {
            controllers.filter { !$0.state.pinned }.forEach { $0.giveBackFocus() }
        }
    }

    /// The notch lets go of the request (the app's or terminal's own prompt stays) and jumps to that session.
    private func answerInApp(_ id: UUID) {
        guard let approval = model.pending.first(where: { $0.id == id }) else { return }
        let sessionId = approval.payload.sessionId
        model.release(id)
        handBackKeyboardIfDone()
        jump(to: sessionId)
    }

    private func reply(to sessionId: String, _ text: String) {
        let context = model.session(sessionId)?.context
        let delivered = JumpBack.type(text, context: context)
        log(delivered ? "typed a reply into \(sessionId)" : "could not type a reply into \(sessionId)")
        controllers.forEach { $0.giveBackFocus() }
    }

    private func jump(to sessionId: String) {
        let approval = model.pending.first { $0.payload.sessionId == sessionId }
        let session = model.session(sessionId)
        let context = session?.context ?? approval?.context
        let cwd = session?.cwd ?? approval?.payload.cwd
        controllers.forEach { $0.state.pinned = false }
        let result = JumpBack.focus(context: context, cwd: cwd)
        log("jump back to \(sessionId): \(result)")
    }

    // MARK: Keyboard

    private func handleKey(_ event: NSEvent, _ controller: NotchPanelController) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let letter = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let escape: UInt16 = 53, returnKey: UInt16 = 36, enter: UInt16 = 76
        let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126

        if event.keyCode == escape {
            close(controller)
            return true
        }
        // On the Clipboard page a text view left over from Tasks or Notes must not keep the keys: the list needs them.
        if controller.mode == .dashboard, controller.state.page == .clipboard, controller.panel.firstResponder is NSTextView {
            controller.panel.makeFirstResponder(nil)
        }
        // A card that has just replaced an open Clipboard page ignores list keys for a moment.
        if controller.mode == .approval || controller.mode == .question, let tookOver = controller.state.cardTookOverAt,
           Date().timeIntervalSince(tookOver) < 0.7, modifiers.isEmpty,
           Int(letter) != nil || event.keyCode == returnKey || event.keyCode == enter {
            return true
        }
        // Typing in a text field (plan notes, a reply): its keys are text, not shortcuts. ⌘A there selects the text;
        // it must never approve.
        if controller.panel.firstResponder is NSTextView { return false }
        switch controller.mode {
        case .question:
            guard let current = model.currentQuestion else { return false }
            if modifiers.isEmpty, let digit = Int(letter), (1...current.options.count).contains(digit) {
                answerQuestion(current.id, digit - 1)
            } else if modifiers.isEmpty && (event.keyCode == left || event.keyCode == up) {
                model.selectQuestion(offset: -1)
            } else if modifiers.isEmpty && (event.keyCode == right || event.keyCode == down) {
                model.selectQuestion(offset: 1)
            } else {
                return false
            }
            return true
        case .approval:
            guard let current = model.currentApproval else { return false }
            if let questions = current.questions {
                return handleQuestionKey(event, current, questions, modifiers: modifiers, letter: letter)
            }
            if modifiers == .command && letter == "a" {
                choose(current.id, .allow)
            } else if modifiers == .command && letter == "n" {
                if current.plan != nil { sendBack(current.id, "") } else { choose(current.id, .deny) }
            } else if modifiers == .option && (letter == "a" || letter == "å") {
                choose(current.id, .alwaysAllow)
            } else if modifiers.isEmpty && (event.keyCode == left || event.keyCode == up) {
                model.selectPending(offset: -1)
            } else if modifiers.isEmpty && (event.keyCode == right || event.keyCode == down) {
                model.selectPending(offset: 1)
            } else {
                return false
            }
            return true
        case .dashboard:
            if modifiers == .command, let digit = Int(letter), controller.state.visiblePages.indices.contains(digit - 1) {
                controller.state.page = controller.state.visiblePages[digit - 1]
                return true
            }
            switch controller.state.page {
            case .sessions: break
            case .clipboard: return handleClipboardKey(event, controller, modifiers: modifiers, letter: letter)
            case .media: return handleMediaKey(event, modifiers: modifiers)
            case .today, .tasks, .notes, .pullRequests, .calendar: return false
            }
            let rows = model.sessions.count
            guard rows > 0 else { return false }
            // The list shows a window of rows; it follows the highlight.
            defer {
                let first = RowWindow.first(showing: min(controller.state.selectedRow, rows - 1), first: controller.state.firstRow,
                                            count: rows, size: DashboardView.maxRows)
                if controller.state.firstRow != first { controller.state.firstRow = first }
            }
            let space: UInt16 = 49
            if event.keyCode == space, modifiers.isEmpty {
                // Space peeks at the highlighted session, or closes the peek.
                let id = model.sessions[min(controller.state.selectedRow, rows - 1)].id
                controller.state.peekingAt = controller.state.peekingAt == id ? nil : id
            } else if event.keyCode == up {
                controller.state.selectedRow = max(0, controller.state.selectedRow - 1)
            } else if event.keyCode == down {
                controller.state.selectedRow = min(rows - 1, controller.state.selectedRow + 1)
            } else if event.keyCode == returnKey || event.keyCode == enter {
                jump(to: model.sessions[min(controller.state.selectedRow, rows - 1)].id)
            } else {
                return false
            }
            return true
        case .toast, .closed:
            return false
        }
    }

    /// Keys on the Clipboard page: a number copies that row, Return the highlighted one, arrows move, ⌘⌫ removes.
    /// All of them count as handled even on an empty list, so macOS doesn't beep.
    /// Space plays or pauses, ← and → skip, while the Media page has the keyboard.
    private func handleMediaKey(_ event: NSEvent, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard modifiers.isEmpty || modifiers == [.function] || modifiers == [.numericPad, .function] else { return false }
        switch event.keyCode {
        case 49: media.send(.playPause)
        case 123: media.send(.previous)
        case 124: media.send(.next)
        default: return false
        }
        return true
    }

    private func handleClipboardKey(_ event: NSEvent, _ controller: NotchPanelController, modifiers: NSEvent.ModifierFlags, letter: String) -> Bool {
        let returnKey: UInt16 = 36, enter: UInt16 = 76, delete: UInt16 = 51, down: UInt16 = 125, up: UInt16 = 126
        let key: ClipboardKey
        if modifiers.isEmpty, let digit = Int(letter), (1...ClipboardKeys.visibleRows).contains(digit) {
            key = .digit(digit)
        } else if modifiers.isEmpty, event.keyCode == returnKey || event.keyCode == enter {
            key = .pick
        } else if modifiers.isEmpty, event.keyCode == up {
            key = .up
        } else if modifiers.isEmpty, event.keyCode == down {
            key = .down
        } else if modifiers == .command, event.keyCode == delete {
            key = .remove
        } else {
            return false
        }
        let cursor = controller.state.clipboardCursor
        let moved = applyClipboardEffect(ClipboardKeys.press(key, cursor: cursor, count: clipboard.entries.count), cursor: cursor)
        if moved != controller.state.clipboardCursor { controller.state.clipboardCursor = moved }
        return true
    }

    /// Keys on a card of Claude's questions: numbers pick, Return moves on or sends, Tab changes question.
    private func handleQuestionKey(_ event: NSEvent, _ current: PendingApproval, _ questions: [ClaudeQuestion],
                                   modifiers: NSEvent.ModifierFlags, letter: String) -> Bool {
        let returnKey: UInt16 = 36, enter: UInt16 = 76, tab: UInt16 = 48
        let left: UInt16 = 123, right: UInt16 = 124
        let page = model.draft(for: current.id)?.page ?? 0
        if modifiers.isEmpty, let digit = Int(letter), digit >= 1, questions.indices.contains(page), digit <= questions[page].options.count {
            model.pickOption(current.id, digit - 1)
        } else if event.keyCode == returnKey || event.keyCode == enter {
            model.advanceQuestions(current.id)
        } else if event.keyCode == tab {
            model.showQuestion(current.id, modifiers.contains(.shift) ? page - 1 : (page + 1) % questions.count)
        } else if modifiers.isEmpty && event.keyCode == left {
            model.selectPending(offset: -1)
        } else if modifiers.isEmpty && event.keyCode == right {
            model.selectPending(offset: 1)
        } else {
            return false
        }
        handBackKeyboardIfDone()
        return true
    }

    private func installHotKey() {
        let shortcut = HotKey.openNotch
        hotKey = HotKey(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers) { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.toggleNotch() } }
        }
        if hotKey == nil { log("could not register \(shortcut.label); another app may own it") }
        let focusShortcut = HotKey.focus
        focusHotKey = HotKey(keyCode: focusShortcut.keyCode, modifiers: focusShortcut.modifiers) { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.focus.toggle() } }
        }
        if focusHotKey == nil { log("could not register \(focusShortcut.label); another app may own it") }
        let clipboardShortcut = HotKey.clipboard
        clipboardHotKey = HotKey(keyCode: clipboardShortcut.keyCode, modifiers: clipboardShortcut.modifiers) { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.toggleClipboard() } }
        }
        if clipboardHotKey == nil { log("could not register \(clipboardShortcut.label); another app may own it") }
    }

    // MARK: Hover

    private static let scrollRowPoints: CGFloat = 24
    /// Scroll travel not yet turned into a row.
    private var scrollCarry: CGFloat = 0

    private func installMouseTracking() {
        // Mouse-up too: a notch kept open during a drag closes once the button is let go.
        let moved: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: moved, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.trackMouse() }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: moved, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.trackMouse() }
            return event
        }) {
            monitors.append(local)
        }
        // The scroll wheel moves a session list that is longer than fits.
        if let scroll = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.scrollSessions(event) }
            return event
        }) {
            monitors.append(scroll)
        }
        // A click in another app closes a notch opened with the shortcut.
        if let clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.controllers.forEach { $0.state.pinned = false } }
        }) {
            monitors.append(clicks)
        }
    }

    /// One row for every `scrollRowPoints` of wheel or trackpad travel, on the panel under the pointer.
    private func scrollSessions(_ event: NSEvent) {
        let count = model.sessions.count
        guard count > DashboardView.maxRows,
              let controller = controllers.first(where: { $0.state.mode == .dashboard && $0.state.page == .sessions && $0.stayZone.contains(NSEvent.mouseLocation) })
        else { return }
        scrollCarry += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
        let rows = Int(scrollCarry / Self.scrollRowPoints)
        guard rows != 0 else { return }
        scrollCarry -= CGFloat(rows) * Self.scrollRowPoints
        let first = RowWindow.clamp(first: controller.state.firstRow - rows, count: count, size: DashboardView.maxRows)
        if controller.state.firstRow != first { controller.state.firstRow = first }
    }

    /// Opens a panel after the pointer rests on it briefly, and closes it a moment after the pointer leaves.
    private func trackMouse() {
        let point = NSEvent.mouseLocation
        for controller in controllers {
            controller.updateClickThrough(pointer: point)
            let key = ObjectIdentifier(controller)
            let inside = isPointer(point, inside: controller)
            guard inside != controller.state.hovered else {
                hoverWork[key]?.cancel()
                hoverWork[key] = nil
                continue
            }
            guard hoverWork[key] == nil else { continue }
            let work = DispatchWorkItem { [weak self, weak controller] in
                MainActor.assumeIsolated {
                    self?.hoverWork[key] = nil
                    guard let self, let controller, self.isPointer(NSEvent.mouseLocation, inside: controller) == inside else { return }
                    controller.state.hovered = inside
                }
            }
            hoverWork[key] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + (inside ? 0.12 : 0.35), execute: work)
        }
    }

    private func isPointer(_ point: NSPoint, inside controller: NotchPanelController) -> Bool {
        guard controller.state.hovered else { return controller.enterZone.contains(point) }
        // While a mouse button is down an open notch stays open: a clip being dragged out of it, or a file dragged
        // onto it that wandered off the edge, must not lose its notch mid-drag.
        return controller.stayZone.contains(point) || NSEvent.pressedMouseButtons & 1 != 0
    }

    // MARK: Server

    private func startServer() {
        let path = MastheadPaths.socketPath
        let server = HookServer(path: path, model: model, acceptsTestCommands: Self.testMode)
        server.statusText = { [weak self] in self?.statusText() ?? "" }
        server.setExpanded = { [weak self] on in self?.controllers.forEach { $0.state.pinned = on } }
        server.snapshot = { [weak self] folder in self?.snapshot(into: folder) ?? "" }
        server.windowSnapshot = { [weak self] name, folder, done in self?.captureWindow(name, into: folder, done: done) ?? done("") }
        server.dropFiles = { [weak self] paths in self?.addFiles(paths.map { URL(fileURLWithPath: $0) }) }
        server.tasks = { [weak self] in self?.tasks }
        server.debugTasks = { [weak self] verb, argument in self?.debugTasks(verb, argument) ?? "no app" }
        server.debugFocus = { [weak self] verb, argument in self?.debugFocus(verb, argument) ?? "no app" }
        server.debugClipboard = { [weak self] verb, argument in self?.debugClipboard(verb, argument) ?? "no app" }
        do {
            try server.start()
            self.server = server
            log("listening on \(path)")
            if !Self.testMode { linkHelper() }
        } catch {
            log("could not start: \(error)")
            let alert = NSAlert()
            alert.messageText = "Masthead could not start"
            alert.informativeText = "\(error)"
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    /// Keeps the link in the support folder pointed at this copy's notch-hook. Only ever replaces a link.
    private func linkHelper() {
        let link = MastheadPaths.helperLink.path
        let files = FileManager.default
        // Not while macOS runs a downloaded copy from its temporary place: that path is gone after a restart.
        guard !Self.hookPath.contains("/AppTranslocation/") else { return }
        if (try? files.destinationOfSymbolicLink(atPath: link)) == Self.hookPath { return }
        if let type = (try? files.attributesOfItem(atPath: link))?[.type] as? FileAttributeType {
            guard type == .typeSymbolicLink else { return }
            try? files.removeItem(atPath: link)
        }
        try? files.createSymbolicLink(atPath: link, withDestinationPath: Self.hookPath)
    }

    /// For the test scripts. The first line stays "pending=N". The real app answers with counts only: any program
    /// of this user can ask, and prompts, task titles, meeting names and file names are not theirs to read.
    private func statusText() -> String {
        var lines = ["pending=\(model.pending.count)", "pid=\(getpid())", "testMode=\(Self.testMode)"]
        lines.append("sessions=\(model.sessions.count)")
        guard Self.testMode else {
            lines.append("questions=\(model.questions.count)")
            return lines.joined(separator: "\n")
        }
        lines += model.sessions.map { session in
            var line = "session \(session.id) \(session.project) \(session.status.label) agent=\(session.agent.rawValue) last=\(session.lastMessage ?? "-")"
            if let progress = session.progress { line += " progress=\(progress.percent.map { "\($0.rounded(.towardZero).wholeNumber)%" } ?? "-"):\(progress.message)" }
            if let cost = session.costUsd { line += String(format: " cost=%.2f", cost) }
            if let peek = session.peek { line += " plan=\(peek.done)/\(peek.steps.count) current=\((peek.current?.title ?? "-").replacingOccurrences(of: " ", with: "_")) replied=\(peek.lastReply != nil)\(peek.recentSteps.last.map { " steps=\(peek.recentSteps.count) step=\($0.label.replacingOccurrences(of: " ", with: "_"))" } ?? "")" }
            line += " fails=\(session.failedCommands) tty=\(session.context?.tty ?? "-") app=\(session.context?.bundleIdentifier ?? session.context?.termProgram ?? "-") desktop=\(session.context?.hostSessionId ?? "-") title=\(session.appTitle ?? "-")"
            return line
        }
        if let approval = model.currentApproval {
            lines.append("card \(approval.agent.rawValue) \(approval.payload.toolName) title=\(approval.summary.title.replacingOccurrences(of: " ", with: "_")) questions=\(approval.questions?.count ?? 0) jump=\((JumpBack.appName(context: approval.context) ?? "-").replacingOccurrences(of: " ", with: "_")) fields=\(approval.summary.fields.count) risk=\(approval.risk.level) reason=\(approval.risk.reason) diff=\(approval.diff?.count ?? 0) always=\(approval.alwaysAllowText ?? "-") touchid=\(preferences.needsTouchID(approval)) cut=\(approval.hidesText) unfolded=\(model.isUnfolded(approval.id)) plan=\(approval.plan != nil)\(approval.collisionNote.map { " collision=\($0)" } ?? "")")
        }
        lines.append("questions=\(model.questions.count)")
        if let question = model.currentQuestion {
            lines.append("question \(question.agent.rawValue) \(question.project): \(question.question) options=\(question.options.joined(separator: "|"))")
        }
        lines.append("awake=\(keepAwake.isHeld) activeWork=\(model.hasActiveWork)")
        if let session = focus.session {
            lines.append("focus=\(session.isPaused ? "paused" : "running") left=\(FocusText.clock(session.remaining())) planned=\(Int(session.plannedSeconds / 60)) held=\(focus.held.joined(separator: ",")) sound=\(preferences.focusSound.rawValue)")
        } else {
            lines.append("focus=off sound=\(preferences.focusSound.rawValue)")
        }
        lines.append("tasks=\(tasks.items.count) access=\(tasks.access.rawValue) notes=\((tasks.notes as NSString).length) pages=\(controllers.map(\.state.page.rawValue).joined(separator: ",")) rail=\(preferences.visiblePages.map(\.rawValue).joined(separator: ","))")
        lines += tasks.items.map { "task \($0.title) | \(TaskSchedule.label($0, twentyFourHour: true) ?? "-") | \($0.notes.map(firstLine) ?? "-")" }
        lines.append("clips=\(model.clips.count) watching=\(clipWatcher.folder?.path ?? "-") cannotRead=\(model.screenshotFolderProblem ?? "-")")
        lines += model.clips.map { "clip \($0.kind.rawValue) \($0.name)" }
        if let forecast = model.forecastText { lines.append("forecast \(forecast)") }
        lines.append("codexRules=\(preferences.codexRules.map(\.label).joined(separator: "|"))")
        if let toast = model.toast { lines.append("toast \(toast.kind) \(toast.title)") }
        if let usage = model.usage {
            lines.append("usage 5h=\(usage.fiveHour.map { "\($0.usedPercent)" } ?? "-") 7d=\(usage.sevenDay.map { "\($0.usedPercent)" } ?? "-")")
        }
        lines.append("alerts=\(model.alertLog.entries.count) unseen=\(model.alertLog.unseenCount) firstRow=\(controllers.first?.state.firstRow ?? 0)")
        if Self.testMode { lines += model.alertLog.entries.map { "alert \($0.alert.title)" } }
        let snapshot = pullRequests.snapshot
        lines.append("prs=\(pullRequests.state) mine=\(snapshot?.mine.count ?? 0) review=\(snapshot?.toReview.count ?? 0) blocked=\(snapshot?.blockedOrgs.joined(separator: ",") ?? "-") attention=\(pullRequests.attentionCount)")
        if Self.testMode {
            lines += (snapshot?.mine ?? []).map { "pr \($0.shortName) checks=\($0.checks.rawValue) review=\($0.review.rawValue) comments=\($0.comments)" }
        }
        lines.append("clipboard=\(clipboard.entries.count) watching=\(clipboard.watching.rawValue) access=\(clipboard.access.rawValue) board=\(AppPasteboard.name) skipped=\(clipboard.lastSkip?.rawValue ?? "-")")
        // What was copied is listed only in a test copy: any program of this user can ask the real app for its status.
        if Self.testMode {
            lines += clipboard.entries.enumerated().map { "copy \($0.offset + 1) \($0.element.kind.rawValue) \($0.element.title)\($0.element.detail.isEmpty ? "" : " | \($0.element.detail)")" }
        }
        lines.append("hooks=\(hookProblems.isEmpty ? "ok" : hookProblems.map(\.message).joined(separator: " | "))")
        lines += controllers.map(\.statusLine)
        lines.append(ClosedContent(app: model, focusing: focus.isActive).statusLine)
        return lines.joined(separator: "\n")
    }

    /// Test commands for tasks and notes: add TEXT, done TITLE, snooze TITLE, remind TITLE, page NAME, notes TEXT,
    /// note-to-task OFFSET, peek SESSION, preview-clip [off], hide PAGE, show PAGE, press-allow. A test copy only:
    /// the server refuses every debug-* command in the real app.
    private func debugTasks(_ verb: String, _ argument: String) -> String {
        let task = tasks.items.first { $0.title == argument }
        switch verb {
        case "add": return tasks.add(argument).map { "added \($0.title)" } ?? "not added"
        case "done": task.map { tasks.complete($0.id) }
        case "snooze": task.map { tasks.snooze($0.id, minutes: 10) }
        case "remind": task.map { model.showReminder($0) }
        case "page":
            // The real app never opens the Clipboard page for a test command: any program of this user can send one.
            guard let page = NotchPage(rawValue: argument), Self.testMode || page != .clipboard else { return "test copy only" }
            controllers.forEach { $0.state.page = page }
        case "calendar":
            // Reads the test copy's calendar file again; "access" says what the page sees.
            calendar.reload()
            return "events=\(calendar.events.count) next=\(calendar.upNext?.title ?? "-") join=\(calendar.upNext?.joinURL?.host ?? "-")"
        case "media":
            // media "Title|Artist|playing", media off, or media press playpause|next|previous.
            guard Self.testMode else { return "test copy only" }
            if argument == "off" {
                media.inject(nil, player: .spotify)
            } else if argument.hasPrefix("press ") {
                let names: [String: NowPlaying.Command] = ["playpause": .playPause, "next": .next, "previous": .previous]
                guard let command = names[String(argument.dropFirst(6))] else { return "press playpause|next|previous" }
                media.send(command)
            } else {
                let parts = argument.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                media.inject(NowPlaying(player: .spotify, state: parts.count > 2 && parts[2] == "paused" ? .paused : .playing, title: parts[0],
                                        artist: parts.count > 1 ? parts[1] : nil, album: "Test album", duration: 200, position: 30), player: .spotify)
            }
            return "media=\(media.playing.map { "\($0.title)|\($0.state.rawValue)" } ?? "-") last=\(media.lastCommand ?? "-")"
        case "hide", "show":
            // Settings → Notch pages without clicks; a test copy keeps its own settings.
            guard Self.testMode else { return "test copy only" }
            guard let page = NotchPage(rawValue: argument) else { return "no such page" }
            preferences.setPage(page, shown: verb == "show")
            return "rail=" + preferences.visiblePages.map(\.rawValue).joined(separator: ",")
        case "press-allow":
            // The same call as the Allow button and the answer keys, so what stands before an allow can be checked:
            // a card that hides text unfolds first, and a card only just on show is not answered.
            guard let current = model.currentApproval else { return "nothing is waiting" }
            guard !preferences.needsTouchID(current) else { return "touch id" }
            let wasUnfolded = model.isUnfolded(current.id)
            choose(current.id, .allow)
            if !model.pending.contains(where: { $0.id == current.id }) { return "allowed" }
            return !wasUnfolded && model.isUnfolded(current.id) ? "unfolded" : "too soon"
        case "film-page":
            // "PAGE FOLDER": turns to that page and takes a picture of the open notch every 16 ms for half a second,
            // to see whether the shape ever trails its content. The pictures are written once the filming is over,
            // so saving them doesn't hold up what is being filmed.
            let parts = argument.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2, let page = NotchPage(rawValue: parts[0]), let controller = controllers.first else { return "film-page PAGE FOLDER" }
            let folder = parts[1]
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            var frames: [(Int, NSImage)] = []
            let started = Date()
            controller.state.page = page
            for index in 0..<32 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.016 * Double(index)) {
                    MainActor.assumeIsolated {
                        if let image = controller.frameImage(height: 720) { frames.append((Int(Date().timeIntervalSince(started) * 1000), image)) }
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MainActor.assumeIsolated {
                    for (index, frame) in frames.enumerated() {
                        _ = Capture.writePNG(frame.1, to: (folder as NSString).appendingPathComponent(String(format: "page-%02d-%04dms.png", index, frame.0)))
                    }
                }
            }
            return "ok"
        case "rows": controllers.forEach { $0.state.firstRow = Int(argument) ?? 0 }
        case "notes": tasks.notes = argument.replacingOccurrences(of: "\\n", with: "\n")
        case "note-to-task": return Int(argument).flatMap { tasks.noteLineToTask(at: $0) }.map { "added \($0.title)" } ?? "no task"
        case "update":
            // As if GitHub had named this version as the newest release; "by-hand VERSION" is the menu's own look.
            let byHand = argument.hasPrefix("by-hand ")
            let version = byHand ? String(argument.dropFirst("by-hand ".count)) : argument
            updates.found(UpdateCheck.Release(version: version, page: UpdateCheck.releasesPage), reached: true, byHand: byHand, current: "0.1.0")
            return updates.available.map { "newer \($0.version)" } ?? "not newer"
        case "prs":
            // Looks again; a test copy reads its answer file, the real app asks GitHub.
            pullRequests.refresh()
            return "ok"
        case "peek":
            // Opens the peek under that session's row (for pictures; the notch must be open).
            controllers.forEach { $0.state.peekingAt = argument.isEmpty ? nil : argument }
            return "ok"
        case "preview-clip":
            // Opens the large preview of the newest clip, as resting the pointer on its tile does (for pictures).
            let id = argument == "off" ? nil : model.clips.first?.id
            controllers.forEach { $0.state.previewingClip = id }
            return id == nil && argument != "off" ? "no clips" : "ok"
        default: return "unknown: \(verb)"
        }
        return verb == "page" || verb == "notes" || task != nil ? "ok" : "no task called \(argument)"
    }

    /// Test commands for the clipboard history, on a test copy's private board only: copies made as another app
    /// would make them, picks, keys, the settings, macOS's answer and the clock.
    private func debugClipboard(_ verb: String, _ argument: String) -> String {
        guard Self.testMode else { return "test copy only" }
        let board = AppPasteboard.board
        let parts = argument.split(separator: " ", maxSplits: 1).map(String.init)
        let rest = parts.count > 1 ? parts[1] : ""
        func otherAppCopies(_ fill: (NSPasteboardItem) -> Void) {
            let item = NSPasteboardItem()
            fill(item)
            board.clearContents()
            board.writeObjects([item])
        }
        func row(_ text: String) -> ClipboardEntry? {
            Int(text).flatMap { clipboard.entries.indices.contains($0 - 1) ? clipboard.entries[$0 - 1] : nil }
        }
        switch verb {
        case "put":
            otherAppCopies { $0.setString(argument, forType: .string) }
            return "ok"
        case "copy":
            otherAppCopies { $0.setString(argument, forType: .string) }
        case "copy-rich":
            otherAppCopies {
                $0.setString(argument, forType: .string)
                let styled = NSAttributedString(string: argument)
                if let rtf = styled.rtf(from: NSRange(location: 0, length: styled.length), documentAttributes: [:]) { $0.setData(rtf, forType: .rtf) }
            }
        case "copy-url":
            otherAppCopies { $0.setString(argument, forType: NSPasteboard.PasteboardType(ClipboardRules.urlType)) }
        case "copy-file":
            board.clearContents()
            board.writeObjects(argument.split(separator: " ").map { URL(fileURLWithPath: String($0)) as NSURL })
        case "copy-picture":
            guard let data = FileManager.default.contents(atPath: argument) else { return "no such file" }
            let type = UTType(filenameExtension: (argument as NSString).pathExtension)?.identifier ?? "public.png"
            otherAppCopies { $0.setData(data, forType: NSPasteboard.PasteboardType(type)) }
        case "copy-marked":
            otherAppCopies {
                $0.setString(rest, forType: .string)
                $0.setString("", forType: NSPasteboard.PasteboardType(parts.first ?? ""))
            }
        case "copy-from":
            clipboard.frontAppOverride = parts.first
            otherAppCopies { $0.setString(rest, forType: .string) }
        case "own":
            OwnPasteboard.write { $0.setString(argument, forType: .string) }
        case "copy-clip":
            // The same call as a click on a clip in the Clips strip.
            guard let number = Int(argument), model.clips.indices.contains(number - 1) else { return "no such clip" }
            copy(model.clips[number - 1], announce: false)
        case "again":
            guard let entry = row(argument) else { return "no such row" }
            copyClipboardEntry(entry.id)
            return "ok"
        case "press":
            let key: ClipboardKey? = ["up": .up, "down": .down, "return": .pick, "remove": .remove][argument] ?? Int(argument).map { .digit($0) }
            guard let key else { return "unknown key" }
            let effect = ClipboardKeys.press(key, cursor: testClipboardCursor, count: clipboard.entries.count)
            testClipboardCursor = applyClipboardEffect(effect, cursor: testClipboardCursor)
            return "\(effect)"
        case "remove":
            guard let entry = row(argument) else { return "no such row" }
            clipboard.remove(entry.id)
            return "ok"
        case "clear":
            clipboard.clear()
            testClipboardCursor = ClipboardCursor()
            return "ok"
        case "pause", "enabled":
            if verb == "pause" { preferences.clipboardPaused = argument == "on" } else { preferences.clipboardEnabled = argument == "on" }
            clipboard.update(enabled: preferences.clipboardEnabled, paused: preferences.clipboardPaused)
            return "ok"
        case "access":
            clipboard.accessOverride = ClipboardAccess(rawValue: argument)
            clipboard.refreshAccess()
            return "ok"
        case "clock":
            clipboard.clockOffset += Double(argument) ?? 0
        case "board":
            let types = ClipboardReader.types(board).joined(separator: ",")
            let files = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).count
            let bytes = (board.pasteboardItems ?? []).flatMap { item in item.types.map { item.data(forType: $0)?.count ?? 0 } }.max() ?? 0
            return "types=\(types) files=\(files) biggest=\(bytes) text=\(board.string(forType: .string) ?? "-")"
        case "open":
            toggleClipboard()
            return "ok"
        case "release":
            board.releaseGlobally()
            return "ok"
        default:
            return "unknown: \(verb)"
        }
        clipboard.check()
        return "ok"
    }

    /// ⌃⌥V: opens the notch on the Clipboard page with the keyboard; again closes it. While a permission request or a
    /// question is waiting it does nothing, so a number pressed right after can never answer a card by mistake.
    private func toggleClipboard() {
        guard model.pending.isEmpty, model.questions.isEmpty else {
            log("clipboard: \(HotKey.clipboard.label) ignored while a request or question is waiting")
            return
        }
        guard let controller = controllerUnderMouse() else { return }
        if controller.state.pinned, controller.panel.isKeyWindow, controller.state.page == .clipboard {
            close(controller)
            return
        }
        clipboard.refreshAccess()
        clipboard.check()
        controller.panel.makeFirstResponder(nil)
        if controller.state.clipboardCursor != ClipboardCursor() { controller.state.clipboardCursor = ClipboardCursor() }
        openNotch(page: .clipboard)
    }

    /// Test commands for the focus timer: start MINUTES, pause, resume, add, end, finish (as if time ran out),
    /// open (shows the focus controls).
    private func debugFocus(_ verb: String, _ argument: String) -> String {
        switch verb {
        case "start": focus.start(minutes: Int(argument) ?? 25)
        case "pause": focus.pause()
        case "resume": focus.resume()
        case "add": focus.addFive()
        case "end": focus.end()
        case "finish": focus.end(finished: true)
        case "open": controllers.forEach { $0.state.focusOpen = argument != "off" }
        default: return "unknown: \(verb)"
        }
        return "ok"
    }

    private func snapshot(into folder: String) -> String {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        // What was copied is pictured only in a test copy, for the same reason the status lines list it only there.
        let shown = controllers.filter { Self.testMode || $0.state.page != .clipboard }
        return shown.flatMap { $0.snapshot(into: folder) }.joined(separator: "\n")
    }

    /// Shows a window behind the current app (no focus taken), saves a picture once it has drawn, then hides it.
    /// The Setup picture includes the install preview for the real settings file; nothing is written.
    private func captureWindow(_ name: String, into folder: String, done: @escaping @MainActor (String) -> Void) {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        if name.hasPrefix("film") {
            let wantsPill = name == "film-pill"
            guard let controller = controllers.first(where: { ($0.state.style == .pill) == wantsPill }) else { return done("") }
            guard Self.testMode || controller.state.page != .clipboard else { return done("") }
            return film(controller, into: folder, done: done)
        }
        let window: NSWindow?
        switch name {
        case "setup", "setup-codex-hooks", "setup-codex-tools", "setup-claude-app":
            if setupWindow == nil { setupWindow = makeWindow(title: "Masthead Setup", view: SetupView(model: setupModel)) }
            let targets: [String: SetupModel.Target] = ["setup-codex-hooks": .codexHooks, "setup-codex-tools": .codexMCP, "setup-claude-app": .claudeApp]
            setupModel.select(targets[name] ?? .claude)
            setupModel.refresh()
            setupModel.previewInstall()
            window = setupWindow
        case "settings", "settings-pages":
            if settingsWindow == nil {
                settingsWindow = makeWindow(title: "Masthead Settings", view: SettingsView(preferences: preferences, model: model, clipboard: clipboard,
                                                                                             openSetup: { [weak self] in self?.showSetup() },
                                                                                             startTab: name == "settings-pages" ? "Notch pages" : nil))
            }
            window = settingsWindow
        case "wrapup":
            if wrapUpWindow == nil {
                wrapUpWindow = makeWindow(title: "Masthead Wrap-up", view: WrapUpView(model: model))
                wrapUpWindow?.styleMask.insert(.resizable)
            }
            window = wrapUpWindow
        case "activity":
            if activityWindow == nil {
                activityWindow = makeWindow(title: "Masthead Activity", view: ActivityView(log: model.activity))
                activityWindow?.styleMask.insert(.resizable)
            }
            window = activityWindow
        default:
            window = nil
        }
        guard let window else { return done("") }
        let wasVisible = window.isVisible
        window.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            MainActor.assumeIsolated {
                let path = (folder as NSString).appendingPathComponent("\(name).png")
                let saved = Capture.window(window).map { Capture.writePNG($0, to: path) } ?? false
                if !wasVisible { window.orderOut(nil) }
                if name == "setup" { self?.setupModel.preview = nil }
                done(saved ? path : "")
            }
        }
    }

    /// Films the panel opening and closing: a picture every 30 ms for 600 ms each way.
    private func film(_ controller: NotchPanelController, into folder: String, done: @escaping @MainActor (String) -> Void) {
        let step = 0.03
        let count = 20
        func shoot(_ prefix: String, _ index: Int) {
            if let image = controller.frameImage() {
                _ = Capture.writePNG(image, to: (folder as NSString).appendingPathComponent(String(format: "%@-%02d.png", prefix, index)))
            }
        }
        controller.state.pinned = true
        for index in 0..<count {
            DispatchQueue.main.asyncAfter(deadline: .now() + step * Double(index)) { MainActor.assumeIsolated { shoot("open", index) } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + step * Double(count) + 0.1) {
            MainActor.assumeIsolated {
                controller.state.pinned = false
                for index in 0..<count {
                    DispatchQueue.main.asyncAfter(deadline: .now() + step * Double(index)) { MainActor.assumeIsolated { shoot("close", index) } }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + step * Double(count) + 0.1) { MainActor.assumeIsolated { done(folder) } }
            }
        }
    }

    // MARK: Menu bar

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "binoculars", accessibilityDescription: "Masthead")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: model.summaryLine, action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(item("Open the Notch", #selector(menuOpenNotch), key: "", hint: HotKey.openNotch.label))
        let setupTitle = hookProblems.contains { $0.breaksApprovals } ? "Set Up Claude Code… (not set up)" : hookProblems.isEmpty ? "Set Up Claude Code…" : "Set Up Claude Code… (check)"
        menu.addItem(item(setupTitle, #selector(menuSetup)))
        menu.addItem(item("Clipboard History", #selector(menuClipboard), key: "", hint: HotKey.clipboard.label))
        menu.addItem(item("Activity Log…", #selector(menuActivity)))
        menu.addItem(item("Today's Wrap-up…", #selector(menuWrapUp)))
        menu.addItem(item("Settings…", #selector(menuSettings), key: ","))
        if let update = updates.available {
            menu.addItem(item("Download Masthead \(update.version)…", #selector(menuDownloadUpdate)))
        } else if UpdatesModel.currentVersion != nil {
            menu.addItem(item("Check for Updates…", #selector(menuCheckForUpdates)))
        }
        let sounds = item("Play Sounds", #selector(menuToggleSounds))
        sounds.state = model.soundsOn ? .on : .off
        menu.addItem(sounds)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Masthead", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    private func item(_ title: String, _ action: Selector, key: String = "", hint: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: hint.map { "\(title)    \($0)" } ?? title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func menuOpenNotch() {
        toggleNotch()
    }

    @objc private func menuCheckForUpdates() {
        updates.look(byHand: true)
    }

    @objc private func menuDownloadUpdate() {
        updates.openDownloadPage()
    }

    @objc private func menuClipboard() {
        toggleClipboard()
    }

    @objc private func menuSetup() {
        showSetup()
    }

    @objc private func menuActivity() {
        showActivity()
    }

    @objc private func menuWrapUp() {
        showWrapUp()
    }

    @objc private func menuSettings() {
        showSettings()
    }

    @objc private func menuToggleSounds() {
        model.soundsOn.toggle()
    }

    // MARK: Windows

    private func showSetup() {
        controllers.forEach { $0.state.pinned = false }
        if setupWindow == nil {
            setupWindow = makeWindow(title: "Masthead Setup", view: SetupView(model: setupModel))
        }
        setupModel.refresh()
        present(setupWindow)
    }

    private func showSettings() {
        if settingsWindow == nil {
            settingsWindow = makeWindow(title: "Masthead Settings", view: SettingsView(preferences: preferences, model: model, clipboard: clipboard,
                                                                                         openSetup: { [weak self] in self?.showSetup() }))
        }
        present(settingsWindow)
    }

    private func showWrapUp() {
        controllers.forEach { $0.state.pinned = false }
        model.dismissToast()
        if wrapUpWindow == nil {
            wrapUpWindow = makeWindow(title: "Masthead Wrap-up", view: WrapUpView(model: model))
            wrapUpWindow?.styleMask.insert(.resizable)
        }
        present(wrapUpWindow)
    }

    private func showActivity() {
        if activityWindow == nil {
            activityWindow = makeWindow(title: "Masthead Activity", view: ActivityView(log: model.activity))
            activityWindow?.styleMask.insert(.resizable)
        }
        present(activityWindow)
    }

    private func makeWindow<V: View>(title: String, view: V) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }

    private func present(_ window: NSWindow?) {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
