import AppKit
import AVFoundation
import MastheadCore

/// The focus timer: a countdown beside the notch. While it runs, alerts that can wait are held and summed up at the
/// end; permission requests, questions, reminders and new screenshots still come through.
@MainActor
final class FocusModel: ObservableObject {
    static let lengths = [25, 45, 60]

    @Published private(set) var session: FocusSession?
    /// The kinds of the alerts held so far ("finished", "note"…).
    @Published private(set) var held: [String] = []

    private let preferences: Preferences
    private let noise: FocusNoise?
    private let testMode: Bool
    private var timer: Timer?
    private var sleepObserver: NSObjectProtocol?
    /// The session ran out (or was ended): how long, and what waited.
    var onFinish: ((FocusSession, [String], Bool) -> Void)?

    init(preferences: Preferences, testMode: Bool) {
        self.preferences = preferences
        self.testMode = testMode
        noise = testMode ? nil : FocusNoise()
        // A session still running when the app quit carries on; one that ran out meanwhile is dropped quietly.
        if let data = AppDefaults.store.data(forKey: "focusSession"), let saved = try? JSONDecoder().decode(FocusSession.self, from: data),
           !saved.isOver() {
            session = saved
            startTicking()
            if !saved.isPaused { noise?.play(preferences.focusSound) }
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pause() }
        }
    }

    var isActive: Bool { session != nil }

    /// The background sound, changed from the notch or Settings (Settings' change reaches `soundChanged`).
    var sound: FocusNoise.Kind {
        get { preferences.focusSound }
        set {
            objectWillChange.send()
            preferences.focusSound = newValue
        }
    }

    /// Length last picked, for ⌃⌥F.
    var lastMinutes: Int {
        get { AppDefaults.store.object(forKey: "focusMinutes") as? Int ?? 25 }
        set { AppDefaults.store.set(newValue, forKey: "focusMinutes") }
    }

    func start(minutes: Int) {
        lastMinutes = minutes
        session = FocusSession(minutes: minutes)
        held = []
        save()
        startTicking()
        noise?.play(preferences.focusSound)
        runShortcut(preferences.focusStartShortcut)
        log("focus: \(minutes) min")
    }

    func pause() {
        guard var current = session, !current.isPaused else { return }
        current.pause()
        session = current
        save()
        noise?.stop()
    }

    func resume() {
        guard var current = session, current.isPaused else { return }
        current.resume()
        session = current
        save()
        noise?.play(preferences.focusSound)
    }

    /// ⌃⌥F: start one with the last length, or pause and resume the one running.
    func toggle() {
        guard let session else { return start(minutes: lastMinutes) }
        if session.isPaused { resume() } else { pause() }
    }

    func addFive() {
        guard var current = session else { return }
        current.add(minutes: 5)
        session = current
        save()
    }

    /// Ends it now (`finished` false: ended early) and hands over what waited.
    func end(finished: Bool = false) {
        guard let current = session else { return }
        timer?.invalidate()
        timer = nil
        noise?.stop()
        let waited = held
        session = nil
        held = []
        save()
        runShortcut(preferences.focusEndShortcut)
        log("focus \(finished ? "done" : "ended"): \(FocusText.length(current.focusedSeconds()))")
        onFinish?(current, waited, finished)
    }

    /// An alert that can wait is held while focusing: true when it was.
    func hold(_ kind: String) -> Bool {
        guard session != nil else { return false }
        held.append(kind)
        return true
    }

    /// The sound changed in Settings or the notch: play the new one at once if a session runs.
    func soundChanged() {
        guard let session, !session.isPaused else { return }
        noise?.play(preferences.focusSound)
    }

    private func startTicking() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let session = self.session, session.isOver() else { return }
                self.end(finished: true)
            }
        }
    }

    private func save() {
        if let session, let data = try? JSONEncoder().encode(session) {
            AppDefaults.store.set(data, forKey: "focusSession")
        } else {
            AppDefaults.store.removeObject(forKey: "focusSession")
        }
    }

    /// The person's own Shortcut, e.g. one that turns Do Not Disturb on or off. Never in a test copy.
    private func runShortcut(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !testMode else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        process.arguments = ["run", trimmed]
        do {
            try process.run()
        } catch {
            log("could not run the Shortcut \(trimmed): \(error)")
        }
    }
}

/// Brown or pink noise for focusing, made on the fly (no sound files).
@MainActor
final class FocusNoise {
    enum Kind: String, CaseIterable {
        case none
        case brown
        case pink

        var title: String {
            switch self {
            case .none: return "No sound"
            case .brown: return "Brown noise"
            case .pink: return "Pink noise"
            }
        }
    }

    private var engine: AVAudioEngine?

    func play(_ kind: Kind) {
        stop()
        guard kind != .none else { return }
        let engine = AVAudioEngine()
        let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        guard rate > 0, let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return }
        let generator = NoiseGenerator(kind: kind)
        let source = AVAudioSourceNode(format: format) { _, _, frameCount, bufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            for buffer in buffers {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                for frame in 0..<Int(frameCount) { data[frame] = generator.next() }
            }
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 0.35
        do {
            try engine.start()
            self.engine = engine
        } catch {
            log("focus sound: \(error)")
        }
    }

    func stop() {
        engine?.stop()
        engine = nil
    }
}

/// Runs on the audio thread: white noise filtered to brown (a gentle random walk) or pink (Paul Kellet's filter).
private final class NoiseGenerator: @unchecked Sendable {
    private let kind: FocusNoise.Kind
    private var brown: Float = 0
    private var b0: Float = 0, b1: Float = 0, b2: Float = 0, b3: Float = 0, b4: Float = 0, b5: Float = 0, b6: Float = 0

    init(kind: FocusNoise.Kind) {
        self.kind = kind
    }

    func next() -> Float {
        let white = Float.random(in: -1...1)
        switch kind {
        case .brown:
            brown = (brown + 0.02 * white) / 1.02
            return brown * 3.5
        case .pink:
            b0 = 0.99886 * b0 + white * 0.0555179
            b1 = 0.99332 * b1 + white * 0.0750759
            b2 = 0.96900 * b2 + white * 0.1538520
            b3 = 0.86650 * b3 + white * 0.3104856
            b4 = 0.55000 * b4 + white * 0.5329522
            b5 = -0.7616 * b5 - white * 0.0168980
            let pink = b0 + b1 + b2 + b3 + b4 + b5 + b6 + white * 0.5362
            b6 = white * 0.115926
            return pink * 0.11
        case .none:
            return 0
        }
    }
}
