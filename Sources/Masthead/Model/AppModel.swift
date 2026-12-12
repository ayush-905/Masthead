import AppKit
import Combine
import MastheadCore

enum SessionStatus: Equatable {
    /// Started, no prompt yet.
    case ready
    case working
    /// A permission request or question is waiting on the person.
    case needsYou
    /// Finished a while ago and still waiting for the next prompt (Claude Code's idle_prompt).
    case waitingForInput
    case done
    case failed(String)

    var label: String {
        switch self {
        case .ready: return "Ready"
        case .working: return "Working"
        case .needsYou: return "Needs you"
        case .waitingForInput: return "Waiting for you"
        case .done: return "Finished"
        case .failed: return "Failed"
        }
    }

    /// Lower comes first in the list.
    var sortRank: Int {
        switch self {
        case .needsYou: return 0
        case .failed: return 1
        // Waiting for you comes before working: in a long list it must not sit below the fold.
        case .waitingForInput: return 2
        case .working: return 3
        case .done: return 4
        case .ready: return 5
        }
    }
}

/// A status line an agent posted with notch_progress.
struct SessionProgress: Equatable {
    var title: String?
    var message: String
    var percent: Double?
    var updatedAt: Date
}

struct AgentSession: Identifiable, Equatable {
    /// Claude Code's session id. The Claude desktop app sometimes restarts Claude Code for a session under a new id;
    /// the row then takes the new one.
    var id: String
    var agent: Agent
    var cwd: String?
    var project: String
    var title: String?
    /// The name the Claude desktop app shows for this session in its sidebar.
    var appTitle: String?
    var appInfoReadAt: Date?
    var status: SessionStatus
    var statusSince: Date
    var lastActivity: Date
    /// The last thing worth showing: the agent's last reply, the last prompt, or an error.
    var lastMessage: String?
    var context: TerminalContext?
    var model: String?
    var costUsd: Double?
    var failedCommands = 0
    var progress: SessionProgress?
    var stuck = StuckTracker()
    /// Claude Code's transcript of the session, for peeking at its last reply and plan.
    var transcriptPath: String?
    /// The last reply and plan, read from the end of the transcript.
    var peek: SessionPeek?
    /// What the last finished turn really did: "3 files changed · tests pass". Cleared by the next prompt.
    var finishSummary: String?

    /// What the notch calls the session: its title in the Claude desktop app, else its own title, else the project folder.
    var name: String { appTitle ?? title ?? project }
    /// The Claude desktop app's id for the session, when the app runs it.
    var desktopId: String? { ClaudeDesktop.isSessionId(context?.hostSessionId) ? context?.hostSessionId : nil }
}

enum ApprovalChoice: String {
    case allow
    case deny
    case alwaysAllow = "always allow"
}

/// One permission request waiting in the notch. The hook helper is blocked on `connection` until it gets an answer.
struct PendingApproval: Identifiable {
    let id = UUID()
    let agent: Agent
    let payload: PermissionRequestPayload
    let context: TerminalContext?
    let receivedAt = Date()
    let connection: ClientConnection
    let summary: ApprovalSummary
    let risk: RiskAssessment
    /// Red/green lines for file edits, already folded.
    let diff: [DiffLine]?
    /// What "Always" would save, or nil when there is nothing narrow enough to save.
    let alwaysAllowText: String?
    /// Claude Code: what "Always" sends back, only its narrow allow rules, never a mode switch.
    let alwaysRules: [JSONValue]
    /// Codex can't save rules from a hook, so "Always" adds this rule to Masthead's own list.
    let codexRule: CodexRule?
    /// Claude Code's plan mode asking to start work: the card shows the plan and can send it back with notes.
    let plan: String?
    /// Claude Code's own AskUserQuestion: the card shows the questions and sends the picks back as answers.
    let questions: [ClaudeQuestion]?
    /// The session's name in the notch (its desktop app title, when it has one), set when the card is added.
    var sessionName: String?
    /// A warning that another session touched the same file or works in the same folder.
    var collisionNote: String?
    /// The folded card leaves part of this request out (a long command, diff, plan or rule). Allow then first
    /// unfolds the card; it only answers once everything has been on show.
    let hidesText: Bool

    init(agent: Agent, payload: PermissionRequestPayload, context: TerminalContext?, connection: ClientConnection) {
        self.agent = agent
        self.payload = payload
        self.context = context
        self.connection = connection
        plan = payload.toolName == "ExitPlanMode" ? payload.toolInput?["plan"]?.stringValue : nil
        questions = agent == .claude && payload.toolName == ClaudeQuestions.toolName ? ClaudeQuestions.parse(payload.toolInput) : nil
        summary = plan.map { ApprovalSummary(title: "Approve the plan", detail: Self.firstLine($0), note: nil) } ?? payload.summary
        risk = payload.risk
        diff = LineDiff.forTool(name: payload.toolName, input: payload.toolInput, readFile: PendingApproval.readSmallFile)
            .map { LineDiff.collapse($0, context: 2) }
        switch agent {
        case .claude:
            alwaysRules = PermissionSuggestions.alwaysAllowRules(payload.permissionSuggestions ?? [])
            alwaysAllowText = PermissionSuggestions.describe(alwaysRules)
            codexRule = nil
        case .codex:
            alwaysRules = []
            codexRule = CodexRule.offer(toolName: payload.toolName, toolInput: payload.toolInput)
            alwaysAllowText = codexRule.map { "allow \($0.label) for Codex (kept by Masthead)" }
        case .claudeApp:
            // Chats send no permission requests; only the MCP tools reach Masthead from them.
            alwaysRules = []
            codexRule = nil
            alwaysAllowText = nil
        }
        // A card of Claude's own questions shows its questions in full and has no command to hide.
        hidesText = questions == nil && payload.isCutOnCard(summary: summary, diff: diff, plan: plan, alwaysText: alwaysAllowText)
    }

    /// The current text of a file being overwritten, if it is small enough to diff.
    static func readSmallFile(_ path: String) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attributes[.size] as? NSNumber, size.intValue <= 512 * 1024 else { return nil }
        return try? String(contentsOfFile: path, encoding: .utf8)
    }

    private static func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")) }.first { !$0.isEmpty } ?? "The plan"
    }
}

/// A multiple-choice question from an agent's notch_ask. The MCP helper is blocked on `connection` until a pick.
/// What has been picked so far on a card of Claude's questions, so the keys and the mouse change the same thing.
struct QuestionDraft: Equatable {
    /// The question on show.
    var page = 0
    var picks: [[Int]]
    var other: [String]

    init(count: Int) {
        picks = Array(repeating: [], count: count)
        other = Array(repeating: "", count: count)
    }

    func answer(_ questions: [ClaudeQuestion], _ index: Int) -> String? {
        guard questions.indices.contains(index), picks.indices.contains(index) else { return nil }
        return ClaudeQuestions.answerText(questions[index], picks: picks[index], other: other[index])
    }

    func isComplete(_ questions: [ClaudeQuestion]) -> Bool {
        questions.indices.allSatisfy { answer(questions, $0) != nil }
    }
}

/// Where a waiting request sits in its session's transcript, to notice it being answered in the app or terminal.
struct TranscriptWatch {
    let path: String
    /// Read up to here; only whole lines.
    var offset: UInt64
    var toolUseId: String?
}

struct PendingQuestion: Identifiable {
    let id = UUID()
    let agent: Agent
    let sessionId: String
    let project: String
    let question: String
    let options: [String]
    let detail: String?
    let receivedAt = Date()
    let connection: ClientConnection
}

