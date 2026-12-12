import MastheadCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Colours

extension SessionStatus {
    var color: Color {
        switch self {
        case .needsYou: return .orange
        case .failed: return Color(red: 1, green: 0.36, blue: 0.33)
        case .working: return Color(red: 0.38, green: 0.64, blue: 1)
        case .waitingForInput: return .yellow
        case .done: return Color(red: 0.3, green: 0.85, blue: 0.45)
        case .ready: return .gray
        }
    }
}

extension RiskLevel {
    var color: Color {
        switch self {
        case .high: return Color(red: 1, green: 0.36, blue: 0.33)
        case .medium: return .orange
        case .low: return Color(red: 0.3, green: 0.85, blue: 0.45)
        }
    }
}

extension AppModel {
    /// The one status that matters most across all sessions, for the closed notch.
    var overallStatus: SessionStatus? {
        sessions.map(\.status).min { $0.sortRank < $1.sortRank }
    }
}

func shortAge(since date: Date, now: Date = Date()) -> String {
    let seconds = max(0, Int(now.timeIntervalSince(date)))
    if seconds < 60 { return "now" }
    if seconds < 3600 { return "\(seconds / 60)m" }
    if seconds < 86400 { return "\(seconds / 3600)h" }
    return "\(seconds / 86400)d"
}

// MARK: - Root

/// The black shape at the top centre of the fixed panel. Its size comes from the controller and every change
/// springs; the content inside keeps its final width and is revealed as the shape grows, so nothing squeezes.
struct NotchRootView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var tasks: TasksModel
    @ObservedObject var focus: FocusModel
    @ObservedObject var clipboard: ClipboardModel
    @ObservedObject var pullRequests: PullRequestsModel
    @ObservedObject var calendar: CalendarModel
    @ObservedObject var media: MediaModel
    @ObservedObject var state: ScreenState
    let actions: NotchActions
    @State private var dropTargeted = false

    var body: some View {
        let open = state.mode != .closed
        let shape = NotchShape(style: state.style, radius: NotchShape.radius(style: state.style, open: open))
        ZStack(alignment: .top) {
            content
                .transition(.opacity.animation(.easeOut(duration: 0.14)))
        }
        .frame(width: state.shapeSize.width, height: state.shapeSize.height, alignment: .top)
        .overlay {
            if dropTargeted && open { DropHint(topInset: state.topInset) }
        }
        .background(shape.fill(.black))
        .overlay {
            if state.style == .pill { shape.stroke(.white.opacity(0.12)) }
        }
        .clipShape(shape)
        // Files dragged up to the notch open it (see the pointer tracking); dropped anywhere on it, they wait in Clips.
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            actions.dropFiles(providers)
            return true
        }
        .shadow(color: .black.opacity(open ? 0.35 : 0), radius: 12, y: 5)
        .foregroundStyle(.white)
        .padding(.top, state.topGap)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var content: some View {
        switch state.mode {
        case .question:
            if let question = app.currentQuestion {
                QuestionCard(question: question, position: app.selectedQuestion + 1, total: app.questions.count, focused: state.hasFocus, actions: actions)
                    .padding(.top, state.topInset)
                    .frame(width: NotchPanelController.openWidth)
                    .id(question.id)
            }
        case .approval:
            if let approval = app.currentApproval {
                ApprovalCard(approval: approval, position: app.selectedPending + 1, total: app.pending.count, focused: state.hasFocus, actions: actions,
                             draft: app.draft(for: approval.id), unfolded: app.isUnfolded(approval.id))
                    .id(approval.id)
                    .padding(.top, state.topInset)
                    .frame(width: NotchPanelController.openWidth)
                    .id(approval.id)
            }
        case .dashboard:
            DashboardView(app: app, tasks: tasks, focus: focus, clipboard: clipboard, pullRequests: pullRequests,
                          calendar: calendar, media: media, state: state, actions: actions)
                .padding(.top, state.topInset)
                .frame(width: NotchPanelController.dashboardWidth)
        case .toast:
            if let toast = app.toast {
                ToastView(toast: toast) { action in
                    guard let id = toast.taskId else { return }
                    switch action {
                    case .done: tasks.complete(id)
                    case .snooze: tasks.snooze(id, minutes: 10)
                    }
                    app.dismissToast()
                }
                    .padding(.top, state.topInset)
                    .frame(width: NotchPanelController.toastWidth)
                    .contentShape(Rectangle())
                    .modifier(ClipDrag(clip: toast.clip))
                    .onTapGesture {
                        if let clip = toast.clip {
                            actions.copyClip(clip, true)
                        } else if toast.kind == .pullRequest, let link = toast.link {
                            app.dismissToast()
                            actions.openPullRequest(link)
                        } else if toast.kind == .update, let link = toast.link {
                            app.dismissToast()
                            NSWorkspace.shared.open(link)
                        } else if toast.kind == .meeting {
                            app.dismissToast()
                            if let link = toast.link { NSWorkspace.shared.open(link) } else { actions.openNotch() }
                        } else if toast.kind == .focusDone {
                            app.dismissToast()
                            actions.openNotch()
                        } else if toast.kind == .reminder {
                            // Its buttons answer it; a click elsewhere on it does nothing.
                        } else if toast.kind == .wrapUp {
                            actions.openWrapUp()
                        } else if let id = toast.sessionId {
                            actions.jumpToSession(id)
                        }
                    }
            }
        case .closed:
            ClosedMarks(app: app, focus: focus, state: state)
        }
    }
}

/// Square top flush with the screen edge and rounded below, like the camera notch; a rounded pill elsewhere.
/// The corner radius animates along with the size.
struct NotchShape: Shape {
    let style: ScreenState.Style
    var radius: CGFloat

    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    static func radius(style: ScreenState.Style, open: Bool) -> CGFloat {
        switch style {
        case .notch: return open ? 20 : 9
        case .pill: return open ? 20 : NotchPanelController.pillSize.height / 2
        }
    }

    func path(in rect: CGRect) -> Path {
        let corner = min(radius, rect.height / 2, rect.width / 2)
        switch style {
        case .notch:
            return UnevenRoundedRectangle(bottomLeadingRadius: corner, bottomTrailingRadius: corner, style: .continuous).path(in: rect)
        case .pill:
            return RoundedRectangle(cornerRadius: corner, style: .continuous).path(in: rect)
        }
    }
}

// MARK: - Closed

/// Marks beside the camera (or inside the pill): a dot per session, usage, and a badge when something waits.
/// Laid out at the closed size, so while the shape shrinks they already sit where they end up.
struct ClosedMarks: View {
    @ObservedObject var app: AppModel
    @ObservedObject var focus: FocusModel
    @ObservedObject var state: ScreenState

