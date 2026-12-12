import AppKit
import Combine
import MastheadCore
import SwiftUI

/// A borderless, transparent panel that floats over the menu bar, on every Space and over full-screen apps,
/// and takes clicks without pulling focus away from the terminal. It never changes size: the black notch shape
/// inside it grows and shrinks, and clicks pass through everywhere outside that shape.
final class NotchPanel: NSPanel {
    /// Gets key presses first while the panel has focus; returns true when it used one.
    var keyHandler: ((NSEvent) -> Bool)?
    /// The panel takes the keyboard only when asked: a click on it or the shortcut. Otherwise launching the app,
    /// or a card appearing, would steal typing from the terminal.
    var allowsKey = false
    /// A click on the panel, before anything else handles it.
    var onMouseDown: (() -> Void)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        // The notch springs open by itself; macOS's own appear animation (a quick zoom) would only get in the way.
        animationBehavior = .none
        // So the pointer can be followed while it is over the shape (the window then takes mouse events).
        acceptsMouseMovedEvents = true
        ignoresMouseEvents = true
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    /// AppKit normally pushes windows below the menu bar; the notch panel has to sit in it.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            allowsKey = true
            onMouseDown?()
        }
        if event.type == .keyDown, let keyHandler, keyHandler(event) { return }
        super.sendEvent(event)
    }
}

/// Lets the first click on a button act, instead of only focusing the panel.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

extension NSScreen {
    /// The camera notch's size, or nil on screens without one (external screens, Intel Macs).
    var notchSize: CGSize? {
        guard safeAreaInsets.top > 0, let left = auxiliaryTopLeftArea, let right = auxiliaryTopRightArea else { return nil }
        let width = frame.width - left.width - right.width
        guard width > 0 else { return nil }
        return CGSize(width: width, height: safeAreaInsets.top)
    }
}

/// What one screen's panel shows, from most to least important.
enum NotchMode: String {
    /// A permission request; shown on every screen until answered.
    case approval
    /// A multiple-choice question from an agent (notch_ask); shown on every screen until answered.
    case question
    /// Sessions and usage; open while hovered or after the shortcut.
    case dashboard
    /// A short alert: finished, failed, waiting, limit.
    case toast
    case closed
}

/// The pages of the open notch.
enum NotchPage: String, CaseIterable {
    /// The overview: sessions, tasks and focus side by side.
    case today
    case sessions
    case tasks
    case notes
    case clipboard
    /// Pull requests: ⌘5.
    case pullRequests
    /// Today's and tomorrow's meetings: ⌘7.
    case calendar
    /// What Spotify or Music is playing: ⌘8.
    case media

    var title: String {
        switch self {
        case .today: return "Today"
        case .sessions: return "Sessions"
        case .tasks: return "Tasks"
        case .notes: return "Notes"
        case .clipboard: return "Clipboard"
        case .pullRequests: return "Pull requests"
        case .calendar: return "Calendar"
        case .media: return "Now playing"
        }
    }

    /// The pages on the rail when `hidden` are left out, in their usual order.
    static func visible(hiding hidden: Set<NotchPage>) -> [NotchPage] {
        allCases.filter { !hidden.contains($0) }
    }

    /// Reads the saved list, ignoring names this version doesn't know, and never hiding every page.
    static func hidden(from saved: [String]) -> Set<NotchPage> {
        let hidden = Set(saved.compactMap(NotchPage.init(rawValue:)))
        return visible(hiding: hidden).isEmpty ? [] : hidden
    }

    /// "⌘1–4", for the hint lines: as many numbers as pages on the rail.
    static func keysLabel(_ count: Int) -> String {
        count <= 1 ? "⌘1" : "⌘1–\(count)"
    }
}

/// The per-screen part of the notch: its shape, what it shows and whether it is held open.
@MainActor
final class ScreenState: ObservableObject {
    enum Style: String {
        case notch
        case pill
    }