struct Toast: Identifiable, Equatable {
    enum Kind: Equatable {
        case finished
        case failed
        case waiting
        case needsYou
        case limit
        case stuck
        case note(NotchTool.Level)
        case wrapUp
        /// A new screenshot or screen recording, shown so it can be dragged straight into Claude.
        case clip
        /// A task whose time has come, with Snooze and Done.
        case reminder
        /// A focus session ended: how long, and what waited.
        case focusDone
        /// A clipboard history entry was put back on the clipboard. Never shows what it was.
        case copied
        /// One of your pull requests changed, or a review was requested from you. A click opens it.
        case pullRequest
        /// Two sessions changed the same file within a few minutes.
        case collision
        /// A meeting starts in a minute. A click joins its call, or opens the Calendar page.
        case meeting
        /// A newer release of Masthead is on GitHub. A click opens its page; nothing is downloaded.
        case update
    }

    let id = UUID()
    let kind: Kind
    let title: String
    let detail: String?
    let sessionId: String?
    var clip: Clip? = nil
    var taskId: String? = nil
    var link: URL? = nil
}

struct UsageState: Equatable {
    var fiveHour: UsageWindow?
    var sevenDay: UsageWindow?
    var updatedAt: Date
}

@MainActor
final class AppModel: ObservableObject {
    enum Sound: String {
        case needsYou = "Ping"
        case finished = "Glass"
        case failed = "Basso"
        case waiting = "Tink"
        case limit = "Sosumi"
        case note = "Pop"
    }

    /// Usage at or above this percent chimes once per window.
    static let limitWarningPercent = 90.0
    nonisolated static let toastSeconds = 4.0
    /// Long enough to reach for the new screenshot and drag it.
    nonisolated static let clipToastSeconds = 7.0
    static let denyMessage = "The user denied this from the Masthead notch."
    static let planSentBackMessage = "The user sent the plan back from the Masthead notch without notes. Revise it and ask again."

    @Published private(set) var sessions: [AgentSession] = [] {
        didSet { scheduleSessionsSave() }
    }
    /// Where the session list is kept between runs; nil keeps none.
    private let sessionsPath: String?
    private var sessionsSave: DispatchWorkItem?
    /// Sessions brought back at launch whose last turn may have ended while the app was away.
    private var restored: Set<String> = []
    @Published private(set) var pending: [PendingApproval] = [] {
        didSet { noteCardOnShow() }
    }
    /// Which waiting request the card shows; the arrow keys move it.
    @Published private(set) var selectedPending = 0 {
        didSet { noteCardOnShow() }
    }
    /// Cards unfolded to show a request in full.
    @Published private(set) var unfolded: Set<UUID> = []
    /// The request on show and since when. Allow and the answer keys wait a moment after a card comes on show (or is
    /// unfolded), so a click or key meant for the card before it never answers one that was not read.
    private var onShow: (id: UUID, since: Date)?
    /// Picks on cards of Claude's own questions, by card.
    @Published private(set) var drafts: [UUID: QuestionDraft] = [:]
    @Published private(set) var questions: [PendingQuestion] = []
    @Published private(set) var selectedQuestion = 0
    @Published private(set) var toast: Toast?
    /// The latest alerts, kept after their few seconds on screen so a missed one can still be read.
    @Published private(set) var alertLog = AlertLog<Toast>()
    @Published private(set) var usage: UsageState?
    /// "At this pace you'll hit it around 16:40", from the last 45 minutes of 5-hour readings.
    @Published private(set) var forecastText: String?
    /// Screenshots, recordings and dropped files kept in the notch, newest first.
    @Published private(set) var clips: [Clip] = []
    /// The screenshot folder, when Masthead isn't allowed to read it; Settings says how to allow it.
    @Published var screenshotFolderProblem: String?
    @Published var soundsOn: Bool {
        didSet { AppDefaults.store.set(soundsOn, forKey: "soundsOn") }
    }

    let activity: ActivityLog?
    let preferences: Preferences
    /// While focusing, alerts that can wait are held instead of shown: true when this one was.
    var holdAlert: ((Toast) -> Bool)?
    /// A test copy of the app plays no sounds.
    private let silent: Bool
    private var usageSamples: [UsageSample] = []
    private var sampleWindowResetsAt: Date?
    private var shelf = ClipShelf()
    private var watches: [UUID: TranscriptWatch] = [:]
    private var watchTimer: Timer?

    init(activity: ActivityLog?, preferences: Preferences, silent: Bool = false, sessionsPath: String? = nil) {
        self.sessionsPath = sessionsPath
        self.activity = activity
        self.preferences = preferences
        self.silent = silent
        soundsOn = AppDefaults.store.object(forKey: "soundsOn") as? Bool ?? true
        if let data = AppDefaults.store.data(forKey: "clipShelf"), let saved = try? JSONDecoder().decode(ClipShelf.self, from: data) {
            shelf = saved
        }
        pruneClips()
        clips = shelf.clips
        restoreSessions()
    }

    // MARK: Sessions across restarts

    /// Brings back the sessions the last run left, then reads their transcripts to see what happened meanwhile.
    private func restoreSessions() {
        guard let sessionsPath else { return }
        let saved = SessionStore.load(sessionsPath)
        guard !saved.isEmpty else { return }
        sessions = saved.sorted { ($0.status.sortRank, -$0.lastActivity.timeIntervalSince1970) < ($1.status.sortRank, -$1.lastActivity.timeIntervalSince1970) }
        restored = Set(saved.filter { $0.status == .working }.map(\.id))
        for session in saved { noteTranscript(session.id, session.transcriptPath, agent: session.agent) }
    }

    /// Writes the list a moment after it last changed, off the main thread.
    private func scheduleSessionsSave() {
        guard let sessionsPath else { return }
        sessionsSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let sessions = self?.sessions else { return }
            DispatchQueue.global(qos: .utility).async { SessionStore.save(sessions, to: sessionsPath) }
        }
        sessionsSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// The list as it is now, for when the app quits.
    func saveSessionsNow() {
        guard let sessionsPath else { return }
        sessionsSave?.cancel()
        SessionStore.save(sessions, to: sessionsPath)
    }

    /// A restored session whose turn ended while the app was away never sent this run a Stop event.
    private func noteEndedWhileAway(_ id: String, peek: SessionPeek) {
        guard restored.remove(id) != nil, let endedAt = peek.turnEndedAt, let session = session(id), session.status == .working,
              endedAt >= session.statusSince.addingTimeInterval(-1) else { return }
        updateSession(id, touch: false) {
            $0.status = .done
            $0.lastMessage = peek.lastReply.map(firstLine) ?? $0.lastMessage
        }
    }

    var currentApproval: PendingApproval? {
        pending.indices.contains(selectedPending) ? pending[selectedPending] : pending.first
    }

    private func noteCardOnShow() {
        let id = currentApproval?.id
        if id != onShow?.id { onShow = id.map { ($0, Date()) } }
    }

    /// True when this request is the one on show and has been for at least `seconds`.
    func hasBeenOnShow(_ id: UUID, for seconds: TimeInterval) -> Bool {
        guard let onShow, onShow.id == id else { return false }
        return Date().timeIntervalSince(onShow.since) >= seconds
    }

    func isUnfolded(_ id: UUID) -> Bool {
        unfolded.contains(id)
    }

    /// Shows a request in full. What just appeared counts as newly on show.
    func unfold(_ id: UUID) {
        guard pending.contains(where: { $0.id == id }), !unfolded.contains(id) else { return }
        unfolded.insert(id)
        if onShow?.id == id { onShow = (id, Date()) }
    }

    var currentQuestion: PendingQuestion? {
        questions.indices.contains(selectedQuestion) ? questions[selectedQuestion] : questions.first
    }

    func session(_ id: String) -> AgentSession? {
        sessions.first { $0.id == id }
    }

