import AppKit
import MastheadCore

/// Looks once a day for a newer release on GitHub and says so in the notch and the menu. It never downloads or
/// installs anything: the note and the menu item open the release's page. A test copy never asks GitHub.
@MainActor
final class UpdatesModel {
    /// The newer release found, for the menu item.
    private(set) var available: UpdateCheck.Release?
    private let model: AppModel
    private let preferences: Preferences
    private var looking = false

    init(model: AppModel, preferences: Preferences) {
        self.model = model
        self.preferences = preferences
    }

    /// The version that is running; nil for a copy started outside its app bundle, which then never looks.
    static var currentVersion: String? { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String }

    private var lastLook: Date? {
        get { AppDefaults.store.object(forKey: "updateLastLook") as? Date }
        set { AppDefaults.store.set(newValue, forKey: "updateLastLook") }
    }

    /// The release the person has already been told about, so each one is announced once.
    private var toldVersion: String? {
        get { AppDefaults.store.string(forKey: "updateToldVersion") }
        set { AppDefaults.store.set(newValue, forKey: "updateToldVersion") }
    }

    /// Called every minute; asks GitHub at most once a day, and only while the setting is on.
    func lookIfDue(now: Date = Date()) {
        guard preferences.updateChecks, UpdateCheck.isDue(lastCheck: lastLook, now: now) else { return }
        look(byHand: false)
    }

    /// Asks GitHub now. A look asked for from the menu always answers, also when there is nothing newer.
    func look(byHand: Bool) {
        guard !AppDelegate.testMode, !looking, let current = Self.currentVersion else { return }
        looking = true
        lastLook = Date()
        var request = URLRequest(url: UpdateCheck.latestReleaseURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Masthead/\(current)", forHTTPHeaderField: "User-Agent")
        // No cookies, no cache, nothing kept: the request says only which version asks.
        let session = URLSession(configuration: .ephemeral)
        let finish: @MainActor @Sendable (UpdateCheck.Release?, Bool) -> Void = { [weak self] release, reached in
            self?.looking = false
            self?.found(release, reached: reached, byHand: byHand, current: current)
        }
        session.dataTask(with: request) { data, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode
            let release = status == 200 ? data.flatMap(UpdateCheck.release(fromJSON:)) : nil
            DispatchQueue.main.async { MainActor.assumeIsolated { finish(release, status != nil) } }
        }.resume()
        session.finishTasksAndInvalidate()
    }

    /// What a look found. The test scripts come in here too, so the note is checked without GitHub.
    func found(_ release: UpdateCheck.Release?, reached: Bool, byHand: Bool, current: String) {
        if let release, UpdateCheck.isNewer(release.version, than: current) {
            available = release
            // One note per release; after that the menu item is the reminder.
            if byHand || toldVersion != release.version {
                toldVersion = release.version
                model.announceUpdate(version: release.version, page: release.page)
            }
            log("updates: \(release.version) is out (this is \(current))")
        } else {
            available = nil
            if byHand {
                model.announceNoUpdate(reached ? "Masthead \(current) is the newest release" : "Couldn't reach GitHub to look for a newer release")
            }
        }
    }

    func openDownloadPage() {
        NSWorkspace.shared.open(available?.page ?? UpdateCheck.releasesPage)
    }
}
