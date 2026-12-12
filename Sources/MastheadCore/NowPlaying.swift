import Foundation

/// What a music app is playing, read from the notification it posts on every change. Spotify and Apple Music post
/// these to every app, so reading them needs no permission; controlling the player goes through AppleScript.
public struct NowPlaying: Equatable, Sendable {
    public enum Player: String, CaseIterable, Sendable {
        case spotify
        case music

        public var bundleIdentifier: String {
            switch self {
            case .spotify: return "com.spotify.client"
            case .music: return "com.apple.Music"
            }
        }

        public var displayName: String {
            switch self {
            case .spotify: return "Spotify"
            case .music: return "Music"
            }
        }

        /// The distributed notification the app posts when the track or state changes.
        public var notificationName: String {
            switch self {
            case .spotify: return "com.spotify.client.PlaybackStateChanged"
            case .music: return "com.apple.Music.playerInfo"
            }
        }
    }

    public enum State: String, Sendable {
        case playing
        case paused
        case stopped
    }

    public var player: Player
    public var state: State
    public var title: String
    public var artist: String?
    public var album: String?
    /// Seconds, when the player says.
    public var duration: Double?
    /// Seconds into the track when the notification came (Spotify sends it; Music doesn't).
    public var position: Double?

    public init(player: Player, state: State, title: String, artist: String? = nil, album: String? = nil, duration: Double? = nil,
                position: Double? = nil) {
        self.player = player
        self.state = state
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.position = position
    }

    /// Reads the notification's userInfo. Nil when nothing is loaded (stopped, or no track name).
    /// Spotify sends "Duration" in milliseconds; Music sends "Total Time" in milliseconds too.
    public static func parse(_ info: [String: Any], player: Player) -> NowPlaying? {
        let stateText = (info["Player State"] as? String)?.lowercased() ?? ""
        let state = State(rawValue: stateText) ?? .stopped
        guard state != .stopped, let title = (info["Name"] as? String)?.trimmingCharacters(in: .whitespaces), !title.isEmpty else { return nil }
        let millis = number(info["Duration"]) ?? number(info["Total Time"])
        return NowPlaying(player: player, state: state, title: title,
                          artist: (info["Artist"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                          album: (info["Album"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                          duration: millis.map { $0 / 1000 }, position: number(info["Playback Position"]))
    }

    static func number(_ value: Any?) -> Double? {
        switch value {
        case let number as NSNumber: return number.doubleValue
        case let double as Double: return double
        case let int as Int: return Double(int)
        default: return nil
        }
    }

    /// "3:07"; hours when long, "1:02:03".
    public static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600, minutes = (total % 3600) / 60, rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }

    /// The AppleScript for a control: play or pause, next and previous track. Both players use the same words.
    public static func script(_ command: Command, player: Player) -> String {
        "tell application id \"\(player.bundleIdentifier)\" to \(command.rawValue)"
    }

    public enum Command: String, Sendable {
        case playPause = "playpause"
        case next = "next track"
        case previous = "previous track"
    }
}
