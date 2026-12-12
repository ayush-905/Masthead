import MastheadCore
import SwiftUI

/// The time left, ticking every second.
struct FocusClock: View {
    @ObservedObject var focus: FocusModel
    var size: CGFloat = 11

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            if let session = focus.session {
                Text(FocusText.clock(session.remaining(now: context.date)))
                    .font(.system(size: size, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(session.isPaused ? .white.opacity(0.5) : Color.orange)
            }
        }
    }
}

/// "Focus" at the right of the page title; the time left while a session runs. A click shows the controls.
struct FocusChip: View {
    @ObservedObject var focus: FocusModel
    let open: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 4) {
                Image(systemName: focus.session?.isPaused == true ? "pause.fill" : "timer")
                    .font(.system(size: 10.5, weight: .semibold))
                if focus.session != nil {
                    FocusClock(focus: focus, size: 11.5)
                } else {
                    Text("Focus")
                }
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(focus.session != nil ? Color.orange : .white.opacity(open ? 0.95 : 0.65))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(focus.session != nil ? Color.orange.opacity(0.16) : .white.opacity(open ? 0.16 : 0.06)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Focus timer · \(HotKey.focus.label) from anywhere")
    }
}

/// Start a session (25, 45 or 60 minutes), or pause, lengthen and end the one running; pick a background sound.
struct FocusRow: View {
    @ObservedObject var focus: FocusModel

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let session = focus.session {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    FocusClock(focus: focus, size: 24)
                    Text(session.isPaused ? "paused" : "left of \(FocusText.length(session.plannedSeconds))")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.62))
                    Spacer()
                    Button(session.isPaused ? "Resume" : "Pause") { session.isPaused ? focus.resume() : focus.pause() }
                        .buttonStyle(NotchButtonStyle(kind: .secondary))
                    Button("+5 min") { focus.addFive() }
                        .buttonStyle(NotchButtonStyle(kind: .secondary))
                    Button("End") { focus.end() }
                        .buttonStyle(NotchButtonStyle(kind: .secondary))
                }
                if let waiting = FocusText.heldSummary(focus.held) {
                    Text("Waiting for you: \(waiting)")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                }
            } else {
                HStack(spacing: 6) {
                    Text("Focus for")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.6))
                    ForEach(FocusModel.lengths, id: \.self) { minutes in
                        Button("\(minutes) min") { focus.start(minutes: minutes) }
                            .buttonStyle(NotchButtonStyle(kind: minutes == focus.lastMinutes ? .primary : .secondary))
                    }
                    Spacer()
                }
            }
            HStack(spacing: 8) {
                Button {
                    let all = FocusNoise.Kind.allCases
                    focus.sound = all[((all.firstIndex(of: focus.sound) ?? 0) + 1) % all.count]
                } label: {
                    Label(focus.sound.title, systemImage: focus.sound == .none ? "speaker.slash" : "speaker.wave.2")
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.65))
                .help("Click for the next sound")
                Spacer()
                Text("Alerts that can wait are held; approvals still come")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.58))
                    .lineLimit(1)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.06)))
    }
}