    var body: some View {
        let content = ClosedContent(app: app, focusing: focus.isActive)
        let size = state.closedSize(content)
        Group {
            switch state.style {
            case .notch: ClosedNotchRow(content: content, focus: focus)
            case .pill: ClosedPillRow(content: content, focus: focus)
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(content.spoken)
    }
}

/// A status dot; it pulses while the agent works. The pulse is played by the window server (see PulsingMark), never
/// by a SwiftUI animation that repeats forever: that one redraws the notch at every screen refresh.
struct StatusDot: View {
    let status: SessionStatus
    var size: CGFloat = 8

    var body: some View {
        if status == .working, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            PulsingMark(color: status.color)
                .frame(width: size, height: size)
                .allowsHitTesting(false)
        } else {
            Circle()
                .fill(status.color)
                .frame(width: size, height: size)
        }
    }
}

// MARK: - Approval

@MainActor
struct ApprovalCard: View {
    let approval: PendingApproval
    let position: Int
    let total: Int
    /// The panel has keyboard focus, so the shortcuts work.
    let focused: Bool
    let actions: NotchActions
    /// Picks so far, for a card of Claude's own questions.
    var draft: QuestionDraft?
    /// The whole request is on show, in boxes that scroll, instead of its first rows.
    var unfolded = false
    /// Notes for a plan sent back.
    @State private var notes = ""

    static let planLines = CardText.planLines
    /// Part of the request is left out and the card has not been unfolded yet: Allow shows the rest first.
    private var folded: Bool { approval.hidesText && !unfolded }

    var body: some View {
        if let questions = approval.questions, let draft {
            ClaudeQuestionsCard(approval: approval, questions: questions, draft: draft, position: position, total: total, focused: focused, actions: actions)
        } else {
            requestCard
        }
    }

    private var requestCard: some View {
        let lock = actions.needsTouchID(approval)
        return
        VStack(alignment: .leading, spacing: 9) {
            header

            Text(approval.summary.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))

            if let plan = approval.plan {
                planBody(plan)
            } else if !approval.summary.fields.isEmpty {
                FieldsView(fields: unfolded ? approval.summary.allFields : approval.summary.fields, more: unfolded ? 0 : approval.summary.moreFields,
                           unfolded: unfolded)
            } else {
                commandBox
            }

            if let diff = approval.diff, !diff.isEmpty {
                DiffView(lines: diff, unfolded: unfolded)
            }

            if let collision = approval.collisionNote {
                Label(collision, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let note = approval.summary.note, !note.isEmpty {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let rule = approval.alwaysAllowText {
                Text("Always: \(CardText.visible(rule))")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(unfolded ? 12 : CardText.ruleRows)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if folded { cutNotice }

            if approval.plan != nil {
                planButtons
                    .padding(.top, 2)
            } else {
                denyNote
                buttons(lock: lock)
                    .padding(.top, 2)
            }

            HintLine(text: footer(lock: lock))
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 10)
    }

    /// The command, path or URL. Folded: its first rows. Unfolded: all of it, in a box that scrolls when it is long.
    /// Characters that draw nothing or turn text around are spelled out, so nothing hides in a command.
    private var commandBox: some View {
        let text = CardText.visible(approval.summary.detail.isEmpty ? "(no details)" : approval.summary.detail)
        let box = RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.08))
        return Group {
            if unfolded && approval.hidesText {
                ScrollBox(estimated: CGFloat(CardText.rows(text, width: CardText.commandWidth)) * 15 + 16, background: box) {
                    Text(text)
                        .font(.system(size: 12, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
            } else {
                Text(text)
                    .font(.system(size: 12, design: .monospaced))
                    .lineLimit(CardText.commandRows)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(box)
            }
        }
    }

    /// Says that the card is leaving something out, in plain sight above the buttons.
    private var cutNotice: some View {
        HStack(spacing: 6) {
            Image(systemName: "eye.slash.fill")
            Text("Part of this request is not shown.")
            Button { actions.unfold(approval.id) } label: { Text("Show all").underline() }
                .buttonStyle(.plain)
            Spacer(minLength: 0)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.orange)
        .accessibilityElement(children: .combine)
    }

    private func footer(lock: Bool) -> String? {
        var parts: [String] = []
        if folded { parts.append("Allow comes after you have seen all of it") }
        if lock { parts.append("Allow asks for Touch ID") }
        if focused {
            parts.append(total > 1 ? "← → between requests · esc to close" : "esc to close")
        } else if Hints.visible {
            parts.append(HotKey.answerKeysOn ? "\(HotKey.allow.label) allow · \(HotKey.deny.label) deny, from any app" : "⌃⌥N to answer with the keys")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Deny, with what to do instead when something was typed.
    private func deny() {
        let note = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if note.isEmpty { actions.choose(approval.id, .deny) } else { actions.sendBack(approval.id, note) }
    }

    /// One slim line under the request: what the agent should do instead. Sent with Deny.
    private var denyNote: some View {
        TextField("Say what to do instead, then Deny (optional)", text: $notes)
            .textFieldStyle(.plain)
            .font(.system(size: 11.5))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.07)))
            .onSubmit { if !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { deny() } }
            .accessibilityLabel("What the agent should do instead")
    }

    private var header: some View {
        HStack(spacing: 6) {
            Circle().fill(approval.agent == .codex ? Color.cyan : Color.orange).frame(width: 7, height: 7)
            Text("\(approval.agent.displayName) · \(approval.sessionName ?? approval.payload.projectName)")
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 8)
            if approval.plan == nil, approval.risk.level != .low || !approval.risk.reason.isEmpty {
                RiskBadge(risk: approval.risk)
            }
            if total > 1 {
                HStack(spacing: 2) {
                    Button { actions.movePending(-1) } label: { Image(systemName: "chevron.left") }
                    Text("\(position) of \(total)").monospacedDigit()
                    Button { actions.movePending(1) } label: { Image(systemName: "chevron.right") }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.6))
            }
        }
    }

    @ViewBuilder
    private func planBody(_ plan: String) -> some View {
        let lines = plan.components(separatedBy: "\n")
        let box = RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.08))
        if unfolded && approval.hidesText {
            ScrollBox(estimated: CGFloat(CardText.rows(plan, width: CardText.planWidth)) * 14.5 + 16, background: box) {
                Text(Self.markdown(lines))
                    .font(.system(size: 11.5))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
        } else {
            Text(Self.markdown(Array(lines.prefix(Self.planLines))))
                .font(.system(size: 11.5))
                .lineLimit(Self.planLines)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(box)
            if lines.count > Self.planLines {
                Text("… \(lines.count - Self.planLines) more lines")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        TextField("Notes, if you send it back", text: $notes)
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.1)))
            .onSubmit { if !notes.trimmingCharacters(in: .whitespaces).isEmpty { actions.sendBack(approval.id, notes) } }
    }

