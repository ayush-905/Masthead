import MastheadCore
import SwiftUI

/// "Now" in a session's peek: the agent's latest steps, the running one marked in blue.
struct PeekStepsView: View {
    let steps: [ToolStep]
    static let maxShown = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Now")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.62))
            ForEach(steps.suffix(Self.maxShown)) { step in
                HStack(spacing: 6) {
                    PeekStepMark(state: step.state)
                    Text(step.label)
                        .font(.system(size: 11.5, weight: step.state == .running ? .semibold : .regular))
                        .foregroundStyle(.white.opacity(step.state == .done ? 0.62 : 0.9))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }
}

/// A step's state: a green check when done, a red x when it failed, a pulsing blue dot while it runs.
struct PeekStepMark: View {
    let state: ToolStep.State

    var body: some View {
        Group {
            switch state {
            case .done:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(SessionStatus.done.color)
            case .failed:
                Image(systemName: "xmark.circle.fill").foregroundStyle(Color(red: 1, green: 0.42, blue: 0.4))
            case .running:
                if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    Image(systemName: "circle.dotted.circle").foregroundStyle(SessionStatus.working.color)
                } else {
                    // Played by the window server; a SwiftUI animation that repeats forever would redraw the whole
                    // notch at every screen refresh for as long as the step runs.
                    PulsingMark(color: SessionStatus.working.color, symbol: "circle.dotted.circle", symbolPointSize: 11)
                        .frame(width: 12, height: 12)
                        .allowsHitTesting(false)
                }
            }
        }
        .font(.system(size: 11))
        .frame(width: 12)
    }
}

/// A session row's second line while it works without a plan: the latest step.
struct PeekStepLine: View {
    let step: ToolStep

    var body: some View {
        Text(step.label)
            .font(.system(size: 11))
            .foregroundStyle(step.state == .failed ? Color(red: 1, green: 0.42, blue: 0.4) : .white.opacity(0.6))
            .lineLimit(1)
            .truncationMode(.middle)
    }
}