    let style: Style
    /// The camera notch, or zero on a screen without one.
    let notchSize: CGSize
    /// Height the content leaves empty at the top so nothing hides behind the camera. Zero for the pill.
    var topInset: CGFloat { notchSize.height }
    /// Space between the top of the window and the shape: zero at the notch, a small gap for the pill.
    let topGap: CGFloat

    /// What the shape shows now. Set together with `shapeSize`, inside one animation, by the controller.
    @Published private(set) var mode: NotchMode = .closed
    /// The black shape's size; SwiftUI animates every change.
    @Published private(set) var shapeSize: CGSize

    @Published var hovered = false
    /// Opened with the shortcut: stays open, with keyboard focus, until Esc, the shortcut again or a click elsewhere.
    @Published var pinned = false
    /// The highlighted row in the session list, for the arrow keys.
    @Published var selectedRow = 0
    /// The first session row on show, when there are more sessions than fit.
    @Published var firstRow = 0
    /// The Recent alerts list is open (it opens by itself while it holds new ones).
    @Published var alertsOpen = false
    /// The panel has keyboard focus, so the shortcuts work.
    @Published var hasFocus = false
    /// The session whose reply box is open in the list, if any.
    @Published var replyingTo: String?
    /// The page the open notch shows; it stays until another is picked. The Clipboard page is a visit: when the
    /// notch closes it goes back to the page before, so a later hover (or a screen share) never opens on copied text.
    @Published var page: NotchPage = .today {
        didSet { if page == .clipboard, oldValue != .clipboard { returnPage = oldValue } }
    }
    var returnPage: NotchPage = .today
    /// The pages on the rail, from Settings → Notch pages. ⌘1, ⌘2… follow this order.
    @Published private(set) var visiblePages = NotchPage.allCases

    /// Follows Settings: a page that was just hidden gives way to the first one still on show. The Clipboard page
    /// stays reachable with its own shortcut even when hidden from the rail, as a visit.
    func showPages(_ pages: [NotchPage]) {
        guard !pages.isEmpty, pages != visiblePages else { return }
        visiblePages = pages
        if !pages.contains(returnPage) { returnPage = pages[0] }
        if page != .clipboard, !pages.contains(page) { page = pages[0] }
    }

    /// Opens a page if it is on the rail; a hidden page stays hidden.
    func open(_ page: NotchPage) {
        if visiblePages.contains(page) { self.page = page }
    }
    /// The session whose last reply and plan are open under its row.
    @Published var peekingAt: String?
    /// The clip whose large preview shows under the clip strip, while the pointer rests on its tile.
    @Published var previewingClip: UUID?
    /// The highlighted row and first row on show in the clipboard list.
    @Published var clipboardCursor = ClipboardCursor()
    /// When a request or question card last replaced an open Clipboard page that had the keyboard.
    var cardTookOverAt: Date?
    /// The focus controls under the page title are showing.
    @Published var focusOpen = false

    var expanded: Bool { hovered || pinned }

    init(screen: NSScreen) {
        if let notch = screen.notchSize {
            style = .notch
            notchSize = notch
            topGap = 0
            shapeSize = notch
        } else {
            style = .pill
            notchSize = .zero
            topGap = NotchPanelController.pillGap
            shapeSize = NotchPanelController.pillSize
        }
    }

    /// What the shape should show, given the app's state.
    func desiredMode(for app: AppModel) -> NotchMode {
        if !app.pending.isEmpty { return .approval }
        if !app.questions.isEmpty { return .question }
        if expanded { return .dashboard }
        if app.toast != nil { return .toast }
        return .closed
    }

    /// The closed notch (wider, with status marks, while sessions run or a focus timer counts down) or the pill,
    /// as wide as what it shows.
    func closedSize(_ content: ClosedContent) -> CGSize {
        switch style {
        case .notch: return CGSize(width: notchSize.width + 2 * content.earWidth, height: notchSize.height)
        case .pill: return CGSize(width: content.pillWidth, height: NotchPanelController.pillSize.height)
        }
    }