    /// The plan's Markdown as the card can show it: headings become bold lines; bold, italics and code render.
    nonisolated static func markdown(_ lines: [String]) -> AttributedString {
        let prepared = lines.map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("#") else { return line }
            let heading = trimmed.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
            return heading.isEmpty ? "" : "**\(heading)**"
        }.joined(separator: "\n")
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var text = (try? AttributedString(markdown: prepared, options: options)) ?? AttributedString(prepared)
        // An agent wrote this. Its links stay as plain words: a click in the notch must never open a file, an app or
        // a page that the agent picked, under a label the agent picked.
        let links = text.runs.filter { $0.link != nil }.map(\.range)
        for range in links { text[range].link = nil }
        return text
    }

    private var terminalButton: some View {
        Button { actions.jumpToSession(approval.payload.sessionId) } label: {
            Label(JumpBack.appName(context: approval.context) ?? "Jump back", systemImage: "arrow.up.forward.app")
        }
        .buttonStyle(NotchButtonStyle(kind: .quiet))
        .help("Jump to this session")
    }

    private func buttons(lock: Bool) -> some View {
        HStack(spacing: 8) {
            terminalButton
            Spacer()
            Button { deny() } label: { ShortcutLabel(title: "Deny", keys: "⌘N") }
                .buttonStyle(NotchButtonStyle(kind: .secondary))
            if folded {
                // Nothing is allowed before all of it was shown; the same key that allows shows it.
                Button { actions.unfold(approval.id) } label: { ShortcutLabel(title: "Show all", keys: "⌘A") }
                    .buttonStyle(NotchButtonStyle(kind: .primary))
            } else {
                if approval.alwaysAllowText != nil {
                    Button { actions.choose(approval.id, .alwaysAllow) } label: { ShortcutLabel(title: "Always", keys: "⌥A", lock: lock) }
                        .buttonStyle(NotchButtonStyle(kind: .secondary))
                }
                Button { actions.choose(approval.id, .allow) } label: { ShortcutLabel(title: "Allow", keys: "⌘A", lock: lock) }
                    .buttonStyle(NotchButtonStyle(kind: .primary))
            }
        }
    }

    private var planButtons: some View {
        HStack(spacing: 8) {
            terminalButton
            Spacer()
            Button { actions.sendBack(approval.id, notes) } label: { ShortcutLabel(title: "Send back", keys: "⌘N") }
                .buttonStyle(NotchButtonStyle(kind: .secondary))
            if folded {
                Button { actions.unfold(approval.id) } label: { ShortcutLabel(title: "Show all", keys: "⌘A") }
                    .buttonStyle(NotchButtonStyle(kind: .primary))
            } else {
                Button { actions.choose(approval.id, .allow) } label: { ShortcutLabel(title: "Approve", keys: "⌘A") }
                    .buttonStyle(NotchButtonStyle(kind: .primary))
            }
        }
    }
}

/// All of a long text, in a box that is as tall as the text needs up to a limit, and scrolls past that. The height
/// is worked out from the text rather than left to the layout, so the card around it keeps a size it can be given.
struct ScrollBox<Background: View, Content: View>: View {
    static var maxHeight: CGFloat { 280 }

    let estimated: CGFloat
    let background: Background
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView(.vertical) { content }
                .frame(height: min(max(estimated, 24), Self.maxHeight))
                .background(background)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            if estimated > Self.maxHeight {
                Label("Scroll to read all of it", systemImage: "arrow.up.and.down")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.orange)
            }
        }
    }
}

/// A tool's input as readable lines, for tools the card has no wording of its own for.
struct FieldsView: View {
    let fields: [ApprovalSummary.Field]
    var more = 0
    /// Every line in full, in a box that scrolls, instead of three rows of each.
    var unfolded = false

    var body: some View {
        let box = RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.08))
        if unfolded {
            let rows = fields.reduce(0) { $0 + max(1, CardText.rows($1.value, width: CardText.fieldWidth)) }
            ScrollBox(estimated: CGFloat(rows) * 15.5 + CGFloat(max(0, fields.count - 1)) * 6 + 20, background: box) {
                list.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            list.padding(10).frame(maxWidth: .infinity, alignment: .leading).background(box)
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(fields.enumerated()), id: \.offset) { _, field in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(field.name)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(width: 78, alignment: .leading)
                        .lineLimit(1)
                    Text(CardText.visible(field.value))
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(unfolded ? nil : CardText.fieldRows)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if more > 0 {
                Text("+\(more) more")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.58))
                    .padding(.leading, 88)
            }
        }
    }
}

// MARK: - Claude's own questions

/// Claude Code's AskUserQuestion, answered in the notch: one question at a time, its options as rows (number keys
/// pick), an answer of your own, and Send. The answers go back the way Claude's own prompt sends them.
struct ClaudeQuestionsCard: View {
    let approval: PendingApproval
    let questions: [ClaudeQuestion]
    let draft: QuestionDraft
    let position: Int
    let total: Int
    let focused: Bool
    let actions: NotchActions

    private var page: Int { min(max(draft.page, 0), questions.count - 1) }

