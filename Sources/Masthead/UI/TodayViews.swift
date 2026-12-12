import MastheadCore
import SwiftUI

/// The first page of the open notch: sessions, the next tasks and the focus timer side by side, usage underneath.
struct TodayPage: View {
    @ObservedObject var app: AppModel
    @ObservedObject var tasks: TasksModel
    @ObservedObject var focus: FocusModel
    @ObservedObject var calendar: CalendarModel
    @ObservedObject var state: ScreenState
    let actions: NotchActions
    static let maxRows = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                // A card leaves with its page (Settings → Notch pages); Focus has no page, so it always stays.
                if state.visiblePages.contains(.sessions) { sessionsCard }
                if state.visiblePages.contains(.tasks) { tasksCard }
                focusCard
            }
            // The three cards are as tall as the tallest one.
            .fixedSize(horizontal: false, vertical: true)

            // The meeting under way or next today, while the Calendar page is on the rail.
            if state.visiblePages.contains(.calendar), calendar.access == .allowed, let next = calendar.upNext,
               Calendar.current.isDateInToday(next.start) || next.start <= calendar.now {
                UpNextCard(event: next, now: calendar.now) { calendar.join(next) }
                    .contentShape(Rectangle())
                    .onTapGesture { state.open(.calendar) }
                    .help("Open Calendar")
            }

            if !app.alertLog.entries.isEmpty {
                RecentAlertsSection(app: app, state: state, actions: actions)
            }
            UsageSection(usage: app.usage, forecast: app.forecastText)
        }
    }

    // MARK: Sessions

    private var sessionsCard: some View {
        TodayCard(tint: .sessions, title: "Sessions", symbol: "terminal", count: app.sessions.isEmpty ? nil : app.sessions.count,
                  open: { state.open(.sessions) }) {
            if app.sessions.isEmpty {
                TodayNote(text: "No sessions yet. They appear when Claude Code or Codex starts.")
            } else {
                ForEach(app.sessions.prefix(Self.maxRows)) { session in
                    Button { actions.jumpToSession(session.id) } label: {
                        HStack(spacing: 7) {
                            StatusDot(status: session.status, size: 7)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(session.name)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                TimelineView(.periodic(from: .now, by: 30)) { context in
                                    Text("\(session.status.label) · \(shortAge(since: session.statusSince, now: context.date))")
                                        .font(.system(size: 11))
                                        .foregroundStyle(session.status.color.opacity(0.95))
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .todayRow(.sessions)
                    }
                    .buttonStyle(.plain)
                    .help("Jump back to \(session.name)")
                }
                if app.sessions.count > Self.maxRows {
                    TodayMore(tint: .sessions, text: "+\(app.sessions.count - Self.maxRows) more") { state.open(.sessions) }
                }
            }
        }
    }

    // MARK: Tasks

    private var tasksCard: some View {
        TodayCard(tint: .tasks, title: "Tasks", symbol: "checklist", count: tasks.dueTodayCount == 0 ? nil : tasks.dueTodayCount,
                  open: { state.open(.tasks) }) {
            switch tasks.access {
            case .notAsked:
                TodayNote(text: "Tasks live in a Reminders list called “Masthead”.")
                TodayMore(tint: .tasks, text: "Use Reminders") { tasks.requestAccess() }
            case .denied:
                TodayNote(text: "Masthead isn't allowed to use Reminders. Allow it in System Settings.")
            case .allowed:
                if tasks.items.isEmpty {
                    TodayNote(text: "Nothing to do. Add one on the Tasks page.")
                } else {
                    ForEach(tasks.items.prefix(Self.maxRows)) { task in
                        HStack(spacing: 7) {
                            Button { tasks.complete(task.id) } label: {
                                Image(systemName: "circle")
                                    .font(.system(size: 13))
                                    .foregroundStyle(SectionTint.tasks.accent)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Done")
                            .accessibilityLabel("Complete \(task.title)")
                            Text(task.title)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 0)
                        }
                        .todayRow(.tasks)
                    }
                    if tasks.items.count > Self.maxRows {
                        TodayMore(tint: .tasks, text: "+\(tasks.items.count - Self.maxRows) more") { state.open(.tasks) }
                    }
                }
            }
        }
    }

    // MARK: Focus

    private var focusCard: some View {
        TodayCard(tint: .focus, title: "Focus", symbol: "timer", count: nil, open: nil) {
            if let session = focus.session {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(FocusText.clock(session.remaining(now: context.date)))
                        .font(.system(size: 26, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(session.isPaused ? SectionTint.focus.title.opacity(0.6) : SectionTint.focus.title)
                }
                TodayNote(text: session.isPaused ? "paused" : "left of \(FocusText.length(session.plannedSeconds))")
                HStack(spacing: 4) {
                    TodayChip(tint: .focus, text: session.isPaused ? "Resume" : "Pause") { session.isPaused ? focus.resume() : focus.pause() }
                    TodayChip(tint: .focus, text: "+5 min") { focus.addFive() }
                    TodayChip(tint: .focus, text: "End") { focus.end() }
                }
            } else {
                TodayNote(text: "Start a focus session. Alerts that can wait are held.")
                HStack(spacing: 4) {
                    ForEach(FocusModel.lengths, id: \.self) { minutes in
                        TodayChip(tint: .focus, text: "\(minutes) min") { focus.start(minutes: minutes) }
                    }
                }
            }
        }
    }
}

/// A coloured card on the Today page: an icon and title (a button to the section's page), then its rows.
private struct TodayCard<Content: View>: View {
    let tint: SectionTint
    let title: String
    let symbol: String
    let count: Int?
    /// Where the title goes; nil when the section has no page of its own.
    let open: (() -> Void)?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button { open?() } label: {
                HStack(spacing: 6) {
                    Image(systemName: symbol)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tint.accent)
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tint.title)
                    if let count {
                        Text("\(count)")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(tint.title)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(tint.row))
                    }
                    Spacer(minLength: 0)
                    if open != nil {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(tint.accent.opacity(0.8))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(open == nil)
            .help(open == nil ? title : "Open \(title)")
            .padding(.bottom, 2)

            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.card))
    }
}

/// A line of quiet wording inside a card.
private struct TodayNote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.white.opacity(0.75))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A small text button under a card's rows.
private struct TodayMore: View {
    let tint: SectionTint
    let text: String
    let action: () -> Void

    var body: some View {
        Button(text, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(tint.accent)
            .padding(.leading, 2)
    }
}

/// One of a row of equal buttons inside a card.
private struct TodayChip: View {
    let tint: SectionTint
    let text: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint.title)
                .lineLimit(1)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tint.row))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private extension View {
    /// The fill and padding of a row inside a Today card.
    func todayRow(_ tint: SectionTint) -> some View {
        padding(.horizontal, 7)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tint.row))
            .contentShape(Rectangle())
    }
}
