import AppKit
import MastheadCore
import SwiftUI

/// Your open pull requests and the ones waiting for your review. Height depends only on the model (the notch
/// measures a throwaway copy of the page to size itself).
struct PullRequestsPage: View {
    @ObservedObject var pullRequests: PullRequestsModel
    let actions: NotchActions
    static let maxMine = 6
    static let maxToReview = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Off, there is nothing to refresh or date, and the page's name is already over it.
            if pullRequests.state != .off { header }
            switch pullRequests.state {
            case .off:
                note("Pull request watching is off. When it's on, Masthead asks GitHub every 2 minutes, with your gh command, about your open pull requests and reviews waiting for you.")
                Button("Turn on") { actions.turnOnPullRequests() }.buttonStyle(NotchButtonStyle(kind: .primary))
            case .noGh:
                note("This needs the GitHub command, gh. Install it with Homebrew (brew install gh), then sign in with gh auth login.", orange: true)
            case .notSignedIn:
                note("gh isn't signed in. Run gh auth login in Terminal.", orange: true)
            case .loading where pullRequests.snapshot == nil:
                note("Asking GitHub…")
            default:
                if case .failed(let message) = pullRequests.state { note("Couldn't reach GitHub: \(message)", orange: true) }
                if let snapshot = pullRequests.snapshot { lists(snapshot) }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            // The page's name is over it, beside the focus chip.
            if let updated = pullRequests.updatedAt {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text("updated \(shortAge(since: updated, now: context.date))")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.58))
                }
            }
            Spacer()
            Button("Refresh") { pullRequests.refresh() }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.65))
                .disabled(pullRequests.state == .off)
        }
    }

    @ViewBuilder
    private func lists(_ snapshot: PullRequestSnapshot) -> some View {
        if !snapshot.blockedOrgs.isEmpty { blockedNote(snapshot.blockedOrgs) }
        ForEach(snapshot.ssoOrgs, id: \.self) { org in
            note("\(org) needs single sign-on for gh: run gh auth refresh in Terminal.", orange: true)
        }
        if snapshot.mine.isEmpty && snapshot.toReview.isEmpty {
            note("No open pull requests\(snapshot.blockedOrgs.isEmpty ? "" : " that this network can see").")
        }
        if !snapshot.mine.isEmpty {
            section("Yours", key: "mine", more: "https://github.com/pulls", snapshot.mine, limit: Self.maxMine)
        }
        if !snapshot.toReview.isEmpty {
            section("Waiting for your review", key: "review", more: "https://github.com/pulls/review-requested", snapshot.toReview, limit: Self.maxToReview)
        }
    }

    /// A list with a title that folds it shut, and a link to the rest on GitHub when there are more than fit.
    @ViewBuilder
    private func section(_ title: String, key: String, more: String, _ items: [PullRequestInfo], limit: Int) -> some View {
        let folded = pullRequests.collapsed.contains(key)
        VStack(alignment: .leading, spacing: 2) {
            Button {
                if folded { pullRequests.collapsed.remove(key) } else { pullRequests.collapsed.insert(key) }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: folded ? "chevron.right" : "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .frame(width: 9)
                    Text(title).font(.system(size: 11, weight: .semibold))
                    Text("\(items.count)").font(.system(size: 11))
                }
                .foregroundStyle(.white.opacity(0.62))
                .padding(.bottom, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(folded ? "Show these pull requests" : "Hide these pull requests")
            if !folded {
                ForEach(items.prefix(limit)) { pr in
                    PullRequestRow(pr: pr) { if let url = URL(string: pr.url) { actions.openPullRequest(url) } }
                }
                if items.count > limit {
                    Button { if let url = URL(string: more) { actions.openPullRequest(url) } } label: {
                        HStack(spacing: 4) {
                            Text("+\(items.count - limit) more on GitHub")
                            Image(systemName: "arrow.up.forward").font(.system(size: 9.5))
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(SectionTint.pullRequests.accent)
                        .padding(.leading, 8)
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open the full list on GitHub")
                }
            }
        }
    }

    /// One quiet line for organisations that hide their pull requests from this network: for someone who is
    /// mostly away from the office that is the usual state, not news. The full story is in the tooltip.
    private func blockedNote(_ orgs: [String]) -> some View {
        let names = orgs.joined(separator: ", ")
        let one = orgs.count == 1
        let help = "\(names) \(one ? "lets" : "let") GitHub show \(one ? "its" : "their") pull requests only from a network \(one ? "it allows" : "they allow") (office or VPN). This network isn't one, so they are left out here until you are on one."
        return HStack(spacing: 5) {
            Image(systemName: "info.circle").font(.system(size: 11))
            Text("\(names): only visible on \(one ? "its" : "their") allowed network (office or VPN)")
                .font(.system(size: 11.5))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(.white.opacity(0.6))
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(help)
    }

    private func note(_ text: String, orange: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(orange ? Color.orange : .white.opacity(0.6))
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct PullRequestRow: View {
    let pr: PullRequestInfo
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: checksSymbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(checksColor)
                .frame(width: 14)
                .help(checksHelp)
            VStack(alignment: .leading, spacing: 2) {
                Text(pr.title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                details
                    .font(.system(size: 11))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Image(systemName: "arrow.up.forward")
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(hovering ? 0.7 : 0.3))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(hovering ? 0.08 : 0.04)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: open)
        .help("Open on GitHub")
    }

    private var details: Text {
        var text = Text(pr.shortName).foregroundColor(.white.opacity(0.45))
        switch pr.review {
        case .approved: text = text + Text(" · Approved").foregroundColor(SessionStatus.done.color)
        case .changesRequested: text = text + Text(" · Changes requested").foregroundColor(.orange)
        case .waiting: text = text + Text(" · Review needed").foregroundColor(.white.opacity(0.45))
        case .none: break
        }
        if pr.comments > 0 { text = text + Text(" · \(pr.comments) comment\(pr.comments == 1 ? "" : "s")").foregroundColor(.white.opacity(0.45)) }
        if pr.isDraft { text = text + Text(" · Draft").foregroundColor(.white.opacity(0.45)) }
        return text
    }

    private var checksSymbol: String {
        switch pr.checks {
        case .passing: return "checkmark.circle.fill"
        case .failing: return "xmark.circle.fill"
        case .running: return "circle.dotted.circle"
        case .none: return "circle"
        }
    }

    private var checksColor: Color {
        switch pr.checks {
        case .passing: return SessionStatus.done.color
        case .failing: return SessionStatus.failed("").color
        case .running: return .yellow
        case .none: return .white.opacity(0.3)
        }
    }

    private var checksHelp: String {
        switch pr.checks {
        case .passing: return "Checks passed"
        case .failing: return "Checks failed"
        case .running: return "Checks running"
        case .none: return "No checks"
        }
    }
}