    var body: some View {
        let question = questions[page]
        VStack(alignment: .leading, spacing: 10) {
            header

            if questions.count > 1 {
                HStack(spacing: 6) {
                    ForEach(Array(questions.enumerated()), id: \.offset) { index, item in
                        QuestionTab(title: item.header ?? "Question \(index + 1)", selected: index == page,
                                    answered: draft.answer(questions, index) != nil) {
                            actions.showQuestion(approval.id, index)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                if questions.count == 1, let tag = question.header, !tag.isEmpty {
                    Text(tag.uppercased())
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(Color.orange.opacity(0.9))
                }
                Text(question.question)
                    .font(.system(size: 13.5, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if question.multiSelect {
                    Text("Pick any")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }

            VStack(spacing: 5) {
                ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                    OptionRow(number: index + 1, option: option, multi: question.multiSelect,
                              selected: draft.picks.indices.contains(page) && draft.picks[page].contains(index)) {
                        actions.pickOption(approval.id, index)
                    }
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "pencil")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
                TextField(question.multiSelect ? "Add something else…" : "Or type your own answer…", text: otherBinding)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .onSubmit { actions.advanceQuestions(approval.id) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.07)))

            HStack(spacing: 8) {
                Button { actions.answerInApp(approval.id) } label: {
                    Label("Answer in \(JumpBack.appName(context: approval.context) ?? "the app")", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(NotchButtonStyle(kind: .quiet))
                .help("Leave this question to the app; the notch lets go of it")
                Spacer()
                Button { actions.advanceQuestions(approval.id) } label: { ShortcutLabel(title: sendTitle, keys: "↩") }
                    .buttonStyle(NotchButtonStyle(kind: .primary))
                    .disabled(draft.answer(questions, page) == nil)
            }

            HintLine(text: hint)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 10)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "questionmark.bubble.fill")
                .font(.system(size: 11))
                .foregroundStyle(Color.orange)
            Text("Claude asks · \(approval.sessionName ?? approval.payload.projectName)")
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 8)
            if total > 1 {
                HStack(spacing: 2) {
                    Button { actions.movePending(-1) } label: { Image(systemName: "chevron.left") }
                    Text("\(position) of \(total)").monospacedDigit()
                    Button { actions.movePending(1) } label: { Image(systemName: "chevron.right") }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.6))
            }
        }
    }

    private var otherBinding: Binding<String> {
        Binding(get: { draft.other.indices.contains(page) ? draft.other[page] : "" },
                set: { actions.setOtherAnswer(approval.id, $0) })
    }

    private var sendTitle: String {
        questions.count == 1 || draft.isComplete(questions) ? "Send" : "Next"
    }

    private var hint: String? {
        guard focused else { return Hints.visible ? "⌃⌥N to answer with the keys · Claude waits for you" : nil }
        let count = questions[page].options.count
        return "1–\(count) to pick · ↩ \(sendTitle.lowercased())" + (questions.count > 1 ? " · tab next question" : "") + " · esc to close"
    }
}

private struct QuestionTab: View {
    let title: String
    let selected: Bool
    let answered: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if answered { Image(systemName: "checkmark").font(.system(size: 8.5, weight: .bold)) }
                Text(title).lineLimit(1)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(selected ? .black : .white.opacity(answered ? 0.85 : 0.6))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(selected ? Color.white : Color.white.opacity(0.1)))
        }
        .buttonStyle(.plain)
    }
}

private struct OptionRow: View {
    let number: Int
    let option: ClaudeQuestion.Option
    let multi: Bool
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let recommended = option.label.hasSuffix("(Recommended)")
        let label = recommended ? String(option.label.dropLast("(Recommended)".count)).trimmingCharacters(in: .whitespaces) : option.label
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Text("\(number)")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(selected ? .black : .white.opacity(0.55))
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(selected ? Color.orange : Color.white.opacity(0.1)))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(label)
                            .font(.system(size: 12.5, weight: .semibold))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        if recommended {
                            Text("Recommended")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(Color.orange)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.orange.opacity(0.15)))
                        }
                    }
                    if let description = option.description {
                        Text(description)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                if multi {
                    Image(systemName: selected ? "checkmark.square.fill" : "square")
                        .font(.system(size: 13))
                        .foregroundStyle(selected ? Color.orange : .white.opacity(0.35))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(selected ? 0.16 : 0.07)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(selected ? Color.orange.opacity(0.7) : .clear, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Question

/// An agent's notch_ask: the question and one button per option.
struct QuestionCard: View {
    let question: PendingQuestion
    let position: Int
    let total: Int
    let focused: Bool
    let actions: NotchActions

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "questionmark.bubble.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(question.agent == .codex ? Color.cyan : Color.orange)
                Text("\(question.agent.displayName) asks · \(question.project)")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if total > 1 {
                    HStack(spacing: 2) {
                        Button { actions.moveQuestion(-1) } label: { Image(systemName: "chevron.left") }
                        Text("\(position) of \(total)").monospacedDigit()
                        Button { actions.moveQuestion(1) } label: { Image(systemName: "chevron.right") }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
                }
            }

            Text(question.question)
                .font(.system(size: 13, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)

            if let detail = question.detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 6) {
                ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                    Button { actions.answerQuestion(question.id, index) } label: {
                        // The same numbered row as on Claude's own question card.
                        HStack(alignment: .center, spacing: 10) {
                            Text("\(index + 1)")
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.55))
                                .frame(width: 18, height: 18)
                                .background(Circle().fill(Color.white.opacity(0.1)))
                            Text(option)
                                .font(.system(size: 12.5, weight: .semibold))
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.1)))
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            HintLine(text: focused ? "1–\(question.options.count) to pick · esc to close" : Hints.visible ? "⌃⌥N to pick with the keys · the agent waits for you" : nil)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 10)
    }
}

struct RiskBadge: View {
    let risk: RiskAssessment

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(risk.level.color).frame(width: 6, height: 6)
            Text(risk.reason.isEmpty ? risk.level.label : risk.reason)
                .lineLimit(1)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(risk.level.color)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(risk.level.color.opacity(0.14)))
        .help(risk.level.label)
    }
}

struct ShortcutLabel: View {
    let title: String
    let keys: String
    /// Shows that Touch ID (or the Mac password) comes first.
    var lock = false

    var body: some View {
        HStack(spacing: 5) {
            if lock { Image(systemName: "touchid").font(.system(size: 11, weight: .semibold)) }
            Text(title)
            Text(keys).opacity(0.5).font(.system(size: 11, weight: .regular))
        }
    }
}

struct NotchButtonStyle: ButtonStyle {
    enum Kind {
        case primary
        case secondary
        case quiet
    }

    let kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: kind == .quiet ? .regular : .semibold))
            .padding(.horizontal, kind == .quiet ? 4 : 13)
            .padding(.vertical, 6)
            .foregroundStyle(kind == .primary ? Color.black : Color.white.opacity(kind == .quiet ? 0.6 : 1))
            .background(Capsule().fill(kind == .primary ? Color.white : kind == .secondary ? Color.white.opacity(0.14) : Color.clear))
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

struct DiffView: View {
    let lines: [DiffLine]
    /// Every line in full, in a box that scrolls, instead of the first few.
    var unfolded = false
    static let maxLines = CardText.diffLines
    /// How many rows one long line may wrap onto.
    static let maxWrappedRows = CardText.diffRows

