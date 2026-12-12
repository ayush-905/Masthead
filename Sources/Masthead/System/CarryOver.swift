import AppKit
import MastheadCore

/// Brings over what a copy called Crowsnest left on this Mac: its support folder (the activity log, the sessions,
/// the notes, Setup's backups) and its settings. It runs at start, before anything reads either, and does nothing
/// once there is nothing left to bring. A test copy never runs it.
@MainActor
enum CarryOver {
    static let settingsDoneKey = "carriedOverOldSettings"

    static func run() {
        guard !AppDelegate.testMode else { return }
        let files = FileManager.default
        let defaults = UserDefaults.standard
        let folderWaits = (try? files.attributesOfItem(atPath: LegacyName.supportFolder.path)) != nil
        let settingsWait = !defaults.bool(forKey: settingsDoneKey)
            && Bundle.main.bundleIdentifier != nil
            && defaults.persistentDomain(forName: LegacyName.bundleIdentifier) != nil
        guard folderWaits || settingsWait else { return }

        // Two copies must never share the files, so the old one goes first.
        guard quitOldCopies() else {
            let alert = NSAlert()
            alert.messageText = "\(LegacyName.appName) is still running"
            alert.informativeText = "Masthead is the new name of \(LegacyName.appName). Quit \(LegacyName.appName) from its menu, then open Masthead again."
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            exit(0)
        }

        if folderWaits {
            do {
                let moved = try LegacyName.moveSupportFolder(from: LegacyName.supportFolder, to: MastheadPaths.supportFolder)
                if !moved.isEmpty { log("carried over from \(LegacyName.appName): \(moved.joined(separator: ", "))") }
            } catch {
                // Nothing is lost: what could not be moved is still in the old folder, and the next start tries again.
                log("could not carry over \(LegacyName.appName)'s folder: \(error)")
            }
        }
        if settingsWait, let name = Bundle.main.bundleIdentifier, let old = defaults.persistentDomain(forName: LegacyName.bundleIdentifier) {
            let carried = LegacyName.settingsToCarryOver(old: old, new: defaults.persistentDomain(forName: name) ?? [:])
            for (key, value) in carried { defaults.set(value, forKey: key) }
            defaults.set(true, forKey: settingsDoneKey)
            log("carried over \(carried.count) settings from \(LegacyName.appName)")
        }
    }

    /// Asks every running copy of the old app to quit, and waits up to five seconds for them to go.
    private static func quitOldCopies() -> Bool {
        let old = NSRunningApplication.runningApplications(withBundleIdentifier: LegacyName.bundleIdentifier)
        guard !old.isEmpty else { return true }
        let pids = old.map(\.processIdentifier)
        old.forEach { $0.terminate() }
        for _ in 0..<50 {
            if pids.allSatisfy({ kill($0, 0) != 0 }) { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return false
    }
}
