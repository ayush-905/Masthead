import Combine
import MastheadCore
import Foundation

/// The person's settings, kept in UserDefaults.
@MainActor
final class Preferences: ObservableObject {
    private let defaults = AppDefaults.store

    /// Touch ID (or the Mac password) before Allow on a risky request.
    @Published var touchIDForRisky: Bool { didSet { defaults.set(touchIDForRisky, forKey: "touchIDForRisky") } }
    /// Touch ID also when the command or path contains one of these, e.g. "prod" or "deploy".
    @Published var touchIDPhrases: [String] { didSet { defaults.set(touchIDPhrases, forKey: "touchIDPhrases") } }
    /// ⌃⌥A allows and ⌃⌥D denies the request on show, from any app, without opening the notch first.
    @Published var globalAnswerKeys: Bool { didSet { defaults.set(globalAnswerKeys, forKey: "globalAnswerKeys") } }
    /// Hold off idle sleep while any agent is working.
    @Published var keepAwake: Bool { didSet { defaults.set(keepAwake, forKey: "keepAwake") } }
    /// Alert when the same command fails three times in a row.
    @Published var stuckAlerts: Bool { didSet { defaults.set(stuckAlerts, forKey: "stuckAlerts") } }
    /// Offer the day's wrap-up at this hour (local time), if there was work.
    @Published var wrapUpEnabled: Bool { didSet { defaults.set(wrapUpEnabled, forKey: "wrapUpEnabled") } }
    @Published var wrapUpHour: Int { didSet { defaults.set(wrapUpHour, forKey: "wrapUpHour") } }
    /// Background noise while focusing: none, brown or pink.
    @Published var focusSound: FocusNoise.Kind { didSet { defaults.set(focusSound.rawValue, forKey: "focusSound") } }
    /// Shortcuts (from the Shortcuts app) run when a focus session starts and ends, e.g. to turn Do Not Disturb on and off.
    @Published var focusStartShortcut: String { didSet { defaults.set(focusStartShortcut, forKey: "focusStartShortcut") } }
    @Published var focusEndShortcut: String { didSet { defaults.set(focusEndShortcut, forKey: "focusEndShortcut") } }
    /// Clipboard history: keep the last things copied, in memory only. Paused keeps what is there and takes nothing new.
    @Published var clipboardEnabled: Bool { didSet { defaults.set(clipboardEnabled, forKey: "clipboardEnabled") } }
    @Published var clipboardPaused: Bool { didSet { defaults.set(clipboardPaused, forKey: "clipboardPaused") } }
    /// Look at GitHub every two minutes for your pull requests and review requests (with the gh command).
    @Published var pullRequestsEnabled: Bool { didSet { defaults.set(pullRequestsEnabled, forKey: "pullRequestsEnabled") } }
    /// Show each new screenshot and screen recording in the notch, to drag into Claude or any app.
    @Published var clipsEnabled: Bool { didSet { defaults.set(clipsEnabled, forKey: "clipsEnabled") } }
    /// Ask GitHub once a day whether a newer release exists, and say so. Nothing is ever downloaded.
    @Published var updateChecks: Bool { didSet { defaults.set(updateChecks, forKey: "updateChecks") } }
    /// Pages of the open notch the person has hidden from the rail (raw values of NotchPage). At least one stays.
    @Published private(set) var hiddenPages: Set<NotchPage> {
        didSet { defaults.set(hiddenPages.map(\.rawValue).sorted(), forKey: "hiddenPages") }
    }
    /// Codex can't save permission rules itself, so "Always" for Codex is kept here.
    @Published private(set) var codexRules: [CodexRule] { didSet { saveCodexRules() } }

    init() {
        touchIDForRisky = defaults.object(forKey: "touchIDForRisky") as? Bool ?? true
        touchIDPhrases = defaults.stringArray(forKey: "touchIDPhrases") ?? []
        globalAnswerKeys = defaults.object(forKey: "globalAnswerKeys") as? Bool ?? true
        keepAwake = defaults.object(forKey: "keepAwake") as? Bool ?? true
        stuckAlerts = defaults.object(forKey: "stuckAlerts") as? Bool ?? true
        wrapUpEnabled = defaults.object(forKey: "wrapUpEnabled") as? Bool ?? true
        wrapUpHour = defaults.object(forKey: "wrapUpHour") as? Int ?? 18
        clipsEnabled = defaults.object(forKey: "clipsEnabled") as? Bool ?? true
        updateChecks = defaults.object(forKey: "updateChecks") as? Bool ?? true
        clipboardEnabled = defaults.object(forKey: "clipboardEnabled") as? Bool ?? true
        pullRequestsEnabled = defaults.object(forKey: "pullRequestsEnabled") as? Bool ?? true
        clipboardPaused = defaults.object(forKey: "clipboardPaused") as? Bool ?? false
        focusSound = defaults.string(forKey: "focusSound").flatMap(FocusNoise.Kind.init(rawValue:)) ?? .none
        focusStartShortcut = defaults.string(forKey: "focusStartShortcut") ?? ""
        focusEndShortcut = defaults.string(forKey: "focusEndShortcut") ?? ""
        hiddenPages = NotchPage.hidden(from: defaults.stringArray(forKey: "hiddenPages") ?? [])
        codexRules = (defaults.data(forKey: "codexRules")).flatMap { try? JSONDecoder().decode([CodexRule].self, from: $0) } ?? []
    }

    /// The pages on the rail, in their usual order.
    var visiblePages: [NotchPage] { NotchPage.visible(hiding: hiddenPages) }

    /// Shows or hides a page. The last page on show can't be hidden, so the open notch always has one.
    func setPage(_ page: NotchPage, shown: Bool) {
        var hidden = hiddenPages
        if shown { hidden.remove(page) } else { hidden.insert(page) }
        guard !NotchPage.visible(hiding: hidden).isEmpty else { return }
        hiddenPages = hidden
    }

    func needsTouchID(_ approval: PendingApproval) -> Bool {
        // The phrases are looked for in everything the request carries, not only the line the card leads with.
        let text = ([approval.summary.detail, CommandText.from(approval.payload.toolInput) ?? ""] + approval.summary.allFields.map(\.value)).joined(separator: "\n")
        return TouchIDPolicy.requiresAuth(risk: approval.risk.level, detail: text, riskyNeedsAuth: touchIDForRisky, phrases: touchIDPhrases)
    }

    func addPhrase(_ phrase: String) {
        let trimmed = phrase.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !touchIDPhrases.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else { return }
        touchIDPhrases.append(trimmed)
    }

    func removePhrase(_ phrase: String) {
        touchIDPhrases.removeAll { $0 == phrase }
    }

    func addCodexRule(_ rule: CodexRule) {
        guard !codexRules.contains(rule) else { return }
        codexRules.append(rule)
    }

    func removeCodexRule(_ rule: CodexRule) {
        codexRules.removeAll { $0 == rule }
    }

    private func saveCodexRules() {
        if let data = try? JSONEncoder().encode(codexRules) { defaults.set(data, forKey: "codexRules") }
    }
}

/// Where settings live. A test copy of the app (MASTHEAD_TEST_MODE=1) keeps its own, emptied at each start,
/// so a test run can never change the real app's settings or Codex rules.
enum AppDefaults {
    static let testSuite = "dev.masthead.test"

    static let store: UserDefaults = {
        guard TestHooks.environment["MASTHEAD_TEST_MODE"] == "1", let test = UserDefaults(suiteName: testSuite) else {
            return .standard
        }
        test.removePersistentDomain(forName: testSuite)
        return test
    }()
}