    var body: some View {
        let box = RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.05))
        if unfolded {
            let rows = lines.reduce(0) { $0 + max(1, CardText.rows($1.text, width: CardText.diffWidth)) }
            ScrollBox(estimated: CGFloat(rows) * 15 + 10, background: box) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        row(line)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 5)
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.prefix(Self.maxLines).enumerated()), id: \.offset) { _, line in
                    row(line)
                }
                if lines.count > Self.maxLines {
                    Text("… \(lines.count - Self.maxLines) more lines")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.6))
                        .padding(.top, 3)
                        .padding(.leading, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 5)
            .background(box)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    @ViewBuilder
    private func row(_ line: DiffLine) -> some View {
        switch line.kind {
        case .skipped:
            Text("⋯ \(line.text)")
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.58))
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
        default:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(line.kind == .added ? "+" : line.kind == .removed ? "−" : " ")
                    .frame(width: 8)
                    .foregroundStyle(line.kind == .added ? Color.green : line.kind == .removed ? Color.red : Color.clear)
                // A long line wraps, so the whole change can be read before it is allowed.
                Text(line.text.isEmpty ? " " : CardText.visible(line.text))
                    .lineLimit(unfolded ? nil : Self.maxWrappedRows)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.white.opacity(line.kind == .same ? 0.55 : 0.95))
            }
            .font(.system(size: 11, design: .monospaced))
            .padding(.horizontal, 8)
            .padding(.vertical, 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(line.kind == .added ? Color.green.opacity(0.16) : line.kind == .removed ? Color.red.opacity(0.18) : Color.clear)
        }
    }
}

// MARK: - Dashboard

struct DashboardView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var tasks: TasksModel
    @ObservedObject var focus: FocusModel
    @ObservedObject var clipboard: ClipboardModel
    @ObservedObject var pullRequests: PullRequestsModel
    @ObservedObject var calendar: CalendarModel
    @ObservedObject var media: MediaModel
    @ObservedObject var state: ScreenState
    let actions: NotchActions
    static let maxRows = 6
    /// How far the arrows under and over the list move it.
    static let scrollStep = 3

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            PageRail(pages: state.visiblePages, selected: state.page, badge: badge) { state.page = $0 }
                .frame(width: NotchPanelController.railWidth)
            pageColumn
        }
        // The line between the rail and the page, as tall as whichever is taller.
        .overlay(alignment: .leading) {
            Rectangle().fill(.white.opacity(0.08)).frame(width: 1)
                .padding(.vertical, 10)
                .offset(x: NotchPanelController.railWidth)
        }
    }

    /// The page on show, with its name and the focus chip over it.
    private var pageColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(state.page.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(state.page.tint?.title ?? .white)
                Spacer(minLength: 4)
                FocusChip(focus: focus, open: state.focusOpen) { state.focusOpen.toggle() }
                    .fixedSize()
            }

            if state.focusOpen {
                FocusRow(focus: focus)
            }

            switch state.page {
            case .today: TodayPage(app: app, tasks: tasks, focus: focus, calendar: calendar, state: state, actions: actions)
            case .sessions: sessionsPage
            case .tasks: TasksPage(tasks: tasks)
            case .notes: NotesPage(tasks: tasks)
            case .clipboard: ClipboardPage(clipboard: clipboard, state: state, actions: actions)
            case .pullRequests: PullRequestsPage(pullRequests: pullRequests, actions: actions)
            case .calendar: CalendarPage(calendar: calendar)
            case .media: MediaPage(media: media)
            }

            HintLine(text: hint)
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func badge(_ page: NotchPage) -> Int? {
        switch page {
        case .sessions: return app.sessions.isEmpty ? nil : app.sessions.count
        case .tasks: return tasks.dueTodayCount == 0 ? nil : tasks.dueTodayCount
        case .today, .notes, .clipboard: return nil
        case .pullRequests: return pullRequests.attentionCount == 0 ? nil : pullRequests.attentionCount
        // A meeting under way or starting within 10 minutes.
        case .calendar:
            guard let next = calendar.upNext, next.start.timeIntervalSince(calendar.now) <= 600 else { return nil }
            return 1
        case .media: return nil
        }
    }

    private var hint: String? {
        guard state.hasFocus || Hints.visible else { return nil }
        let pageKeys = NotchPage.keysLabel(state.visiblePages.count)
        switch state.page {
        case .today: return state.hasFocus ? "Click a session to jump back · \(pageKeys) pages · esc close" : "Click a session to jump back · a card's title opens its page"
        case .clipboard: return state.hasFocus ? "1–9 or ↩ copy · ↑↓ choose · ⌘⌫ remove · \(pageKeys) pages · esc close" : "Click one to copy it again · \(HotKey.clipboard.label) for the keys"
        case .pullRequests: return "Click one to open it · looked at every 2 minutes with gh"
        case .sessions: return state.hasFocus ? "↑↓ choose · space peek · ↩ jump back · \(pageKeys) pages · esc close" : "Click a session to peek · ↗ jumps back · ⌃⌥N for the keys"
        case .tasks: return "Plain dates work: “tomorrow 5pm”, “Friday”, “at 3” · hover a task for more"
        case .notes: return tasks.access == .allowed ? "Saved as you type · ⌘↩ turns the line into a task" : "Saved as you type"
        case .calendar: return "Join opens the call · a heads-up comes a minute before each meeting"
        case .media: return state.hasFocus ? "space play or pause · ←→ previous and next · \(pageKeys) pages · esc close" : "Spotify and Music · \(HotKey.openNotch.label) for the keys"
        }
    }

    @ViewBuilder
    private var sessionsPage: some View {

            if app.sessions.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No sessions yet. Sessions appear when Claude Code or Codex starts with the Masthead hooks set up.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.65))
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Set up…") { actions.openSetup() }
                        .buttonStyle(NotchButtonStyle(kind: .secondary))
                }
            } else {
                VStack(spacing: 2) {
                    let first = RowWindow.clamp(first: state.firstRow, count: app.sessions.count, size: Self.maxRows)
                    if first > 0 {
                        MoreRowsButton(title: "↑ \(first) earlier") { state.firstRow = max(0, first - Self.scrollStep) }
                    }
                    ForEach(Array(app.sessions.enumerated()).dropFirst(first).prefix(Self.maxRows), id: \.element.id) { index, session in
                        SessionRow(session: session, selected: state.hasFocus && index == state.selectedRow,
                                   canReply: actions.canReply(session.id), onReply: { state.replyingTo = session.id },
                                   peeking: state.peekingAt == session.id, onJump: { actions.jumpToSession(session.id) })
                            .contentShape(Rectangle())
                            .onTapGesture { state.peekingAt = state.peekingAt == session.id ? nil : session.id }
                        if state.peekingAt == session.id {
                            SessionPeekView(session: session) { actions.jumpToSession(session.id) }
                        }
                        if state.replyingTo == session.id {
                            ReplyField(project: session.name,
                                       send: { text in
                                           actions.reply(session.id, text)
                                           state.replyingTo = nil
                                       },
                                       cancel: { state.replyingTo = nil })
                        }
                    }
                    let below = app.sessions.count - first - Self.maxRows
                    if below > 0 {
                        MoreRowsButton(title: "↓ \(below) more") {
                            state.firstRow = RowWindow.clamp(first: first + Self.scrollStep, count: app.sessions.count, size: Self.maxRows)
                        }
                    }
                }
            }

            // Room for the peek: the recent alerts step aside too.
            if state.peekingAt == nil, !app.alertLog.entries.isEmpty {
                RecentAlertsSection(app: app, state: state, actions: actions)
            }

            if !app.clips.isEmpty {
                ClipStrip(clips: app.clips, state: state, actions: actions)
            }

            // Room for the peek or a clip preview: the usage bars step aside while one is open.
            if state.peekingAt == nil, state.previewingClip == nil {
                UsageSection(usage: app.usage, forecast: app.forecastText)
            }
    }
}