    func show(_ mode: NotchMode, size: CGSize) {
        if self.mode != mode { self.mode = mode }
        if shapeSize != size { shapeSize = size }
    }
}

/// What the views can ask the app to do.
struct NotchActions {
    var choose: (UUID, ApprovalChoice) -> Void
    /// Deny with notes, e.g. a plan sent back with what to change.
    var sendBack: (UUID, String) -> Void
    var jumpToSession: (String) -> Void
    var movePending: (Int) -> Void
    var answerQuestion: (UUID, Int) -> Void
    var moveQuestion: (Int) -> Void
    /// Types text into the session's terminal tab, then Return.
    var reply: (String, String) -> Void
    var canReply: (String) -> Bool
    var needsTouchID: (PendingApproval) -> Bool
    /// Shows a request in full on its card.
    var unfold: (UUID) -> Void
    var openSetup: () -> Void
    var openWrapUp: () -> Void
    /// Puts the clip on the clipboard; true also says so in the notch (after a click on the new-clip alert).
    var copyClip: (Clip, Bool) -> Void
    var revealClip: (Clip) -> Void
    var removeClip: (UUID) -> Void
    var clearClips: () -> Void
    /// Files dropped on the notch.
    var dropFiles: ([NSItemProvider]) -> Void
    /// Claude's own questions: pick an option on the question on show, type an answer, change question, send.
    var pickOption: (UUID, Int) -> Void
    var setOtherAnswer: (UUID, String) -> Void
    var showQuestion: (UUID, Int) -> Void
    var advanceQuestions: (UUID) -> Void
    /// Leaves a request to the app or terminal it came from (its own prompt stays) and jumps there.
    var answerInApp: (UUID) -> Void
    /// Opens the notch on the Sessions page, e.g. after a focus session to see what waited.
    var openNotch: () -> Void
    /// Clipboard history: put an entry back on the clipboard, pause or resume keeping copies, switch it on.
    var copyClipboardEntry: (UUID) -> Void
    var setClipboardPaused: (Bool) -> Void
    var turnOnClipboard: () -> Void
    /// Opens a pull request in the browser and hands the keyboard back.
    var openPullRequest: (URL) -> Void
    var turnOnPullRequests: () -> Void
}

/// One panel on one screen: the notch shape on a notched screen, a pill everywhere else.
@MainActor
final class NotchPanelController {
    /// Request and question cards.
    nonisolated static let openWidth: CGFloat = 480
    /// Room for a page of the open notch: Today's three cards side by side, so every page gets it.
    nonisolated static let pageWidth: CGFloat = 640
    /// The page icons down the left of the open notch.
    nonisolated static let railWidth: CGFloat = 52
    /// The open notch, the same on every page so it never jumps sideways when the page changes; only its height follows the page.
    nonisolated static let dashboardWidth: CGFloat = pageWidth + railWidth
    nonisolated static let toastWidth: CGFloat = 400
    nonisolated static let pillSize = CGSize(width: 56, height: 28)
    nonisolated static let busyPillWidth: CGFloat = 180
    /// Width added on each side of the camera when sessions are running, for the little status marks.
    nonisolated static let earWidth: CGFloat = 34
    /// Wider while a focus timer runs, for its minutes and seconds.
    nonisolated static let focusEarWidth: CGFloat = 50
    /// Gap between the top of a notch-less screen (or its menu bar) and the pill.
    nonisolated static let pillGap: CGFloat = 6
    /// Room around the open shape for its shadow.
    nonisolated static let shadowRoom: CGFloat = 24
    /// A spring close to the Dynamic Island's: quick, with a little settle. For the notch opening, closing and
    /// changing what it shows. An open notch whose content changes height (another page, a peek, the next request,
    /// a card unfolded) is not animated at all: the content is drawn at its new size at once, so a shape that took
    /// even a sixth of a second to follow looked like a layout being worked out in front of you.
    static let spring = Animation.spring(response: 0.36, dampingFraction: 0.8)

