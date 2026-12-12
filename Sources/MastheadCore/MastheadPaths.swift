import Foundation

public enum MastheadPaths {
    /// ~/Library/Application Support/Masthead
    public static var supportFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Masthead", isDirectory: true)
    }

    /// A link the running app keeps pointed at its own notch-hook, so the usage mod (and anything else outside the
    /// app) finds the helper wherever the app is kept.
    public static var helperLink: URL { supportFolder.appendingPathComponent("notch-hook") }

    /// The socket the app listens on. MASTHEAD_SOCKET overrides it, for running a second copy in tests; a build
    /// without test hooks ignores it, so nothing can point the helper at another listener.
    public static var socketPath: String {
        if let override = TestHooks.environment["MASTHEAD_SOCKET"], !override.isEmpty {
            return override
        }
        return supportFolder.appendingPathComponent("masthead.sock").path
    }
}