/// The pages down the left of the open notch, one icon each, in order of their ⌘ number.
struct PageRail: View {
    let pages: [NotchPage]
    let selected: NotchPage
    let badge: (NotchPage) -> Int?
    let select: (NotchPage) -> Void

    var body: some View {
        VStack(spacing: pages.count > 6 ? 3 : 4) {
            ForEach(Array(pages.enumerated()), id: \.element) { index, page in
                PageTab(page: page, badge: badge(page), selected: selected == page, key: index + 1, compact: pages.count > 6) { select(page) }
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
    }
}

/// A page's button in the rail: its icon in the section's colour, on a filled square when selected; a number in
/// the corner when the page has something waiting.
struct PageTab: View {
    let page: NotchPage
    let badge: Int?
    let selected: Bool
    let key: Int
    /// Shorter tabs when the rail holds more than six, so it doesn't make every page taller.
    var compact = false
    let action: () -> Void

    private var accent: Color { page.tint?.accent ?? .white.opacity(0.85) }
    private var titleColor: Color { page.tint?.title ?? .white }
    private var fill: Color { page.tint?.row ?? .white.opacity(0.18) }
    private static let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

    var body: some View {
        Button(action: action) {
            Image(systemName: page.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(selected ? titleColor : accent)
                .frame(width: 34, height: compact ? 25 : 30)
                .background(Self.shape.fill(selected ? fill : Color.white.opacity(0.06)))
                .overlay(alignment: .topTrailing) {
                    if let badge {
                        Text(badge > 99 ? "99+" : "\(badge)")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(accent))
                            .fixedSize()
                            .offset(x: 5, y: -4)
                    }
                }
                .contentShape(Self.shape)
        }
        .buttonStyle(.plain)
        .help("\(page.title) · ⌘\(key)")
        .accessibilityLabel(page.title)
        .accessibilityValue(badge.map { "\($0)" } ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SessionRow: View {
    let session: AgentSession
    let selected: Bool
    var canReply = false
    var onReply: () -> Void = {}
    var peeking = false
    var onJump: () -> Void = {}

    var body: some View {
        HStack(spacing: 9) {
            StatusDot(status: session.status)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(session.name)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if session.agent != .claude {
                        Text(session.agent == .codex ? "Codex" : "Chat")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill((session.agent == .codex ? Color.cyan : Color.orange).opacity(0.25)))
                    }
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text("\(session.status.label) · \(shortAge(since: session.statusSince, now: context.date))")
                            .font(.system(size: 11))
                            .foregroundStyle(session.status.color.opacity(0.9))
                            .fixedSize()
                    }
                    .fixedSize()
                    if let model = session.model {
                        Text(model).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.5)).fixedSize()
                    }
                }
                if let progress = session.progress {
                    ProgressLine(progress: progress)
                } else if let peek = session.peek, let current = peek.current, session.status == .working || session.status == .needsYou {
                    // Working through a plan: which step, of how many.
                    (Text("Step \(peek.done + 1) of \(peek.steps.count) ").foregroundColor(SessionStatus.working.color.opacity(0.9))
                        + Text(current.title).foregroundColor(.white.opacity(0.6)))
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else if session.status == .working, let step = session.peek?.recentSteps.last {
                    PeekStepLine(step: step)
                } else if let line = secondLine {
                    line
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 4)
            if let cost = session.costUsd, cost >= 0.01 {
                Text(String(format: "$%.2f", cost))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.58))
                    .help("Claude Code's estimate for this session")
            }
            if canReply {
                Button(action: onReply) { Image(systemName: "text.bubble") }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.65))
                    .help("Type a reply into this session")
            }
            Button(action: onJump) {
                Image(systemName: "arrow.up.forward.app")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(selected || peeking ? 0.8 : 0.4))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Jump to this session")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(selected ? 0.12 : 0.04)))
    }

    /// The project folder, when the heading is a title, then the last message.
    private var secondLine: Text? {
        let project = session.name == session.project ? nil : session.project
        let message = session.lastMessage.flatMap { $0.isEmpty ? nil : $0 }
        switch (project, message) {
        case let (project?, message?):
            return Text(project).foregroundColor(.white.opacity(0.68)) + Text(" · " + message).foregroundColor(.white.opacity(0.5))
        case let (project?, nil):
            return Text(project).foregroundColor(.white.opacity(0.68))
        case let (nil, message?):
            return Text(message).foregroundColor(.white.opacity(0.5))
        case (nil, nil):
            return nil
        }
    }
}

/// notch_progress on a session: an optional bar and the agent's one-line status.
struct ProgressLine: View {
    let progress: SessionProgress

    var body: some View {
        HStack(spacing: 7) {
            if let percent = progress.percent {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.12))
                        Capsule().fill(SessionStatus.working.color).frame(width: max(3, geometry.size.width * percent / 100))
                    }
                }
                .frame(width: 70, height: 4)
                Text("\(percent.wholeNumber)%").font(.system(size: 11, weight: .semibold)).monospacedDigit()
            }
            Text((progress.title.map { "\($0): " } ?? "") + progress.message)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.65))
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

/// A one-line reply typed into the session's terminal tab.
struct ReplyField: View {
    let project: String
    let send: (String) -> Void
    let cancel: () -> Void
    @State private var text = ""

    var body: some View {
        HStack(spacing: 6) {
            TextField("Reply to \(project)", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .onSubmit { submit() }
            Button("Send") { submit() }
                .buttonStyle(NotchButtonStyle(kind: .primary))
                .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            Button(action: cancel) { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.62))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.1)))
    }

    private func submit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        send(trimmed)
    }
}

struct UsageSection: View {
    let usage: UsageState?
    var forecast: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let usage, usage.fiveHour != nil || usage.sevenDay != nil {
                if let window = usage.fiveHour { UsageBar(name: "5-hour", window: window) }
                if let forecast {
                    Text(forecast)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.62))
                        .padding(.leading, 52)
                }
                if let window = usage.sevenDay { UsageBar(name: "7-day", window: window) }
            } else {
                Text("Usage limits show after Claude Code's next reply.")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.58))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 2)
    }
}

