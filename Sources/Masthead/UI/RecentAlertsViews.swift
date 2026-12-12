import MastheadCore
import SwiftUI

/// The alerts of the last hours, under the session list: one line while they have all been seen, a short list while
/// some are new or after a click on the line. A click on one goes where the alert itself would have gone.
struct RecentAlertsSection: View {
    @ObservedObject var app: AppModel
    @ObservedObject var state: ScreenState
    let actions: NotchActions
    static let maxRows = 5

    var body: some View {
        let entries = app.alertLog.entries
        let unseen = app.alertLog.unseenCount
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button { state.alertsOpen.toggle() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: open(unseen) ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white.opacity(0.62))
                            .frame(width: 9)
                        Text("Recent alerts").font(.system(size: 12, weight: .semibold))
                        Text(unseen > 0 ? "\(unseen) new" : "\(entries.count)")
                            .font(.system(size: 11, weight: unseen > 0 ? .semibold : .regular))
                            .foregroundStyle(unseen > 0 ? Color.orange : .white.opacity(0.45))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(open(unseen) ? "Hide the list" : "Show the alerts you may have missed")
                Spacer()
                if open(unseen) {
                    Button("Clear") { app.clearRecentAlerts() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.62))
                        .help("Forget these alerts")
                }
            }
            if open(unseen) {
                VStack(spacing: 2) {
                    ForEach(entries.prefix(Self.maxRows)) { entry in
                        RecentAlertRow(toast: entry.alert, at: entry.at, unseen: app.alertLog.isUnseen(entry)) { go(to: entry.alert) }
                    }
                }
                if entries.count > Self.maxRows {
                    Text("+\(entries.count - Self.maxRows) earlier")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                        .padding(.leading, 8)
                }
            }
        }
    }

    /// New alerts open the list by themselves; otherwise it follows the click.
    private func open(_ unseen: Int) -> Bool { state.alertsOpen || unseen > 0 }

    private func go(to toast: Toast) {
        if toast.kind == .pullRequest, let link = toast.link {
            actions.openPullRequest(link)
        } else if (toast.kind == .meeting || toast.kind == .update), let link = toast.link {
            NSWorkspace.shared.open(link)
        } else if let id = toast.sessionId {
            actions.jumpToSession(id)
        }
    }
}

struct RecentAlertRow: View {
    let toast: Toast
    let at: Date
    let unseen: Bool
    let action: () -> Void
    @State private var hovering = false

    private var goesSomewhere: Bool { toast.sessionId != nil || toast.link != nil }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: toast.kind.icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(toast.kind.color.opacity(unseen ? 1 : 0.7))
                    .frame(width: 15)
                Text(toast.title)
                    .font(.system(size: 11.5, weight: unseen ? .semibold : .regular))
                    .foregroundStyle(.white.opacity(unseen ? 1 : 0.75))
                    .lineLimit(1)
                    .layoutPriority(1)
                if let detail = toast.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 4)
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(shortAge(since: at, now: context.date))
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.58))
                        .fixedSize()
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white.opacity(hovering && goesSomewhere ? 0.1 : 0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!goesSomewhere)
        .onHover { hovering = $0 }
        .help(toast.kind == .pullRequest ? "Open the pull request" : toast.sessionId != nil ? "Go to the session" : "")
        .accessibilityLabel("\(toast.title). \(toast.detail ?? "")")
    }
}

/// "↑ 2 earlier" and "↓ 3 more" around a session list longer than fits. The scroll wheel and ↑↓ move it too.
struct MoreRowsButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 8)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show the other sessions; the scroll wheel works too")
    }
}
