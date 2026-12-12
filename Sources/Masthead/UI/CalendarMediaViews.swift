import AppKit
import MastheadCore
import SwiftUI

/// "10:30" or "10:30 AM", following the Mac's setting.
func clockTime(_ date: Date) -> String {
    ClockStyle.string(date, pattern: ClockStyle.timePattern())
}

// MARK: - Calendar

/// What's left of today and tomorrow, from every calendar on the Mac. Height depends only on the model.
struct CalendarPage: View {
    @ObservedObject var calendar: CalendarModel
    static let maxToday = 6
    static let maxTomorrow = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch calendar.access {
            case .notAsked:
                note("See today's meetings here, join a call with one click, and get a heads-up in the notch a minute before each one. Masthead only reads your calendars.")
                Button("Use Calendar") { calendar.requestAccess() }.buttonStyle(NotchButtonStyle(kind: .primary))
            case .denied:
                note("Masthead isn't allowed to read your calendars. Allow it in System Settings → Privacy & Security → Calendars.", orange: true)
                Button("Open System Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(NotchButtonStyle(kind: .secondary))
            case .allowed:
                if let next = calendar.upNext, Calendar.current.isDateInToday(next.start) || next.start <= calendar.now {
                    UpNextCard(event: next, now: calendar.now) { calendar.join(next) }
                }
                let today = calendar.today.filter { $0.id != calendar.upNext?.id || $0.isAllDay }
                if calendar.today.isEmpty {
                    note("Nothing else today.")
                } else if !today.isEmpty {
                    section("Today", today, limit: Self.maxToday)
                }
                if !calendar.tomorrow.isEmpty {
                    section("Tomorrow", calendar.tomorrow, limit: Self.maxTomorrow)
                }
                Button("Open Calendar") { calendar.openCalendarApp() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(SectionTint.calendar.accent)
            }
        }
    }

    private func section(_ title: String, _ events: [AgendaEvent], limit: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.62))
                .padding(.bottom, 2)
            ForEach(events.prefix(limit)) { event in
                EventRow(event: event) { calendar.join(event) }
            }
            if events.count > limit {
                Text("+\(events.count - limit) more")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.leading, 8)
            }
        }
    }

    private func note(_ text: String, orange: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(orange ? Color.orange : .white.opacity(0.7))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The meeting under way or next: big, with its countdown and a Join button when it has a call link.
struct UpNextCard: View {
    let event: AgendaEvent
    let now: Date
    let join: () -> Void

    var body: some View {
        let tint = SectionTint.calendar
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Agenda.countdown(event, now: now))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint.accent)
                Text(event.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(when)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if event.joinURL != nil {
                Button("Join", action: join)
                    .buttonStyle(NotchButtonStyle(kind: .primary))
                    .help(event.joinURL?.host ?? "Join the call")
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tint.card))
    }

    /// "10:30–11:00 · Room 4"; a location that is only the call link is left out.
    private var when: String {
        var parts = ["\(clockTime(event.start))–\(clockTime(event.end))"]
        if let location = event.location, !location.hasPrefix("http") { parts.append(location) }
        return parts.joined(separator: " · ")
    }
}

/// One event in a list: its time, its calendar's colour, its title and a small Join when it has a call link.
struct EventRow: View {
    let event: AgendaEvent
    let join: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(event.colorHex.flatMap(Self.color) ?? SectionTint.calendar.accent)
                .frame(width: 3, height: 14)
            Text(event.isAllDay ? "all day" : clockTime(event.start))
                .font(.system(size: 11, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.6))
                .frame(width: ClockStyle.usesTwentyFourHour ? 44 : 64, alignment: .leading)
            Text(event.title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if event.joinURL != nil {
                Button("Join", action: join)
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(SectionTint.calendar.accent)
                    .help(event.joinURL?.host ?? "Join the call")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.05)))
    }

    static func color(_ hex: String) -> Color? {
        guard hex.hasPrefix("#"), let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return Color(hex: value)
    }
}

// MARK: - Media

/// What Spotify or Music is playing, with play/pause, previous and next.
struct MediaPage: View {
    @ObservedObject var media: MediaModel

    var body: some View {
        let tint = SectionTint.media
        VStack(alignment: .leading, spacing: 8) {
            if let playing = media.playing {
                HStack(spacing: 12) {
                    Image(systemName: playing.player == .spotify ? "music.note" : "music.quarternote.3")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(tint.title)
                        .frame(width: 56, height: 56)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tint.row))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(playing.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(tint.title)
                            .lineLimit(1)
                        Text([playing.artist, playing.album].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                        Text("\(playing.player.displayName) · \(playing.state == .playing ? "playing" : "paused")")
                            .font(.system(size: 11))
                            .foregroundStyle(tint.accent)
                    }
                    Spacer(minLength: 4)
                    controls(playing: playing.state == .playing)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.card))
                progress(playing)
            } else if let player = media.player {
                HStack(spacing: 12) {
                    Text("\(player.displayName) is open. The track shows here once it plays or changes.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.72))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    controls(playing: false)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.card))
            } else {
                Text("Nothing playing. Open Spotify or Music and the track shows here, with play, pause and skip.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem = media.problem {
                Text(problem)
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func controls(playing: Bool) -> some View {
        HStack(spacing: 4) {
            control("backward.fill", "Previous track") { media.send(.previous) }
            control(playing ? "pause.fill" : "play.fill", playing ? "Pause" : "Play", large: true) { media.send(.playPause) }
            control("forward.fill", "Next track") { media.send(.next) }
        }
    }

    private func control(_ symbol: String, _ label: String, large: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: large ? 15 : 12, weight: .semibold))
                .foregroundStyle(SectionTint.media.title)
                .frame(width: large ? 36 : 30, height: large ? 36 : 30)
                .background(Circle().fill(SectionTint.media.row.opacity(large ? 1 : 0.6)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    /// Elapsed and total time with a bar, when the player says where it is (Spotify does); else just the length.
    @ViewBuilder
    private func progress(_ playing: NowPlaying) -> some View {
        if let duration = playing.duration, duration > 0 {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let elapsed = media.elapsed(at: context.date)
                HStack(spacing: 8) {
                    Text(elapsed.map(NowPlaying.clock) ?? "")
                        .frame(width: 40, alignment: .leading)
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.12))
                            Capsule().fill(SectionTint.media.accent)
                                .frame(width: geometry.size.width * CGFloat(min(1, (elapsed ?? 0) / duration)))
                        }
                    }
                    .frame(height: 4)
                    .opacity(elapsed == nil ? 0.3 : 1)
                    Text(NowPlaying.clock(duration))
                        .frame(width: 40, alignment: .trailing)
                }
                .font(.system(size: 10.5, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.6))
            }
            .frame(height: 14)
        }
    }
}