struct UsageBar: View {
    let name: String
    let window: UsageWindow

    var body: some View {
        let fraction = min(max(window.usedPercent / 100, 0), 1)
        let color: Color = window.usedPercent >= 90 ? Color(red: 1, green: 0.36, blue: 0.33) : window.usedPercent >= 70 ? .orange : Color(red: 0.38, green: 0.64, blue: 1)
        HStack(spacing: 8) {
            Text(name)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.6))
                .frame(width: 44, alignment: .leading)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.1))
                    Capsule().fill(color).frame(width: max(4, geometry.size.width * fraction))
                }
            }
            .frame(height: 5)
            Text("\(window.usedPercent.wholeNumber)%")
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .frame(width: 34, alignment: .trailing)
            Text(window.resetsAt.map { "resets \(StatusLineText.clock($0))" } ?? "")
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.58))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                // "resets Thu 12:15 PM" is longer than "resets Thu 12:15".
                .frame(width: ClockStyle.usesTwentyFourHour ? 92 : 112, alignment: .leading)
        }
    }
}

// MARK: - Toast

struct ToastView: View {
    let toast: Toast
    /// Snooze and Done on a reminder.
    var act: (ReminderAction) -> Void = { _ in }

    var body: some View {
        if toast.kind == .reminder {
            ReminderToast(toast: toast, act: act)
        } else {
            alertBody
        }
    }

    private var alertBody: some View {
        HStack(alignment: toast.clip == nil ? .top : .center, spacing: 10) {
            if let clip = toast.clip {
                ClipImage(clip: clip, size: CGSize(width: 76, height: 48))
            } else {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 18)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(toast.title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                if let detail = toast.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var icon: String { toast.kind.icon }
    private var color: Color { toast.kind.color }
}

/// The mark and colour of each kind of alert, shared by the alert itself and the Recent alerts list.
extension Toast.Kind {
    var icon: String {
        switch self {
        case .finished: return "checkmark.circle.fill"
        case .failed: return "xmark.octagon.fill"
        case .waiting: return "hourglass"
        case .needsYou: return "exclamationmark.bubble.fill"
        case .limit: return "gauge.with.dots.needle.67percent"
        case .stuck: return "arrow.triangle.2.circlepath"
        case .note(let level):
            switch level {
            case .info: return "info.circle.fill"
            case .success: return "checkmark.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .error: return "xmark.octagon.fill"
            }
        case .wrapUp: return "list.bullet.rectangle.portrait.fill"
        case .clip: return "photo"
        case .reminder: return "bell.fill"
        case .focusDone: return "timer"
        case .copied: return "doc.on.clipboard"
        case .pullRequest: return "arrow.triangle.pull"
        case .collision: return "arrow.triangle.merge"
        case .meeting: return "calendar"
        case .update: return "arrow.down.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .finished: return SessionStatus.done.color
        case .failed: return SessionStatus.failed("").color
        case .waiting: return .yellow
        case .needsYou, .limit, .stuck, .collision: return .orange
        case .note(let level):
            switch level {
            case .info: return SessionStatus.working.color
            case .success: return SessionStatus.done.color
            case .warning: return .orange
            case .error: return SessionStatus.failed("").color
            }
        case .wrapUp, .clip: return SessionStatus.working.color
        case .reminder: return .orange
        case .focusDone, .copied: return SessionStatus.done.color
        case .pullRequest: return SessionStatus.working.color
        case .meeting: return SectionTint.calendar.accent
        case .update: return SessionStatus.working.color
        }
    }}

// MARK: - Clips

/// The newest screenshots, recordings and dropped files: drag one out, click to copy, right-click for more.
struct ClipStrip: View {
    let clips: [Clip]
    @ObservedObject var state: ScreenState
    let actions: NotchActions
    static let tileSize = CGSize(width: 66, height: 44)
    /// How long the pointer rests on a tile before its preview opens, so passing over the strip doesn't open one.
    static let previewDelay: Duration = .milliseconds(300)
    /// The tile, or the preview itself, under the pointer.
    @State private var hovered: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Clips").font(.system(size: 12, weight: .semibold))
                Text("drag into Claude or any app · click to copy")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.58))
                    .lineLimit(1)
                Spacer()
                Button("Clear") { actions.clearClips() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.62))
                    .help("Take every clip out of the notch; the files stay where they are")
            }
            HStack(spacing: 6) {
                ForEach(clips.prefix(ClipShelf.limit)) { clip in
                    ClipTile(clip: clip, actions: actions, previewing: state.previewingClip == clip.id) { inside in
                        if inside { hovered = clip.id } else if hovered == clip.id { hovered = nil }
                    }
                }
                Spacer(minLength: 0)
            }
            // Under the tiles, so opening it leaves them where the pointer is; the notch grows taller, not wider.
            if let id = state.previewingClip, let clip = clips.first(where: { $0.id == id }) {
                ClipPreview(clip: clip, actions: actions)
                    .onHover { inside in
                        if inside { hovered = clip.id } else if hovered == clip.id { hovered = nil }
                    }
            }
        }
        .task(id: hovered) { await follow(hovered) }
    }

    /// Opens the hovered clip's preview after a short rest (at once when one is already open, so moving along
    /// the strip switches it), and closes it a moment after the pointer leaves the tiles and the preview.
    private func follow(_ id: UUID?) async {
        if let id {
            if state.previewingClip == nil {
                try? await Task.sleep(for: Self.previewDelay)
                guard !Task.isCancelled else { return }
            }
            if state.previewingClip != id { state.previewingClip = id }
        } else {
            // Long enough for the pointer to cross the gap between a tile and the preview.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, state.previewingClip != nil else { return }
            state.previewingClip = nil
        }
    }
}

/// A clip at a size that can be read, under the strip: drag it out or click to copy, like its tile.
struct ClipPreview: View {
    let clip: Clip
    let actions: NotchActions
    static let height: CGFloat = 240
    @State private var image: NSImage?
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.06))
                // The tile's small picture stands in until the sharp one is made.
                if let picture = image ?? ClipThumbnails.previews.cached(clip) ?? ClipThumbnails.shared.cached(clip) {
                    Image(nsImage: picture)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .padding(6)
                }
                if copied {
                    Text("Copied")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(.black.opacity(0.7)))
                }
            }
            // A fixed height, so the notch knows how tall it gets before the picture arrives.
            .frame(maxWidth: .infinity)
            .frame(height: Self.height)
            .contentShape(Rectangle())
            .modifier(ClipDrag(clip: clip))
            .onTapGesture(perform: copy)

            Text(clip.name)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .task(id: clip.path) { image = await ClipThumbnails.previews.load(clip) }
    }

    private func copy() {
        actions.copyClip(clip, false)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
    }
}

