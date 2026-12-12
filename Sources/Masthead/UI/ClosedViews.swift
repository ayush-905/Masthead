import SwiftUI
import MastheadCore

/// Everything the closed notch or pill shows, worked out from the models alone, so the size the controller
/// asks for and the view that fills it always agree.
struct ClosedContent: Equatable {
    /// Every session's status, the one that most needs the person first.
    var statuses: [SessionStatus]
    /// Percent of the 5-hour and 7-day limits used, when known.
    var fiveHour: Int?
    var sevenDay: Int?
    /// Requests, questions or sessions waiting on the person.
    var badge: Int
    var focusing: Bool

    @MainActor
    init(app: AppModel, focusing: Bool) {
        statuses = app.sessions.map(\.status).sorted { $0.sortRank < $1.sortRank }
        fiveHour = app.usage?.fiveHour.map(\.usedPercent.wholeNumber)
        sevenDay = app.usage?.sevenDay.map(\.usedPercent.wholeNumber)
        badge = max(app.pending.count + app.questions.count, app.sessions.filter { $0.status == .needsYou }.count)
        self.focusing = focusing
    }

    // MARK: Pill

    static let pillPad: CGFloat = 11
    static let pillGap: CGFloat = 8
    static let pillDot: CGFloat = 7
    static let pillDotGap: CGFloat = 4
    static let moreWidth: CGFloat = 22
    static let usageWidth: CGFloat = 48
    static let badgeWidth: CGFloat = 18
    static let iconWidth: CGFloat = 16
    static let focusWidth: CGFloat = 60
    static let maxPillWidth: CGFloat = 300

    /// The dots the pill shows (up to five) and how many sessions are left over.
    var pillDots: (shown: [SessionStatus], more: Int) {
        (Array(statuses.prefix(5)), max(0, statuses.count - 5))
    }

    /// The 7-day figure has no room beside a focus timer.
    var showsSevenDay: Bool { sevenDay != nil && !focusing }

    /// Widths of the pill's parts, left to right.
    private var pillParts: [CGFloat] {
        var parts: [CGFloat] = []
        if focusing { parts.append(Self.focusWidth) }
        let dots = pillDots
        if dots.shown.isEmpty {
            if !focusing { parts.append(Self.iconWidth) }
        } else {
            let count = CGFloat(dots.shown.count)
            parts.append(count * Self.pillDot + (count - 1) * Self.pillDotGap + (dots.more > 0 ? Self.pillDotGap + Self.moreWidth : 0))
        }
        if fiveHour != nil { parts.append(Self.usageWidth) }
        if showsSevenDay { parts.append(Self.usageWidth) }
        if badge > 0 { parts.append(Self.badgeWidth) }
        return parts
    }

    var pillWidth: CGFloat {
        let parts = pillParts
        let width = 2 * Self.pillPad + parts.reduce(0, +) + Self.pillGap * CGFloat(max(0, parts.count - 1))
        return min(Self.maxPillWidth, max(NotchPanelController.pillSize.width, width.rounded(.up)))
    }

    // MARK: Notch

    static let earDot: CGFloat = 6
    static let earDotGap: CGFloat = 3
    static let earPad: CGFloat = 14
    static let earMoreWidth: CGFloat = 20
    static let maxEarWidth: CGFloat = 70

    /// The dots beside the camera: five, or four and "+N" when there are more.
    var earDots: (shown: [SessionStatus], more: Int) {
        statuses.count <= 5 ? (statuses, 0) : (Array(statuses.prefix(4)), statuses.count - 4)
    }

    private var earDotsWidth: CGFloat {
        let dots = earDots
        guard !dots.shown.isEmpty else { return 0 }
        let count = CGFloat(dots.shown.count)
        return count * Self.earDot + (count - 1) * Self.earDotGap + (dots.more > 0 ? Self.earDotGap + Self.earMoreWidth : 0)
    }

    /// Width added on each side of the camera; zero leaves the bare notch.
    var earWidth: CGFloat {
        guard focusing || !statuses.isEmpty else { return 0 }
        let floor = focusing ? NotchPanelController.focusEarWidth : NotchPanelController.earWidth
        let right: CGFloat = focusing ? 0 : badge > 0 ? Self.badgeWidth : fiveHour != nil ? 34 : 0
        return min(Self.maxEarWidth, max(floor, earDotsWidth + Self.earPad, right + Self.earPad))
    }

    /// The one line the status text gives about the closed shape.
    var statusLine: String {
        "closed dots=\(statuses.count) usage=\(fiveHour.map(String.init) ?? "-") badge=\(badge)"
    }

