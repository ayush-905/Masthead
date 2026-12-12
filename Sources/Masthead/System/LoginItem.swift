import ServiceManagement

/// Whether macOS starts Masthead when you log in. It reads and changes the real login item,
/// the one listed in System Settings, so it can never disagree with what macOS will do.
@MainActor
enum LoginItem {
    enum Status {
        /// macOS will start Masthead at login.
        case enabled
        /// Masthead is not a login item.
        case notRegistered
        /// Masthead asked, and macOS waits for you to allow it in System Settings.
        case requiresApproval
        /// macOS doesn't know this copy of the app yet.
        case notFound

        /// True when Masthead has asked to start at login, allowed yet or not.
        var isOn: Bool { self == .enabled || self == .requiresApproval }
    }

    /// False in a test copy, which must never touch your login items.
    static var canChange: Bool { !AppDelegate.testMode }

    static var status: Status {
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notFound: return .notFound
        case .notRegistered: return .notRegistered
        @unknown default: return .notRegistered
        }
    }

    /// Adds or removes the login item. Returns what went wrong, or nil when it worked.
    static func setEnabled(_ enabled: Bool) -> String? {
        guard canChange else { return "A test copy can't change login items." }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return nil
        } catch {
            // macOS reports an error while it waits for approval, and when there was nothing to remove.
            // Neither is a failure if the login item ended up the way it was asked to be.
            return status.isOn == enabled ? nil : error.localizedDescription
        }
    }
}