struct ClipTile: View {
    let clip: Clip
    let actions: NotchActions
    /// Its preview is open under the strip.
    var previewing = false
    /// The pointer came onto the tile (true) or left it (false).
    var onHover: (Bool) -> Void = { _ in }
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        ClipImage(clip: clip, size: ClipStrip.tileSize)
            .overlay {
                if copied {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.black.opacity(0.6))
                        Text("Copied").font(.system(size: 11, weight: .semibold))
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                if hovering && !copied {
                    Button { actions.removeClip(clip.id) } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.white, .black.opacity(0.6))
                    }
                    .buttonStyle(.plain)
                    .padding(3)
                    .help("Take it out of the notch; the file stays")
                }
            }
            .overlay {
                if previewing {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(.white.opacity(0.85), lineWidth: 1.5)
                }
            }
            .contentShape(Rectangle())
            .onHover { inside in
                hovering = inside
                onHover(inside)
            }
            .modifier(ClipDrag(clip: clip))
            .onTapGesture { copy() }
            .contextMenu {
                Button("Copy") { copy() }
                Button("Show in Finder") { actions.revealClip(clip) }
                Divider()
                Button("Remove from the Notch") { actions.removeClip(clip.id) }
            }
            .help(clip.name)
    }

    private func copy() {
        actions.copyClip(clip, false)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
    }
}

/// A clip's picture: the screenshot itself, a recording's first frame with a play mark, or a file's preview.
struct ClipImage: View {
    let clip: Clip
    let size: CGSize
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(0.08))
            if let image = image ?? ClipThumbnails.shared.cached(clip) {
                if clip.kind == .file {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).padding(4)
                } else {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(.white.opacity(0.15)))
        .overlay(alignment: .bottomLeading) {
            if clip.kind == .recording {
                Image(systemName: "play.fill")
                    .font(.system(size: 8, weight: .bold))
                    .padding(3)
                    .background(Circle().fill(.black.opacity(0.6)))
                    .padding(3)
            }
        }
        .task(id: clip.path) { image = await ClipThumbnails.shared.load(clip) }
    }
}

/// Lets a clip be dragged out of the notch as its file. Nothing for views without a clip.
struct ClipDrag: ViewModifier {
    let clip: Clip?

    func body(content: Content) -> some View {
        if let clip {
            content.onDrag { ClipPasteboard.dragItem(clip) }
        } else {
            content
        }
    }
}

/// Over the open notch while files are dragged onto it.
struct DropHint: View {
    let topInset: CGFloat

    var body: some View {
        ZStack {
            Color.black.opacity(0.75)
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                .foregroundStyle(.white.opacity(0.62))
                .padding(10)
            Label("Drop to keep it in the notch", systemImage: "tray.and.arrow.down.fill")
                .font(.system(size: 12.5, weight: .semibold))
        }
        .padding(.top, topInset)
        .allowsHitTesting(false)
    }
}

// MARK: - Session peek

/// Under a session's row: its plan (the step being worked on in blue) and Claude's last reply, without switching apps.
struct SessionPeekView: View {
    let session: AgentSession
    let jump: () -> Void
    static let maxSteps = 7
    static let replyLines = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let peek = session.peek, !peek.isEmpty {
                if !peek.steps.isEmpty { plan(peek) }
                if !peek.recentSteps.isEmpty { PeekStepsView(steps: peek.recentSteps) }
                if let reply = peek.lastReply { lastReply(reply, at: peek.repliedAt) }
            } else {
                Text(session.agent == .codex ? "Peeking works for Claude sessions; Codex keeps its history differently."
                     : session.agent == .claudeApp ? "Claude app chats only show what they send with the notch tools; their history stays in the app."
                     : "Nothing to show yet: Claude hasn't replied or made a plan in this session since Masthead started.")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.62))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(action: jump) {
                    Label("Open \(JumpBack.appName(context: session.context) ?? "the session")", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(NotchButtonStyle(kind: .quiet))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.06)))
    }

    @ViewBuilder
    private func plan(_ peek: SessionPeek) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(peek.isFinished ? "Plan · all \(peek.steps.count) done" : "Plan · \(peek.done) of \(peek.steps.count) done")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.62))
            let window = Self.window(peek)
            if window.lowerBound > 0 {
                Text("\(window.lowerBound) done before").font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).padding(.leading, 18)
            }
            ForEach(Array(peek.steps[window].enumerated()), id: \.offset) { _, step in
                HStack(spacing: 6) {
                    Image(systemName: step.status == .completed ? "checkmark.circle.fill" : step.status == .inProgress ? "circle.dotted.circle" : "circle")
                        .font(.system(size: 11))
                        .foregroundStyle(step.status == .completed ? SessionStatus.done.color : step.status == .inProgress ? SessionStatus.working.color : .white.opacity(0.35))
                        .frame(width: 12)
                    Text(step.title)
                        .font(.system(size: 11.5, weight: step.status == .inProgress ? .semibold : .regular))
                        .foregroundStyle(.white.opacity(step.status == .completed ? 0.55 : 0.9))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            if window.upperBound < peek.steps.count {
                Text("+\(peek.steps.count - window.upperBound) more").font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).padding(.leading, 18)
            }
        }
    }

    /// At most `maxSteps` steps, keeping the one being worked on in view.
    static func window(_ peek: SessionPeek) -> Range<Int> {
        let count = peek.steps.count
        guard count > maxSteps else { return 0..<count }
        let focus = peek.steps.firstIndex { $0.status == .inProgress } ?? peek.steps.firstIndex { $0.status == .pending } ?? count - 1
        let start = min(max(focus - 2, 0), count - maxSteps)
        return start..<(start + maxSteps)
    }

    @ViewBuilder
    private func lastReply(_ reply: String, at date: Date?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text("Last reply" + (date.map { " · \(shortAge(since: $0, now: context.date))" } ?? ""))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.62))
            }
            Text(ApprovalCard.markdown(reply.components(separatedBy: "\n")))
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(Self.replyLines)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Hints

/// The how-to lines under each page and card. They show for the first opens; after that only the lines that go with
/// the keyboard, which change with what the keys do.
enum Hints {
    static let opensWithHints = 40
    /// Decided once per run, so a page keeps its height while the app is running.
    static let visible = AppDefaults.store.integer(forKey: "notchOpens") < opensWithHints

    static func countOpen() {
        let opens = AppDefaults.store.integer(forKey: "notchOpens")
        if opens < opensWithHints { AppDefaults.store.set(opens + 1, forKey: "notchOpens") }
    }
}

struct HintLine: View {
    let text: String?

    var body: some View {
        if let text, !text.isEmpty {
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.55))
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}
