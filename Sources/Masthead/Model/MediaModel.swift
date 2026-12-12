import AppKit
import MastheadCore

/// What Spotify or Apple Music is playing, and play/pause, next and previous for it.
///
/// Reading: both apps post a notification to every app on each change, so this needs no permission. Until the first
/// change after Masthead starts, the page only knows which player is open. Controlling: AppleScript to that one app,
/// so macOS asks once per player (Automation) on the first click. Other players and browser tabs aren't covered.
@MainActor
final class MediaModel: ObservableObject {
    @Published private(set) var playing: NowPlaying?
    /// When `playing` last changed, to move the elapsed time along between notifications.
    @Published private(set) var since = Date()
    /// Players that are open, in the order they were last heard from (newest first).
    @Published private(set) var openPlayers: [NowPlaying.Player] = []
    /// The last control that didn't work, e.g. Automation refused.
    @Published private(set) var problem: String?

    private let testMode: Bool
    private var observers: [NSObjectProtocol] = []
    /// A test copy records controls here instead of sending them.
    private(set) var lastCommand: String?

    init(testMode: Bool) {
        self.testMode = testMode
        guard !testMode else { return }
        let distributed = DistributedNotificationCenter.default()
        for player in NowPlaying.Player.allCases {
            observers.append(distributed.addObserver(forName: Notification.Name(player.notificationName), object: nil, queue: .main) { [weak self] note in
                // The userInfo is plain property-list values; copy them out before hopping to the main actor.
                let info = (note.userInfo as? [String: Any]) ?? [:]
                let parsed = NowPlaying.parse(info, player: player)
                MainActor.assumeIsolated { self?.heard(player, parsed) }
            })
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.lookForPlayers() }
            })
        }
        lookForPlayers()
    }

    /// The player the page controls: the one playing, else the last one heard from, else any open one.
    var player: NowPlaying.Player? { playing?.player ?? openPlayers.first }

    /// Seconds into the track now, when the player said where it was.
    func elapsed(at now: Date) -> Double? {
        guard let playing, let position = playing.position else { return nil }
        let moved = playing.state == .playing ? now.timeIntervalSince(since) : 0
        return min(position + moved, playing.duration ?? .greatestFiniteMagnitude)
    }

    func heard(_ player: NowPlaying.Player, _ now: NowPlaying?) {
        openPlayers = [player] + openPlayers.filter { $0 != player }
        if let now {
            playing = now
            since = Date()
        } else if playing?.player == player {
            playing = nil
        }
    }

    private func lookForPlayers() {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let open = NowPlaying.Player.allCases.filter { running.contains($0.bundleIdentifier) }
        let ordered = openPlayers.filter(open.contains) + open.filter { !openPlayers.contains($0) }
        if ordered != openPlayers { openPlayers = ordered }
        if let current = playing?.player, !open.contains(current) { playing = nil }
    }

    func send(_ command: NowPlaying.Command) {
        guard let player else { return }
        if testMode {
            lastCommand = "\(player.rawValue) \(command.rawValue)"
            if command == .playPause, var current = playing {
                current.state = current.state == .playing ? .paused : .playing
                playing = current
            }
            return
        }
        // Only talk to a player that is open: AppleScript would otherwise start it.
        guard NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleIdentifier).first != nil else {
            lookForPlayers()
            return
        }
        let source = NowPlaying.script(command, player: player)
        DispatchQueue.global(qos: .userInitiated).async {
            var error: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&error)
            let message = error.map { ($0[NSAppleScript.errorNumber] as? Int) == -1743
                ? "macOS didn't let Masthead control \(player.displayName). Allow it in System Settings → Privacy & Security → Automation → Masthead."
                : "\(player.displayName) didn't respond." }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.problem = message } }
        }
    }

    /// Brings the player's window forward.
    func openPlayer() {
        guard let player, let app = NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleIdentifier).first else { return }
        app.activate()
    }

    /// For a test copy: pretend a player posted this.
    func inject(_ now: NowPlaying?, player: NowPlaying.Player) {
        heard(player, now)
    }
}