    /// Something is still running: used to keep the Mac awake. A session quiet for two hours no longer counts.
    var hasActiveWork: Bool {
        let now = Date()
        return !pending.isEmpty || !questions.isEmpty
            || sessions.contains { ($0.status == .working || $0.status == .needsYou) && now.timeIntervalSince($0.lastActivity) < 2 * 3600 }
    }

    // MARK: Approvals

    func add(_ approval: PendingApproval) {
        // The helper may already have gone (timed out, or answered in the terminal) before this ran.
        guard !approval.connection.isFinished else { return }
        // Codex requests that match one of the person's Codex rules are answered without a card, never risky ones.
        if approval.agent == .codex, approval.risk.level != .high,
           let rule = preferences.codexRules.first(where: { $0.matches(toolName: approval.payload.toolName, toolInput: approval.payload.toolInput) }) {
            approval.connection.reply(ServerReply(decision: .allow))
            updateSession(approval.payload.sessionId, agent: .codex, cwd: approval.payload.cwd, context: approval.context) {
                $0.status = .working
                $0.lastMessage = "Allowed by your rule \(rule.label): \(approval.summary.detail)"
            }
            record(approval, outcome: .allowed, rule: "Codex rule \(rule.label)")
            log("allowed by Codex rule \(rule.label): \(approval.summary.detail)")
            return
        }
        updateSession(approval.payload.sessionId, agent: approval.agent, cwd: approval.payload.cwd, context: approval.context) {
            $0.status = .needsYou
            $0.lastMessage = "\(approval.summary.title): \(approval.summary.detail)"
        }
        var approval = approval
        approval.sessionName = session(approval.payload.sessionId)?.name
        approval.collisionNote = collisionNote(for: approval.payload)
        noteTranscript(approval.payload.sessionId, approval.payload.transcriptPath, agent: approval.agent)
        if let questions = approval.questions { drafts[approval.id] = QuestionDraft(count: questions.count) }
        watchTranscript(of: approval)
        pending.append(approval)
        play(.needsYou)
        log("waiting: \(approval.agent.displayName) wants \(approval.payload.toolName) in \(approval.payload.projectName)")
    }