    /// What VoiceOver reads for the closed shape.
    var spoken: String {
        var parts = [statuses.isEmpty ? "Masthead, no sessions" : "\(statuses.count) session\(statuses.count == 1 ? "" : "s")"]
        if badge > 0 { parts.append("\(badge) need\(badge == 1 ? "s" : "") you") }
        if let fiveHour { parts.append("5 hour limit \(fiveHour) percent used") }
        return parts.joined(separator: ", ")
    }
}

/// Green while there is plenty left, amber from 60 percent, red from 90.
func usageColor(percent: Int) -> Color {
    if percent >= 90 { return Color(red: 1, green: 0.36, blue: 0.33) }
    if percent >= 60 { return Color(red: 1, green: 0.72, blue: 0.2) }
    return Color(red: 0.3, green: 0.85, blue: 0.45)
}

/// One dot per session, then "+N" for the ones that did not fit.
struct ClosedDots: View {
    let shown: [SessionStatus]
    let more: Int
    let size: CGFloat
    let gap: CGFloat
    let moreWidth: CGFloat

    var body: some View {
        HStack(spacing: gap) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, status in
                StatusDot(status: status, size: size)
            }
            if more > 0 {
                Text("+\(more)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
                    .frame(width: moreWidth, alignment: .leading)
            }
        }
    }
}

/// "5h 62%": the window's name dim, the number coloured by how much is used.
struct ClosedUsage: View {
    var label: String? = nil
    let percent: Int

    var body: some View {
        HStack(spacing: 3) {
            if let label {
                Text(label).foregroundStyle(.white.opacity(0.6))
            }
            Text("\(percent)%")
                .fontWeight(.semibold)
                .monospacedDigit()
                .foregroundStyle(usageColor(percent: percent))
        }
        .font(.system(size: 11, weight: .medium))
        .lineLimit(1)
        .fixedSize()
    }
}

/// How many requests, questions or sessions wait on the person.
struct ClosedBadge: View {
    let count: Int

    var body: some View {
        Text(count > 9 ? "9+" : "\(count)")
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .foregroundStyle(.black)
            .lineLimit(1)
            .frame(width: ClosedContent.badgeWidth, height: 15)
            .background(Color.orange, in: Capsule())
    }
}

/// The pill on a screen without a notch: timer, dots, usage and badge in one row.
struct ClosedPillRow: View {
    let content: ClosedContent
    @ObservedObject var focus: FocusModel

    var body: some View {
        let dots = content.pillDots
        HStack(spacing: ClosedContent.pillGap) {
            if content.focusing {
                HStack(spacing: 5) {
                    Image(systemName: "timer").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.orange)
                    FocusClock(focus: focus, size: 11)
                }
                .frame(width: ClosedContent.focusWidth)
            }
            if dots.shown.isEmpty {
                if !content.focusing {
                    // Idle: just the mark, small. The name told nothing.
                    Image(systemName: "binoculars.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(width: ClosedContent.iconWidth)
                }
            } else {
                ClosedDots(shown: dots.shown, more: dots.more, size: ClosedContent.pillDot, gap: ClosedContent.pillDotGap, moreWidth: ClosedContent.moreWidth)
            }
            if let fiveHour = content.fiveHour {
                ClosedUsage(label: "5h", percent: fiveHour).frame(width: ClosedContent.usageWidth)
            }
            if content.showsSevenDay, let sevenDay = content.sevenDay {
                ClosedUsage(label: "7d", percent: sevenDay).frame(width: ClosedContent.usageWidth)
            }
            if content.badge > 0 { ClosedBadge(count: content.badge) }
        }
    }
}

/// The notch: dots in the left ear; the badge, the 5-hour percent or the focus time in the right one.
struct ClosedNotchRow: View {
    let content: ClosedContent
    @ObservedObject var focus: FocusModel

    var body: some View {
        let ear = content.earWidth
        let dots = content.earDots
        HStack(spacing: 0) {
            Group {
                if !dots.shown.isEmpty {
                    ClosedDots(shown: dots.shown, more: dots.more, size: ClosedContent.earDot, gap: ClosedContent.earDotGap, moreWidth: ClosedContent.earMoreWidth)
                } else if content.focusing {
                    Image(systemName: "timer").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.orange)
                }
            }
            .frame(width: ear)
            Spacer(minLength: 0)
            Group {
                if content.focusing {
                    FocusClock(focus: focus, size: 11.5)
                } else if content.badge > 0 {
                    ClosedBadge(count: content.badge)
                } else if let fiveHour = content.fiveHour {
                    ClosedUsage(percent: fiveHour)
                }
            }
            .frame(width: ear)
        }
    }
}