    let screen: NSScreen
    let state: ScreenState
    let panel = NotchPanel()
    private let app: AppModel
    private let tasks: TasksModel
    private let focusTimer: FocusModel
    private let clipboard: ClipboardModel
    private let pullRequests: PullRequestsModel
    private let calendar: CalendarModel
    private let media: MediaModel
    private let actions: NotchActions
    private var subscriptions: Set<AnyCancellable> = []
    private var applyScheduled = false

    var mode: NotchMode { state.mode }

    init(screen: NSScreen, app: AppModel, tasks: TasksModel, focus: FocusModel, clipboard: ClipboardModel, pullRequests: PullRequestsModel,
         calendar: CalendarModel, media: MediaModel, actions: NotchActions) {
        self.screen = screen
        self.app = app
        self.tasks = tasks
        self.focusTimer = focus
        self.clipboard = clipboard
        self.pullRequests = pullRequests
        self.calendar = calendar
        self.media = media
        self.actions = actions
        state = ScreenState(screen: screen)
        let hosting = FirstMouseHostingView(rootView: NotchRootView(app: app, tasks: tasks, focus: focus, clipboard: clipboard, pullRequests: pullRequests,
                                                                       calendar: calendar, media: media, state: state, actions: actions))
        hosting.sizingOptions = []
        panel.contentView = hosting
        panel.setFrame(windowFrame, display: true)
        // objectWillChange fires before the change lands, so look again on the next turn of the run loop.
        app.objectWillChange.sink { [weak self] _ in self?.scheduleApply() }.store(in: &subscriptions)
        state.objectWillChange.sink { [weak self] _ in self?.scheduleApply() }.store(in: &subscriptions)
        tasks.objectWillChange.sink { [weak self] _ in self?.scheduleApply() }.store(in: &subscriptions)
        focusTimer.objectWillChange.sink { [weak self] _ in self?.scheduleApply() }.store(in: &subscriptions)
        clipboard.objectWillChange.sink { [weak self] _ in self?.scheduleApply() }.store(in: &subscriptions)
        pullRequests.objectWillChange.sink { [weak self] _ in self?.scheduleApply() }.store(in: &subscriptions)
        calendar.objectWillChange.sink { [weak self] _ in self?.scheduleApply() }.store(in: &subscriptions)
        media.objectWillChange.sink { [weak self] _ in self?.scheduleApply() }.store(in: &subscriptions)
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.publisher(for: name, object: panel)
                .sink { [weak self] _ in
                    guard let self else { return }
                    if self.state.hasFocus != self.panel.isKeyWindow { self.state.hasFocus = self.panel.isKeyWindow }
                }
                .store(in: &subscriptions)
        }
        apply(animated: false)
        panel.orderFrontRegardless()
    }

    func close() {
        subscriptions.removeAll()
        panel.orderOut(nil)
        panel.close()
    }

    /// Takes keyboard focus without bringing Masthead to the front.
    func focus() {
        panel.allowsKey = true
        panel.makeKeyAndOrderFront(nil)
    }

    /// Hands keyboard focus back to whatever app had it.
    func giveBackFocus() {
        panel.allowsKey = false
        guard panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }

    var statusLine: String {
        "\(screen.localizedName): \(state.style.rawValue) \(mode.rawValue) shape=\(NSStringFromRect(shapeRect)) key=\(panel.isKeyWindow) clicks=\(!panel.ignoresMouseEvents)"
    }

    // MARK: Geometry

    /// Fixed for the life of the panel: wide enough for the open card and its shadow, anchored at the top centre.
    private var windowFrame: NSRect {
        let width = Self.dashboardWidth + 2 * Self.shadowRoom
        let height = min(720, (screen.frame.height * 0.8).rounded())
        let top = state.style == .notch ? screen.frame.maxY : screen.visibleFrame.maxY
        return NSRect(x: (screen.frame.midX - width / 2).rounded(), y: top - height, width: width, height: height)
    }

    /// The black shape on screen, at the size it is animating to.
    var shapeRect: NSRect {
        rect(for: state.shapeSize)
    }

    /// Where the pointer has to go to open the panel: the closed notch or pill, not a card that dropped down under it.
    var enterZone: NSRect {
        rect(for: closedSize).insetBy(dx: -6, dy: -4)
    }

    /// Where the pointer keeps an open panel open.
    var stayZone: NSRect {
        shapeRect.insetBy(dx: -14, dy: -14)
    }

    private func rect(for size: CGSize) -> NSRect {
        let window = panel.frame
        let top = window.maxY - state.topGap
        return NSRect(x: window.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height)
    }

    /// Clicks reach the panel only over the open shape; everywhere else they go to whatever is underneath.
    func updateClickThrough(pointer: NSPoint = NSEvent.mouseLocation) {
        let interactive = mode != .closed && shapeRect.insetBy(dx: -2, dy: -2).contains(pointer)
        if panel.ignoresMouseEvents == interactive { panel.ignoresMouseEvents = !interactive }
    }

    // MARK: Layout

    /// The Sessions page, with its recent alerts, was on show at the last update.
    private var wasShowingAlerts = false

    /// objectWillChange fires before the change lands, so the look comes a moment later: when the run loop has
    /// finished the event that made the change and is about to rest, which is just before the window draws. The
    /// new content and the shape's new size then reach the screen in the same frame. A plain "next turn" could
    /// come after that drawing, leaving one frame with new content in the old shape.
    private func scheduleApply() {
        guard !applyScheduled else { return }
        applyScheduled = true
        let run: () -> Void = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.applyScheduled else { return }
                self.applyScheduled = false
                self.apply(animated: true)
            }
        }
        // Order 0 puts it ahead of AppKit's and Core Animation's own before-rest work, which does the drawing.
        if let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 0, { _, _ in run() }) {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
        // And on the next turn in any case (whichever comes first does the work): a change made while the loop is
        // already about to rest would otherwise wait for the next event.
        DispatchQueue.main.async(execute: run)
    }

    private func apply(animated: Bool) {
        // Only a real change: setting the same value still announces a change, which would run this again, forever.
        let lastRow = max(0, app.sessions.count - 1)
        if state.selectedRow > lastRow { state.selectedRow = lastRow }
        let firstRow = state.expanded ? RowWindow.clamp(first: state.firstRow, count: app.sessions.count, size: DashboardView.maxRows) : 0
        if state.firstRow != firstRow { state.firstRow = firstRow }
        if !state.expanded, state.alertsOpen { state.alertsOpen = false }
        // The Clipboard page is a visit, not a remembered page: once the notch closes it goes back to the page
        // before, so a later hover never opens on what was copied. Guarded, like every assignment here.
        if !state.expanded, state.page == .clipboard {
            state.page = state.returnPage
            if state.clipboardCursor != ClipboardCursor() { state.clipboardCursor = ClipboardCursor() }
        }
        // A peek closes with the notch, and when its session leaves the list.
        if let peeking = state.peekingAt, !state.expanded || !app.sessions.contains(where: { $0.id == peeking }) { state.peekingAt = nil }
        // A clip preview closes with the notch, on another page, and when its clip goes.
        if let previewing = state.previewingClip,
           !state.expanded || state.page != .sessions || !app.clips.contains(where: { $0.id == previewing }) { state.previewingClip = nil }
        let cursor = ClipboardKeys.clamp(state.clipboardCursor, count: clipboard.entries.count)
        if cursor != state.clipboardCursor { state.clipboardCursor = cursor }
        let mode = state.desiredMode(for: app)
        // A request or question that takes over an open Clipboard page: keys meant for the list are ignored for a
        // moment (see the key handling), so a number can never answer an agent by accident.
        if state.mode == .dashboard, mode == .approval || mode == .question, panel.isKeyWindow, state.page == .clipboard {
            state.cardTookOverAt = Date()
        }
        // Once the open notch has shown the recent alerts and closes or turns the page, they count as seen.
        let showingAlerts = mode == .dashboard && (state.page == .sessions || state.page == .today)
        if wasShowingAlerts, !showingAlerts { app.markAlertsSeen() }
        wasShowingAlerts = showingAlerts
        let size = size(for: mode)
        if mode != state.mode || size != state.shapeSize {
            if mode == .dashboard, state.mode != .dashboard { Hints.countOpen() }
            // The same open view with content of another height: its shape follows in the same frame, unanimated.
            // (The closed notch widening for its marks still springs; its marks are laid out at their final place.)
            let sameOpenView = mode == state.mode && mode != .closed
            if animated && !sameOpenView {
                // Reduce Motion in System Settings: a short fade-like ease, no spring.
                let animation = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? Animation.easeOut(duration: 0.12) : Self.spring
                withAnimation(animation) { state.show(mode, size: size) }
            } else {
                state.show(mode, size: size)
            }
        }
        updateClickThrough()
    }

    private func size(for mode: NotchMode) -> CGSize {
        let maxHeight = panel.frame.height - state.topGap - Self.shadowRoom
        switch mode {
        case .closed:
            return closedSize
        case .toast:
            let height = app.toast.map { measure(ToastView(toast: $0, act: { _ in }), width: Self.toastWidth) } ?? 0
            return CGSize(width: Self.toastWidth, height: min(maxHeight, state.topInset + height))
        case .approval:
            let height = app.currentApproval.map {
                measure(ApprovalCard(approval: $0, position: app.selectedPending + 1, total: app.pending.count, focused: false, actions: actions,
                                     draft: app.draft(for: $0.id), unfolded: app.isUnfolded($0.id)),
                        width: Self.openWidth)
            } ?? 0
            return CGSize(width: Self.openWidth, height: min(maxHeight, state.topInset + height))
        case .question:
            let height = app.currentQuestion.map {
                measure(QuestionCard(question: $0, position: app.selectedQuestion + 1, total: app.questions.count, focused: false, actions: actions),
                        width: Self.openWidth)
            } ?? 0
            return CGSize(width: Self.openWidth, height: min(maxHeight, state.topInset + height))
        case .dashboard:
            let height = measure(DashboardView(app: app, tasks: tasks, focus: focusTimer, clipboard: clipboard, pullRequests: pullRequests,
                                               calendar: calendar, media: media, state: state, actions: actions), width: Self.dashboardWidth)
            return CGSize(width: Self.dashboardWidth, height: min(maxHeight, state.topInset + height))
        }
    }

    var closedSize: CGSize {
        state.closedSize(ClosedContent(app: app, focusing: focusTimer.isActive))
    }

    private func measure<V: View>(_ view: V, width: CGFloat) -> CGFloat {
        NSHostingView(rootView: view.frame(width: width)).fittingSize.height.rounded(.up)
    }

    // MARK: Pictures (test commands)

    /// Writes what this screen shows to `<folder>/<screen>.png`: the real window, cropped to the shape and its shadow.
    func snapshot(into folder: String, name: String? = nil) -> [String] {
        let path = (folder as NSString).appendingPathComponent((name ?? screen.localizedName.replacingOccurrences(of: " ", with: "-")) + ".png")
        let crop = shapeRect.insetBy(dx: -Self.shadowRoom, dy: -Self.shadowRoom).intersection(panel.frame)
        guard let image = Capture.window(panel, crop: crop), Capture.writePNG(image, to: path) else { return [] }
        return [path]
    }

    /// Pictures of the top of the window, for filming the animation.
    func frameImage(height: CGFloat = 420) -> NSImage? {
        let window = panel.frame
        return Capture.window(panel, crop: NSRect(x: window.minX, y: window.maxY - min(height, window.height), width: window.width, height: min(height, window.height)))
    }
}