    /// `message` replaces the default deny reason, e.g. notes on a plan sent back.
    func answer(_ id: UUID, _ choice: ApprovalChoice, message: String? = nil) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        if choice == .alwaysAllow && pending[index].alwaysAllowText == nil { return }
        let approval = pending.remove(at: index)
        forget(approval.id)
        clampSelection()
        let reply: ServerReply
        switch choice {
        case .allow:
            reply = ServerReply(decision: .allow)
        case .deny:
            let notes = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let reason = notes.isEmpty
                ? (approval.plan != nil ? Self.planSentBackMessage : Self.denyMessage)
                : (approval.plan != nil ? "The user sent the plan back from the Masthead notch with these notes: \(notes)" : "The user denied this from the Masthead notch: \(notes)")
            reply = ServerReply(decision: .deny, message: reason)
        case .alwaysAllow:
            if let rule = approval.codexRule {
                preferences.addCodexRule(rule)
                reply = ServerReply(decision: .allow)
            } else {
                reply = ServerReply(decision: .allow, updatedPermissions: approval.alwaysRules)
            }
        }
        approval.connection.reply(reply)
        let verb = approval.plan != nil
            ? (choice == .deny ? "Plan sent back" : "Plan approved")
            : (choice == .allow ? "Allowed" : choice == .deny ? "Denied" : "Always allowed")
        let stillWaiting = pending.contains { $0.payload.sessionId == approval.payload.sessionId }
        updateSession(approval.payload.sessionId) {
            if !stillWaiting { $0.status = .working }
            $0.lastMessage = "\(verb): \(approval.summary.detail)"
        }
        record(approval, outcome: choice == .allow ? .allowed : choice == .deny ? .denied : .alwaysAllowed,
               rule: choice == .alwaysAllow ? approval.alwaysAllowText : nil)
        log("answered \(choice.rawValue): \(approval.payload.toolName) in \(approval.payload.projectName)")
    }

    /// The helper hung up before an answer, so the card goes away.
    func drop(_ id: UUID) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        let approval = pending.remove(at: index)
        forget(approval.id)
        clampSelection()
        record(approval, outcome: .leftToTerminal, rule: nil)
        log("gone without an answer: \(approval.payload.toolName) in \(approval.payload.projectName)")
    }

    /// The person answered in the Claude app or the terminal, or the session moved on: the card goes, and the hook
    /// gets no decision, so it prints nothing and changes nothing.
    func answeredElsewhere(_ id: UUID, why: String) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        let approval = pending.remove(at: index)
        forget(approval.id)
        clampSelection()
        approval.connection.reply(ServerReply(decision: .ask))
        let stillWaiting = pending.contains { $0.payload.sessionId == approval.payload.sessionId }
        updateSession(approval.payload.sessionId) {
            if !stillWaiting && $0.status == .needsYou { $0.status = .working }
        }
        record(approval, outcome: .answeredElsewhere, rule: nil)
        log("\(why): \(approval.payload.toolName) in \(approval.payload.projectName)")
    }

    /// "Answer in the app" on a card: it leaves the notch, and the app's or terminal's own prompt stays.
    func release(_ id: UUID) {
        answeredElsewhere(id, why: "left to the app")
    }

    private func forget(_ id: UUID) {
        drafts[id] = nil
        watches[id] = nil
        if unfolded.contains(id) { unfolded.remove(id) }
        if watches.isEmpty {
            watchTimer?.invalidate()
            watchTimer = nil
        }
    }

    // MARK: Claude's own questions

    func draft(for id: UUID) -> QuestionDraft? {
        drafts[id]
    }

    /// A pick on the question on show: one option replaces the last (and moves on, or sends a lone question),
    /// several toggle.
    func pickOption(_ id: UUID, _ option: Int) {
        guard let approval = pending.first(where: { $0.id == id }), let questions = approval.questions, var draft = drafts[id] else { return }
        let page = draft.page
        guard questions.indices.contains(page), questions[page].options.indices.contains(option) else { return }
        if questions[page].multiSelect {
            if let at = draft.picks[page].firstIndex(of: option) { draft.picks[page].remove(at: at) } else { draft.picks[page].append(option) }
            drafts[id] = draft
            return
        }
        draft.picks[page] = [option]
        draft.other[page] = ""
        drafts[id] = draft
        if questions.count == 1 {
            submitQuestions(id)
        } else if page < questions.count - 1 {
            showQuestion(id, page + 1)
        }
    }

    func setOtherAnswer(_ id: UUID, _ text: String) {
        guard let approval = pending.first(where: { $0.id == id }), let questions = approval.questions, var draft = drafts[id],
              draft.other.indices.contains(draft.page), draft.other[draft.page] != text else { return }
        draft.other[draft.page] = text
        // Typing an answer of your own replaces a single pick.
        if !text.isEmpty, !questions[draft.page].multiSelect { draft.picks[draft.page] = [] }
        drafts[id] = draft
    }

    func showQuestion(_ id: UUID, _ page: Int) {
        guard let approval = pending.first(where: { $0.id == id }), let questions = approval.questions, var draft = drafts[id] else { return }
        draft.page = min(max(page, 0), questions.count - 1)
        drafts[id] = draft
    }

    /// Return on a card of questions: the next unanswered question, or send them all.
    func advanceQuestions(_ id: UUID) {
        guard let approval = pending.first(where: { $0.id == id }), let questions = approval.questions, let draft = drafts[id] else { return }
        if draft.isComplete(questions) {
            submitQuestions(id)
        } else if let next = questions.indices.first(where: { draft.answer(questions, $0) == nil }) {
            showQuestion(id, draft.answer(questions, draft.page) == nil ? draft.page : next)
        }
    }

    /// Test command: sets every question's picks (and typed answers) at once, then sends.
    func answerQuestionsForTest(_ id: UUID, picks: [[Int]], other: [String]) -> Bool {
        guard let questions = pending.first(where: { $0.id == id })?.questions, picks.count == questions.count else { return false }
        var draft = QuestionDraft(count: questions.count)
        draft.picks = picks
        draft.other = other.count == questions.count ? other : draft.other
        guard draft.isComplete(questions) else { return false }
        drafts[id] = draft
        submitQuestions(id)
        return true
    }

    /// Sends the answers back as Claude Code's own prompt would: Allow, with the answers in the tool's input.
    func submitQuestions(_ id: UUID) {
        guard let index = pending.firstIndex(where: { $0.id == id }), let questions = pending[index].questions,
              let draft = drafts[id], draft.isComplete(questions), let input = pending[index].payload.toolInput else { return }
        var answers: [String: String] = [:]
        for (number, question) in questions.enumerated() { answers[question.question] = draft.answer(questions, number) }
        let approval = pending.remove(at: index)
        forget(id)
        clampSelection()
        approval.connection.reply(ServerReply(decision: .allow, updatedInput: ClaudeQuestions.answeredInput(input, answers: answers)))
        let summary = questions.map { answers[$0.question] ?? "" }.joined(separator: " · ")
        let stillWaiting = pending.contains { $0.payload.sessionId == approval.payload.sessionId }
        updateSession(approval.payload.sessionId) {
            if !stillWaiting { $0.status = .working }
            $0.lastMessage = "Answered: \(summary)"
        }
        record(approval, outcome: .allowed, rule: nil)
        log("answered \(questions.count) question(s) in \(approval.payload.projectName)")
    }

    // MARK: Answered elsewhere

    /// Remembers where the transcript ends now and which tool call the card is for.
    private func watchTranscript(of approval: PendingApproval) {
        guard approval.agent == .claude, let path = approval.payload.transcriptPath, let size = Self.fileSize(path) else { return }
        let tailStart = size > Self.transcriptTail ? size - Self.transcriptTail : 0
        let tail = Self.read(path, from: tailStart, upTo: size) ?? Data()
        let id = TranscriptProbe.toolUseId(in: tail, toolName: approval.payload.toolName, input: approval.payload.toolInput)
        watches[approval.id] = TranscriptWatch(path: path, offset: size, toolUseId: id)
        if watchTimer == nil {
            watchTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkTranscripts() }
            }
        }
    }

    nonisolated static let transcriptTail: UInt64 = 512 * 1024

    /// A result for the card's tool call in the transcript means it was answered in the app or the terminal.
    private func checkTranscripts() {
        for (id, var watch) in watches {
            guard let size = Self.fileSize(watch.path), size > watch.offset,
                  let data = Self.read(watch.path, from: max(watch.offset, size > 8 * 1024 * 1024 ? size - 8 * 1024 * 1024 : 0), upTo: size) else { continue }
            let whole = data.prefix(TranscriptProbe.completeLength(of: data))
            guard !whole.isEmpty else { continue }
            if watch.toolUseId == nil, let approval = pending.first(where: { $0.id == id }) {
                watch.toolUseId = TranscriptProbe.toolUseId(in: whole, toolName: approval.payload.toolName, input: approval.payload.toolInput)
            }
            let answered = watch.toolUseId.map { TranscriptProbe.hasResult(in: whole, toolUseId: $0) } ?? false
            watch.offset = size - UInt64(data.count - whole.count)
            watches[id] = watch
            if answered {
                let app = pending.first(where: { $0.id == id })?.context.flatMap { ClaudeDesktop.isSessionId($0.hostSessionId) ? "the Claude app" : nil } ?? "the terminal"
                answeredElsewhere(id, why: "answered in \(app)")
            }
        }
    }

    nonisolated static func fileSize(_ path: String) -> UInt64? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.uint64Value
    }

    nonisolated static func read(_ path: String, from start: UInt64, upTo end: UInt64) -> Data? {
        guard end > start, let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        try? handle.seek(toOffset: start)
        return try? handle.read(upToCount: Int(end - start))
    }

    // MARK: Peeking at sessions

    private var peekSizes: [String: UInt64] = [:]
    private var peeksBeingRead: Set<String> = []
    private var peekTimer: Timer?
    private let peekQueue = DispatchQueue(label: "dev.masthead.peek", qos: .utility)

    /// Remembers where a Claude session's transcript is, and reads its end now.
    private func noteTranscript(_ id: String, _ path: String?, agent: Agent) {
        guard agent == .claude, let path, !path.isEmpty, let session = session(id) else { return }
        if session.transcriptPath != path { updateSession(id, touch: false) { $0.transcriptPath = path } }
        refreshPeeks()
        if peekTimer == nil {
            let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refreshPeeks() } }
            timer.tolerance = 1
            RunLoop.main.add(timer, forMode: .common)
            peekTimer = timer
        }
    }

    /// Re-reads the end of each transcript that grew since the last look, off the main thread.
    func refreshPeeks() {
        for session in sessions {
            guard let path = session.transcriptPath, !peeksBeingRead.contains(session.id), let size = Self.fileSize(path),
                  size != peekSizes[session.id] else { continue }
            let id = session.id
            peeksBeingRead.insert(id)
            peekSizes[id] = size
            let done: (SessionPeek) -> Void = { [weak self] peek in
                guard let self else { return }
                self.peeksBeingRead.remove(id)
                guard let current = self.session(id), current.peek != peek else { return }
                self.updateSession(id, touch: false) { $0.peek = peek }
                self.noteStopped(id, at: peek.interruptedAt)
                self.noteEndedWhileAway(id, peek: peek)
            }
            peekQueue.async {
                let start = size > UInt64(TranscriptPeek.tailBytes) ? size - UInt64(TranscriptPeek.tailBytes) : 0
                let data = Self.read(path, from: start, upTo: size) ?? Data()
                let peek = TranscriptPeek.read(data, fromStart: start == 0)
                DispatchQueue.main.async { MainActor.assumeIsolated { done(peek) } }
            }
        }
    }

    /// The person stopped the turn: Claude Code sends no Stop event for that, so the transcript is the only sign.
    /// A stop from before the current turn began is old news and changes nothing.
    private func noteStopped(_ id: String, at stoppedAt: Date?) {
        guard let stoppedAt, let session = session(id), session.status == .working || session.status == .needsYou,
              stoppedAt >= session.statusSince.addingTimeInterval(-1) else { return }
        settleCards(of: id)
        updateSession(id, touch: false) {
            $0.status = .done
            $0.progress = nil
            $0.stuck.reset()
            $0.lastMessage = "Stopped by you"
        }
    }

    // MARK: Honest finish

    /// The finished alert. With a transcript, its end is read first (off the main thread) so the alert can say what the
    /// turn really did: "3 files changed · tests pass". Without one, the alert is Claude's own first line, at once.
    private func alertFinished(_ id: String, title: String, reply: String?, transcript: String?) {
        let show: (String?) -> Void = { [weak self] detail in
            self?.alert(Toast(kind: .finished, title: title, detail: detail, sessionId: id), sound: .finished, unlessLookingAt: id)
        }
        guard let transcript, !transcript.isEmpty, let size = Self.fileSize(transcript) else { return show(reply) }
        let done: (String?) -> Void = { [weak self] line in
            guard let self, let line else { return show(reply) }
            let detail = Self.finishDetail(summary: line, reply: reply)
            // A new prompt may already have started the next turn: the row then keeps its own text.
            if let session = self.session(id), session.status == .done {
                self.updateSession(id, touch: false) {
                    $0.finishSummary = line
                    $0.lastMessage = detail
                }
            }
            show(detail)
        }
        peekQueue.async {
            let start = size > UInt64(TranscriptPeek.tailBytes) ? size - UInt64(TranscriptPeek.tailBytes) : 0
            let line = Self.read(transcript, from: start, upTo: size).flatMap { FinishSummary.read($0, fromStart: start == 0).line }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(line) } }
        }
    }

    /// The summary first, then as much of Claude's own first line as fits.
    static func finishDetail(summary: String, reply: String?, limit: Int = 120) -> String {
        guard let reply, !reply.isEmpty else { return summary }
        let room = limit - summary.count - 3
        if reply.count <= room { return summary + " · " + reply }
        return room >= 20 ? summary + " · " + reply.prefix(room - 1) + "…" : summary
    }

    // MARK: Collisions

    private var editLog = EditLog()
    /// When each pair of sessions was last warned about each file.
    private var collisionAlerts: [String: Date] = [:]

    /// Notes a finished file edit, and warns once when another session changed the same file in the last ten minutes.
    private func noteEdit(_ event: ClaudeHookEvent) {
        guard let tool = event.toolName, FinishSummary.editTools.contains(tool),
              let path = event.toolInput?["file_path"]?.stringValue ?? event.toolInput?["notebook_path"]?.stringValue, !path.isEmpty else { return }
        let id = event.sessionId
        let now = Date()
        let other = editLog.otherSession(whoChanged: path, besides: id, now: now)
        editLog.record(sessionId: id, filePath: path, at: now)
        guard let other else { return }
        let key = [id, other].sorted().joined(separator: "|") + "|" + path
        if let last = collisionAlerts[key], now.timeIntervalSince(last) < EditLog.collisionSeconds { return }
        collisionAlerts = collisionAlerts.filter { now.timeIntervalSince($0.value) < EditLog.collisionSeconds }
        collisionAlerts[key] = now
        let file = (path as NSString).lastPathComponent
        alert(Toast(kind: .collision, title: "Two sessions changed \(file)",
                    detail: "\(name(of: id, event)) and \(session(other)?.name ?? "another session")", sessionId: id),
              sound: .needsYou, unlessLookingAt: nil)
        log("collision: \(id) and \(other) both changed \(path)")
    }

    /// The warning for a permission card: another session changed this file, or a git command could discard the work
    /// of another session in the same folder.
    private func collisionNote(for payload: PermissionRequestPayload) -> String? {
        let id = payload.sessionId
        if FinishSummary.editTools.contains(payload.toolName),
           let path = payload.toolInput?["file_path"]?.stringValue ?? payload.toolInput?["notebook_path"]?.stringValue,
           let change = editLog.otherChange(to: path, besides: id) {
            let minutes = Int(Date().timeIntervalSince(change.at) / 60)
            let who = session(change.sessionId).map { "“\($0.name)”" } ?? "Another session"
            return "\(who) changed this file \(minutes < 1 ? "just now" : "\(minutes) min ago")"
        }
        if let command = CommandText.from(payload.toolInput), EditLog.isDestructiveGit(command), let cwd = payload.cwd, !cwd.isEmpty,
           sessions.contains(where: { $0.id != id && $0.cwd == cwd && $0.status != .done }) {
            return "Another session is working in this folder: this could discard its changes"
        }
        return nil
    }

    private func settleCards(of sessionId: String) {
        for approval in pending where approval.payload.sessionId == sessionId {
            answeredElsewhere(approval.id, why: "the session moved on")
        }
    }

    func selectPending(offset: Int) {
        guard !pending.isEmpty else { return }
        selectedPending = (selectedPending + offset + pending.count) % pending.count
    }

    private func clampSelection() {
        if selectedPending >= pending.count { selectedPending = max(0, pending.count - 1) }
    }

    private func record(_ approval: PendingApproval, outcome: ActivityEntry.Outcome, rule: String?) {
        activity?.record(ActivityEntry(
            date: Date(), agent: approval.agent.rawValue, sessionId: approval.payload.sessionId,
            project: approval.payload.projectName, toolName: approval.payload.toolName,
            detail: approval.plan ?? approval.summary.detail, risk: approval.risk.level, outcome: outcome, rule: rule
        ))
    }

    // MARK: Questions (notch_ask)

    func addQuestion(question: String, options: [String], detail: String?, agent: Agent, context: TerminalContext?, cwd: String?,
                     connection: ClientConnection) -> UUID? {
        guard !connection.isFinished else { return nil }
        let sessionId = sessionIdForTool(agent: agent, context: context, cwd: cwd)
        let item = PendingQuestion(agent: agent, sessionId: sessionId, project: session(sessionId)?.name ?? projectName(cwd),
                                   question: question, options: options, detail: detail, connection: connection)
        questions.append(item)
        updateSession(sessionId, agent: agent, cwd: cwd, context: context) {
            $0.status = .needsYou
            $0.lastMessage = "Asks: \(question)"
        }
        play(.needsYou)
        log("question from \(agent.displayName) in \(item.project): \(question)")
        return item.id
    }

    func answerQuestion(_ id: UUID, option index: Int) {
        guard let position = questions.firstIndex(where: { $0.id == id }), questions[position].options.indices.contains(index) else { return }
        let item = questions.remove(at: position)
        clampQuestionSelection()
        let choice = item.options[index]
        item.connection.reply(ServerReply(message: "The user picked: \(choice)", ok: true))
        let stillWaiting = questions.contains { $0.sessionId == item.sessionId } || pending.contains { $0.payload.sessionId == item.sessionId }
        updateSession(item.sessionId) {
            if !stillWaiting { $0.status = .working }
            $0.lastMessage = "You picked: \(choice)"
        }
        log("answered question in \(item.project): \(choice)")
    }

    func dropQuestion(_ id: UUID) {
        guard let position = questions.firstIndex(where: { $0.id == id }) else { return }
        let item = questions.remove(at: position)
        clampQuestionSelection()
        log("question went unanswered in \(item.project)")
    }

    func selectQuestion(offset: Int) {
        guard !questions.isEmpty else { return }
        selectedQuestion = (selectedQuestion + offset + questions.count) % questions.count
    }

    private func clampQuestionSelection() {
        if selectedQuestion >= questions.count { selectedQuestion = max(0, questions.count - 1) }
    }

    // MARK: Progress and notes (notch_progress, notch_notify)

    func showProgress(message: String, title: String?, percent: Double?, done: Bool, agent: Agent, context: TerminalContext?, cwd: String?) {
        let sessionId = sessionIdForTool(agent: agent, context: context, cwd: cwd)
        updateSession(sessionId, agent: agent, cwd: cwd, context: context) {
            if done {
                $0.progress = nil
                $0.lastMessage = message
            } else {
                $0.progress = SessionProgress(title: title, message: message, percent: percent, updatedAt: Date())
                if $0.status != .needsYou { $0.status = .working }
            }
        }
    }

    func showNote(message: String, title: String?, level: NotchTool.Level, agent: Agent, context: TerminalContext?, cwd: String?) {
        let sessionId = sessionIdForTool(agent: agent, context: context, cwd: cwd)
        updateSession(sessionId, agent: agent, cwd: cwd, context: context) { $0.lastMessage = message }
        let project = session(sessionId)?.name ?? projectName(cwd)
        let heading = (title.map { "\($0) · " } ?? "") + project
        alert(Toast(kind: .note(level), title: heading, detail: message, sessionId: sessionId),
              sound: level == .error ? .failed : .note, unlessLookingAt: nil)
    }

    /// The session an MCP call belongs to: the one whose agent process started the MCP server, else the latest one
    /// of that agent in the same folder, else a session of its own.
    private func sessionIdForTool(agent: Agent, context: TerminalContext?, cwd: String?) -> String {
        if let pid = context?.agentPid, let match = sessions.first(where: { $0.context?.agentPid == pid && $0.agent == agent }) { return match.id }
        if let cwd, let match = sessions.filter({ $0.agent == agent && $0.cwd == cwd }).max(by: { $0.lastActivity < $1.lastActivity }) {
            return match.id
        }
        return "mcp-\(context?.agentPid.map(String.init) ?? (cwd ?? "unknown"))"
    }

    // MARK: Events (Claude Code and Codex)

    func handle(_ event: ClaudeHookEvent, agent: Agent, context: TerminalContext?) {
        let id = event.sessionId
        defer { if event.hookEventName != "SessionEnd" { noteTranscript(id, event.transcriptPath, agent: agent) } }
        switch event.hookEventName {
        case "SessionStart":
            // Claude Code also sends this in the middle of a turn, after it compacts or resumes: the session then keeps its state.
            let continues = (event.source == "compact" || event.source == "resume") && session(id) != nil
            updateSession(id, agent: agent, cwd: event.cwd, context: context) {
                if !continues { $0.status = .ready }
                $0.title = event.sessionTitle ?? $0.title
            }
        case "SessionEnd":
            settleCards(of: id)
            sessions.removeAll { $0.id == id }
        case "UserPromptSubmit":
            restored.remove(id)
            updateSession(id, agent: agent, cwd: event.cwd, context: context) {
                $0.status = .working
                $0.failedCommands = 0
                $0.stuck.reset()
                $0.finishSummary = nil
                $0.lastMessage = event.prompt.map { "› " + firstLine($0) }
                $0.title = event.sessionTitle ?? $0.title
            }
        case "Notification":
            handleNotification(event, agent: agent, context: context)
        case "Stop":
            // A turn can't end while a request waits, so any card of this session was answered elsewhere.
            settleCards(of: id)
            updateSession(id, agent: agent, cwd: event.cwd, context: context) {
                $0.status = .done
                $0.progress = nil
                $0.stuck.reset()
                $0.lastMessage = event.lastAssistantMessage.map(firstLine) ?? $0.lastMessage
            }
            if let message = event.lastAssistantMessage {
                activity?.recordFinished(day: LocalDay.string(Date()), session: id, agent: agent.rawValue, project: event.projectName, message: firstLine(message))
            }
            alertFinished(id, title: "Finished · \(name(of: id, event))", reply: event.lastAssistantMessage.map(firstLine),
                          transcript: agent == .claude ? event.transcriptPath ?? session(id)?.transcriptPath : nil)
        case "StopFailure":
            let error = event.errorText ?? "unknown error"
            updateSession(id, agent: agent, cwd: event.cwd, context: context) {
                $0.status = .failed(error)
                $0.lastMessage = error
            }
            alert(Toast(kind: .failed, title: "Failed · \(name(of: id, event))", detail: error, sessionId: id), sound: .failed, unlessLookingAt: nil)
        case "PostToolUseFailure":
            guard event.isInterrupt != true else { return }
            recordFailure(event, agent: agent, context: context, error: event.errorText)
        case "PostToolUse":
            // Codex reports failed commands here; Claude Code uses PostToolUseFailure.
            if let failure = ToolOutcome.failure(in: event.toolResponse) {
                recordFailure(event, agent: agent, context: context, error: failure)
            } else {
                // A tool that just ran means the session is working, whatever an earlier event said.
                updateSession(id, agent: agent, cwd: event.cwd, context: context) { if $0.status == .ready { $0.status = .working } }
                noteEdit(event)
            }
        default:
            updateSession(id, agent: agent, cwd: event.cwd, context: context) { _ in }
        }
    }

    /// Counts a failed command; the same one three times in a row raises the "stuck" alert once.
    private func recordFailure(_ event: ClaudeHookEvent, agent: Agent, context: TerminalContext?, error: String?) {
        let signature = StuckTracker.signature(toolName: event.toolName, toolInput: event.toolInput, error: error)
        var reachedLimit = false
        updateSession(event.sessionId, agent: agent, cwd: event.cwd, context: context) {
            $0.failedCommands += 1
            reachedLimit = $0.stuck.recordFailure(signature)
        }
        guard reachedLimit, preferences.stuckAlerts else { return }
        let what = CommandText.from(event.toolInput) ?? event.toolInput?["file_path"]?.stringValue ?? event.toolName ?? "the same step"
        alert(Toast(kind: .stuck, title: "Stuck? · \(name(of: event.sessionId, event))",
                    detail: "The same \(event.toolName ?? "step") failed \(StuckTracker.threshold) times: \(firstLine(what))", sessionId: event.sessionId),
              sound: .needsYou, unlessLookingAt: nil)
        updateSession(event.sessionId) { $0.lastMessage = "Failing again and again: \(firstLine(what))" }
    }

    private func handleNotification(_ event: ClaudeHookEvent, agent: Agent, context: TerminalContext?) {
        let id = event.sessionId
        switch event.notificationType {
        case "idle_prompt":
            updateSession(id, agent: agent, cwd: event.cwd, context: context) { $0.status = .waitingForInput }
            alert(Toast(kind: .waiting, title: "Waiting for you · \(name(of: id, event))", detail: event.message, sessionId: id),
                  sound: .waiting, unlessLookingAt: id)
        case "permission_prompt", "agent_needs_input", "elicitation_dialog", "elicitation_url_dialog":
            // A card for this session already covers it.
            guard !pending.contains(where: { $0.payload.sessionId == id }) else { return }
            updateSession(id, agent: agent, cwd: event.cwd, context: context) {
                $0.status = .needsYou
                $0.lastMessage = event.message ?? $0.lastMessage
            }
            alert(Toast(kind: .needsYou, title: "Needs you · \(name(of: id, event))", detail: event.message ?? (session(id)?.desktopId != nil ? "Answer in the Claude app" : "Answer in the terminal"), sessionId: id),
                  sound: .needsYou, unlessLookingAt: nil)
        default:
            updateSession(id, agent: agent, cwd: event.cwd, context: context) { _ in }
        }
    }

    // MARK: Status line: usage, cost, pull requests

    func handle(statusLine input: StatusLineInput, context: TerminalContext?) {
        let today = LocalDay.string(Date())
        if let id = input.sessionId {
            let known = sessions.contains { $0.id == id }
            if known {
                updateSession(id, context: context, touch: false) {
                    $0.model = input.model?.displayName ?? $0.model
                    $0.costUsd = input.cost?.totalCostUsd ?? $0.costUsd
                }
            }
            let project = session(id)?.project ?? projectName(input.cwd)
            if let cost = input.cost?.totalCostUsd {
                activity?.recordCost(day: today, session: id, agent: Agent.claude.rawValue, project: project, cost: cost)
            }
            if let url = input.pr?.url, !url.isEmpty {
                activity?.recordPullRequest(day: today, session: id, project: project, number: input.pr?.number, url: url)
            }
        }
        guard let limits = input.rateLimits, limits.fiveHour != nil || limits.sevenDay != nil else { return }
        let updated = UsageState(fiveHour: limits.fiveHour ?? usage?.fiveHour, sevenDay: limits.sevenDay ?? usage?.sevenDay, updatedAt: Date())
        if updated.fiveHour != usage?.fiveHour || updated.sevenDay != usage?.sevenDay { usage = updated }
        if let window = limits.fiveHour { addUsageSample(window) }
        warnIfNearLimit(limits.fiveHour, name: "5-hour")
        warnIfNearLimit(limits.sevenDay, name: "7-day")
    }

    /// Keeps the last two hours of 5-hour readings within the current window, for the forecast.
    private func addUsageSample(_ window: UsageWindow, now: Date = Date()) {
        if let reset = window.resetsAt, reset != sampleWindowResetsAt {
            usageSamples.removeAll()
            sampleWindowResetsAt = reset
        }
        if let last = usageSamples.last, last.percent == window.usedPercent, now.timeIntervalSince(last.at) < 60 { return }
        usageSamples.append(UsageSample(at: now, percent: window.usedPercent))
        usageSamples.removeAll { now.timeIntervalSince($0.at) > 2 * 3600 }
        refreshForecast(now: now)
    }

    func refreshForecast(now: Date = Date()) {
        let outcome = LimitForecast.forecast(samples: usageSamples, resetsAt: usage?.fiveHour?.resetsAt, now: now)
        let text = LimitForecast.text(outcome)
        if text != forecastText { forecastText = text }
    }

    /// One chime per window per reset, remembered across restarts.
    private func warnIfNearLimit(_ window: UsageWindow?, name: String) {
        guard let window, window.usedPercent >= Self.limitWarningPercent else { return }
        let key = "\(name)-\((window.resetsAt?.timeIntervalSince1970 ?? 0).wholeNumber)"
        var warned = AppDefaults.store.stringArray(forKey: "limitWarnings") ?? []
        guard !warned.contains(key) else { return }
        warned = Array((warned + [key]).suffix(20))
        AppDefaults.store.set(warned, forKey: "limitWarnings")
        let reset = window.resetsAt.map { "Resets \(StatusLineText.clock($0))" }
        alert(Toast(kind: .limit, title: "\(name) usage at \(window.usedPercent.wholeNumber)%", detail: reset, sessionId: nil),
              sound: .limit, unlessLookingAt: nil)
    }

    // MARK: Wrap-up

    func dayReport(for date: Date) -> DayReport {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        return activity?.dayReport(day: LocalDay.string(date), dayStart: start, dayEnd: end) ?? DayReport(day: LocalDay.string(date), projects: [])
    }

    /// The evening nudge: only when today had work.
    func offerWrapUp() {
        let report = dayReport(for: Date())
        guard !report.isEmpty else { return }
        let names = report.projects.prefix(3).map(\.name).joined(separator: ", ")
        alert(Toast(kind: .wrapUp, title: "Today's wrap-up is ready", detail: "\(names). Click to open it.", sessionId: nil),
              sound: .note, unlessLookingAt: nil, seconds: 12)
    }

    /// A newer release is on GitHub. A click on the note opens its page.
    func announceUpdate(version: String, page: URL) {
        alert(Toast(kind: .update, title: "Masthead \(version) is out", detail: "Click to open the download page.", sessionId: nil, link: page),
              sound: .note, unlessLookingAt: nil, seconds: 12)
    }

    /// The answer to "Check for Updates…" when there is nothing newer, or GitHub couldn't be reached.
    func announceNoUpdate(_ text: String) {
        alert(Toast(kind: .note(.info), title: text, detail: nil, sessionId: nil), sound: nil, unlessLookingAt: nil)
    }

    // MARK: Sessions

    private func updateSession(_ id: String, agent: Agent = .claude, cwd: String? = nil, context: TerminalContext? = nil,
                               touch: Bool = true, _ change: (inout AgentSession) -> Void) {
        let now = Date()
        var context = context
        if let desktopId = context?.hostSessionId { context?.hostSessionId = trustedDesktopId(desktopId, for: id, now: now) }
        var index = sessions.firstIndex { $0.id == id }
        // One desktop session, one row: the desktop app may restart Claude Code for it under a new session id.
        if index == nil, let desktopId = context?.hostSessionId, ClaudeDesktop.isSessionId(desktopId) {
            index = sessions.firstIndex { $0.desktopId == desktopId }
        }
        var session = index.map { sessions[$0] } ?? AgentSession(
            id: id, agent: agent, cwd: cwd, project: projectName(cwd), status: .ready, statusSince: now, lastActivity: now, context: context
        )
        session.id = id
        let before = session.status
        if let cwd, !cwd.isEmpty {
            session.cwd = cwd
            session.project = projectName(cwd)
        }
        if let context { session.context = context }
        // The Claude app runs one tool server for all its chats, in no project: one row for them.
        if session.agent == .claudeApp { session.project = "Claude app chats" }
        readDesktopTitle(&session, now: now)
        change(&session)
        if session.status != before { session.statusSince = now }
        if touch { session.lastActivity = now }
        if let index {
            sessions[index] = session
        } else {
            sessions.append(session)
        }
        sessions.sort { ($0.status.sortRank, -$0.lastActivity.timeIntervalSince1970) < ($1.status.sortRank, -$1.lastActivity.timeIntervalSince1970) }
    }

    /// Claude Code session ids the desktop app's own files list (or don't) under a desktop session id.
    private var desktopOwners: [String: (desktopId: String, owned: Bool, checkedAt: Date)] = [:]

    /// Anything an agent runs inside a desktop session, a nested `claude -p` say, inherits that session's
    /// CLAUDE_CODE_HOST_SESSION_ID. The id is trusted only when the desktop app's file lists this Claude Code session.
    /// A "no" is checked again after 30 seconds, as the app may not have written a brand new session's file yet.
    private func trustedDesktopId(_ desktopId: String?, for cliId: String, now: Date) -> String? {
        guard let desktopId, ClaudeDesktop.isSessionId(desktopId) else { return nil }
        if let known = desktopOwners[cliId], known.desktopId == desktopId, known.owned || now.timeIntervalSince(known.checkedAt) < 30 {
            return known.owned ? desktopId : nil
        }
        let owned = ClaudeDesktop.info(for: desktopId)?.cliSessionIds.contains(cliId) ?? false
        desktopOwners[cliId] = (desktopId, owned, now)
        return owned ? desktopId : nil
    }

    /// The session's title in the Claude desktop app, read from the app's own file at most every 15 seconds.
    private func readDesktopTitle(_ session: inout AgentSession, now: Date) {
        guard let desktopId = session.desktopId else { return }
        if let read = session.appInfoReadAt, now.timeIntervalSince(read) < 15 { return }
        session.appInfoReadAt = now
        if let title = ClaudeDesktop.info(for: desktopId)?.title { session.appTitle = title }
    }

    /// The session's name for alerts, or the event's project when the row is gone.
    private func name(of id: String, _ event: ClaudeHookEvent) -> String {
        session(id)?.name ?? event.projectName
    }

    /// Drops sessions whose agent process is gone (terminal closed without a SessionEnd) or that went quiet long ago.
    func prune() {
        let now = Date()
        let alive = sessions.filter { session in
            if pending.contains(where: { $0.payload.sessionId == session.id }) || questions.contains(where: { $0.sessionId == session.id }) { return true }
            if let pid = session.context?.agentPid, pid > 1 { return ProcessLookup.isAlive(pid) }
            return now.timeIntervalSince(session.lastActivity) < 8 * 3600
        }
        if alive.count != sessions.count { sessions = alive }
        pruneClips()
    }

    // MARK: Clips

    /// A new screenshot or recording (announced, so it can be dragged at once) or a file dropped on the notch.
    func addClip(path: String, kind: Clip.Kind, announce: Bool) {
        var shelf = self.shelf
        let clip = shelf.add(path: path, kind: kind)
        setShelf(shelf)
        log("clip: \(kind.rawValue) \(clip.name)")
        guard announce else { return }
        alert(Toast(kind: .clip, title: kind.title, detail: "Drag it into Claude or any app · click to copy", sessionId: nil, clip: clip),
              sound: nil, unlessLookingAt: nil, seconds: Self.clipToastSeconds)
    }

    /// The most important pull request change gets the alert; the rest are counted in it.
    func showPullRequestChanges(_ changes: [PullRequestChange]) {
        func rank(_ kind: PullRequestChange.Kind) -> Int {
            switch kind {
            case .checksFailed: return 0
            case .changesRequested: return 1
            case .reviewRequested: return 2
            case .approved: return 3
            case .newComments: return 4
            case .checksPassed: return 5
            }
        }
        guard let first = changes.min(by: { rank($0.kind) < rank($1.kind) }) else { return }
        let more = changes.count - 1
        let sound: Sound
        switch first.kind {
        case .checksFailed, .changesRequested: sound = .failed
        case .approved, .checksPassed: sound = .finished
        case .reviewRequested, .newComments: sound = .note
        }
        alert(Toast(kind: .pullRequest, title: first.title, detail: first.pullRequest.title + (more > 0 ? " · and \(more) more update\(more == 1 ? "" : "s")" : ""),
                    sessionId: nil, link: URL(string: first.pullRequest.url)), sound: sound, unlessLookingAt: nil, seconds: 8)
    }

    /// An entry from the clipboard history is on the clipboard again. No sound, and never the content.
    func showClipboardCopied() {
        alert(Toast(kind: .copied, title: "Copied", detail: "Paste with ⌘V", sessionId: nil), sound: nil, unlessLookingAt: nil, seconds: 2)
    }

    /// A focus session is over: how long it was and what waited meanwhile. A click opens the notch.
    func showFocusDone(_ session: FocusSession, held: [String], finished: Bool) {
        let length = FocusText.length(session.focusedSeconds())
        let waited = FocusText.heldSummary(held).map { "While you focused: \($0). Click to see." } ?? "Nothing needed you meanwhile."
        alert(Toast(kind: .focusDone, title: finished ? "Focus done · \(length)" : "Focus ended · \(length)", detail: waited, sessionId: nil),
              sound: finished ? .finished : nil, unlessLookingAt: nil, seconds: 8)
    }

    /// A task's time has come: it pops up with Snooze and Done, and stays half a minute.
    func showMeeting(_ event: AgendaEvent) {
        let detail = [clockTime(event.start), event.location.flatMap { $0.hasPrefix("http") ? nil : $0 }, event.joinURL.map { _ in "click to join" }]
            .compactMap { $0 }.joined(separator: " · ")
        alert(Toast(kind: .meeting, title: "\(event.title) in 1 min", detail: detail, sessionId: nil, link: event.joinURL),
              sound: .note, unlessLookingAt: nil, seconds: 20)
    }

    func showReminder(_ task: TaskItem) {
        alert(Toast(kind: .reminder, title: task.title, detail: task.notes.map(firstLine), sessionId: nil, taskId: task.id),
              sound: .needsYou, unlessLookingAt: nil, seconds: 30)
    }

    /// After a click on the new-clip alert: say it is on the clipboard, and keep it draggable a little longer.
    func showCopied(_ clip: Clip) {
        alert(Toast(kind: .clip, title: "Copied", detail: clip.kind == .screenshot ? "Paste the picture with ⌘V" : "Paste the file with ⌘V", sessionId: nil, clip: clip),
              sound: nil, unlessLookingAt: nil, seconds: 2.5)
    }

    func removeClip(_ id: UUID) {
        var shelf = self.shelf
        shelf.remove(id: id)
        setShelf(shelf)
        if toast?.clip?.id == id { toast = nil }
    }

    func clearClips() {
        var shelf = self.shelf
        shelf.removeAll()
        setShelf(shelf)
        if toast?.clip != nil { toast = nil }
    }

    func moveClip(from oldPath: String, to newPath: String) {
        var shelf = self.shelf
        shelf.move(from: oldPath, to: newPath)
        setShelf(shelf)
    }

    /// Clips whose file was deleted or moved away, and clips older than a day, leave the notch.
    func pruneClips() {
        var shelf = self.shelf
        if shelf.prune(exists: { FileManager.default.fileExists(atPath: $0) }) { setShelf(shelf) }
    }

    private func setShelf(_ shelf: ClipShelf) {
        guard shelf != self.shelf else { return }
        self.shelf = shelf
        if clips != shelf.clips { clips = shelf.clips }
        if let data = try? JSONEncoder().encode(shelf) { AppDefaults.store.set(data, forKey: "clipShelf") }
    }

    // MARK: Alerts

    /// True when the session's app is in front and, for the Claude desktop app, which shows one session at a time,
    /// that session is the one in view.
    private func isLookingAt(_ sessionId: String) -> Bool {
        guard let session = session(sessionId), let bundle = session.context?.bundleIdentifier,
              NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundle else { return false }
        guard let desktopId = session.desktopId else { return true }
        guard let focused = ClaudeDesktop.info(for: desktopId)?.lastFocusedAt else { return false }
        return ClaudeDesktop.sessionInView(changedSince: focused) == desktopId
    }

    private func alert(_ toast: Toast, sound: Sound?, unlessLookingAt sessionId: String?, seconds: Double = AppModel.toastSeconds) {
        // No sound or toast for a session the person is already looking at.
        if let sessionId, isLookingAt(sessionId) { return }
        remember(toast)
        if let holdAlert, holdAlert(toast) { return }
        self.toast = toast
        if let sound { play(sound) }
        dismiss(toast.id, after: seconds)
    }

    /// Takes the alert away after its time, but not while a mouse button is down: a clip may be on its way out.
    private func dismiss(_ id: UUID, after seconds: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.toast?.id == id else { return }
                if NSEvent.pressedMouseButtons & 1 != 0 {
                    self.dismiss(id, after: 1)
                } else {
                    self.toast = nil
                }
            }
        }
    }

    func dismissToast() {
        toast = nil
    }

    /// Keeps an alert for the Recent alerts list. Alerts held during a focus session are kept too.
    private func remember(_ toast: Toast) {
        switch toast.kind {
        case .finished, .failed, .waiting, .needsYou, .limit, .stuck, .note, .pullRequest, .collision, .meeting, .update: alertLog.add(toast)
        case .wrapUp, .clip, .reminder, .focusDone, .copied: break
        }
    }

    /// The open notch has shown the recent alerts. Changes nothing when none were new.
    func markAlertsSeen() {
        var log = alertLog
        if log.markSeen() { alertLog = log }
    }

    func clearRecentAlerts() {
        guard !alertLog.entries.isEmpty else { return }
        alertLog.clear()
    }

    /// Forgets alerts past their time. Changes nothing when none are.
    func pruneRecentAlerts() {
        var log = alertLog
        if log.prune() { alertLog = log }
    }

    private func play(_ sound: Sound) {
        guard soundsOn, !silent else { return }
        NSSound(named: NSSound.Name(sound.rawValue))?.play()
    }

    var summaryLine: String {
        let waiting = sessions.filter { $0.status == .needsYou }.count
        let working = sessions.filter { $0.status == .working }.count
        var parts = ["\(sessions.count) session\(sessions.count == 1 ? "" : "s")"]
        if working > 0 { parts.append("\(working) working") }
        if waiting > 0 { parts.append("\(waiting) need\(waiting == 1 ? "s" : "") you") }
        return parts.joined(separator: " · ")
    }
}

func projectName(_ cwd: String?) -> String {
    guard let cwd, !cwd.isEmpty else { return "unknown project" }
    return URL(fileURLWithPath: cwd).lastPathComponent
}

func firstLine(_ text: String) -> String {
    let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
    return line.count > 200 ? String(line.prefix(200)) + "…" : line
}

func log(_ text: String) {
    let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withTime, .withColonSeparatorInTime])
    print("\(stamp) \(text)")
    fflush(stdout)
}
