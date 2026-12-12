import AppKit
import MastheadCore

/// Your open pull requests and the ones waiting for your review, from GitHub through your own gh command, every two
/// minutes. Changes (checks failing, approval, changes requested, new comments, a new review request) raise an alert.
@MainActor
final class PullRequestsModel: ObservableObject {
    enum State: Equatable {
        case off, loading, ready, noGh, notSignedIn
        case failed(String)
    }

    static let interval: TimeInterval = 120

    // Each assigned only when it really changes: any change re-runs the notch's layout.
    @Published private(set) var snapshot: PullRequestSnapshot?
    /// The sections folded shut on the page ("mine", "review"); remembered while the app runs.
    @Published var collapsed: Set<String> = []
    @Published private(set) var state: State = .off
    @Published private(set) var updatedAt: Date?

    /// What changed since the last look; the first look alerts nothing.
    var onChanges: (([PullRequestChange]) -> Void)?
    /// The folders sessions run in: their git remotes say which organisations to ask about.
    var sessionFolders: () -> [String] = { [] }

    private var timer: Timer?
    private var running = false
    private var enabled = false
    private let testMode: Bool
    private let environment = TestHooks.environment
    private let queue = DispatchQueue(label: "dev.masthead.pull-requests", qos: .utility)

    init(testMode: Bool) {
        self.testMode = testMode
    }

    /// A test copy never calls GitHub: it reads the answer from MASTHEAD_GH_FIXTURE, or stays off.
    private var fixturePath: String? { testMode ? environment["MASTHEAD_GH_FIXTURE"] : nil }

    /// Yours with failing checks or changes requested, plus reviews waiting for you: the number on the tab.
    var attentionCount: Int {
        (snapshot?.mine.filter(\.needsYou).count ?? 0) + (snapshot?.toReview.count ?? 0)
    }

    func update(enabled: Bool) {
        guard enabled != self.enabled || (enabled && timer == nil) else { return }
        self.enabled = enabled
        timer?.invalidate()
        timer = nil
        guard enabled, !testMode || fixturePath != nil else {
            if state != .off { state = .off }
            return
        }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    /// One look at GitHub, off the main thread. Looks don't overlap.
    func refresh() {
        guard enabled, !running, !testMode || fixturePath != nil else { return }
        running = true
        if snapshot == nil, state != .loading { state = .loading }
        let folders = sessionFolders()
        let remembered = AppDefaults.store.stringArray(forKey: "pullRequestOrgs") ?? []
        let testOrgs = testMode ? (environment["MASTHEAD_GH_ORGS"] ?? "").split(separator: ",").map(String.init) : []
        let fixture = fixturePath
        let finish: (Result<(Data, String), Failure>, [String]) -> Void = { [weak self] result, orgs in
            self?.finish(result, orgs: orgs)
        }
        queue.async {
            let owners = testOrgs + remembered + (fixture == nil ? folders.compactMap(Self.owner(of:)) : [])
            let orgs = PullRequestFeed.safeOrgs(owners)
            let result: Result<(Data, String), Failure>
            if let fixture {
                result = FileManager.default.contents(atPath: fixture).map { .success(($0, "")) } ?? .failure(.failed("no test answer"))
            } else {
                result = Self.runGh(query: PullRequestFeed.query(orgs: orgs))
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { finish(result, orgs) } }
        }
    }

    enum Failure: Error {
        case noGh
        case failed(String)
    }

    private func finish(_ result: Result<(Data, String), Failure>, orgs: [String]) {
        running = false
        guard enabled else { return }
        switch result {
        case .failure(.noGh):
            set(.noGh)
        case .failure(.failed(let message)):
            set(.failed(message))
        case .success(let (data, errors)):
            guard let next = PullRequestFeed.parse(data, orgs: orgs) else {
                let lower = errors.lowercased()
                set(lower.contains("auth login") || lower.contains("not logged") ? .notSignedIn : .failed(firstLine(errors.isEmpty ? "GitHub gave no answer" : errors)))
                return
            }
            // Organisations seen once are asked about again later, even with no session in them.
            if !testMode, !orgs.isEmpty { AppDefaults.store.set(orgs, forKey: "pullRequestOrgs") }
            let changes = PullRequestFeed.changes(from: snapshot, to: next)
            if next != snapshot { snapshot = next }
            set(.ready)
            updatedAt = Date()
            log("pull requests: \(next.mine.count) yours, \(next.toReview.count) to review\(next.blockedOrgs.isEmpty ? "" : ", blocked here: \(next.blockedOrgs.joined(separator: ","))")")
            if !changes.isEmpty { onChanges?(changes) }
        }
    }

    private func set(_ new: State) {
        if state != new { state = new }
    }

    /// The owner of a folder's GitHub remote, from git itself (worktrees included).
    nonisolated static func owner(of folder: String) -> String? {
        guard FileManager.default.fileExists(atPath: folder) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", folder, "remote", "get-url", "origin"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return PullRequestFeed.owner(fromRemote: String(decoding: data, as: UTF8.self))
    }

    /// Runs `gh api graphql`, with the person's own sign-in. Stopped after 30 seconds.
    nonisolated static func runGh(query: String) -> Result<(Data, String), Failure> {
        guard let gh = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"].first(where: FileManager.default.isExecutableFile(atPath:)) else {
            return .failure(.noGh)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gh)
        process.arguments = ["api", "graphql", "-f", "query=\(query)"]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["NO_COLOR"] = "1"
        process.environment = environment
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return .failure(.failed("could not run gh: \(error.localizedDescription)"))
        }
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: watchdog)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        watchdog.cancel()
        return .success((data, message))
    }
}
