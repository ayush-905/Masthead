import Foundation

/// The app was called Crowsnest until December 2026. A copy with that name may have left things on a Mac: a support
/// folder, settings, a Reminders list, and MCP entries in Claude Code, the Claude app and Codex. They are carried
/// over the first time Masthead starts, and Setup takes the old entries out when it writes its own.
public enum LegacyName {
    public static let appName = "Crowsnest"
    public static let bundleIdentifier = "local.crowsnest.spike"
    /// The MCP server's name while the app was called Crowsnest.
    public static let serverName = "crowsnest"

    /// ~/Library/Application Support/Crowsnest
    public static var supportFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/\(appName)", isDirectory: true)
    }

    static let socketName = "crowsnest.sock"
    static let helperLinkName = "notch-hook"

    /// Moves what the old support folder holds into the new one and returns the names moved. Nothing already in the
    /// new folder is replaced: such an item stays where it was, and then the old folder stays too. The old socket
    /// and the old link to notch-hook are dropped, since a running app makes its own.
    /// Call it only when no copy of the old app is running.
    @discardableResult
    public static func moveSupportFolder(from old: URL, to new: URL, files: FileManager = .default) throws -> [String] {
        // A real folder only: a link that carries the old folder's name is left alone.
        guard kind(of: old, files) == .typeDirectory else { return [] }
        try? files.removeItem(at: old.appendingPathComponent(socketName))
        let link = old.appendingPathComponent(helperLinkName)
        if kind(of: link, files) == .typeSymbolicLink { try? files.removeItem(at: link) }

        let names = try files.contentsOfDirectory(atPath: old.path).sorted()
        // An empty new folder holds nothing to keep, so it makes way for the old one.
        if kind(of: new, files) == .typeDirectory, (try? files.contentsOfDirectory(atPath: new.path))?.isEmpty == true {
            try files.removeItem(at: new)
        }
        if kind(of: new, files) == nil {
            // The whole folder at once, so it keeps its permissions: only its owner can open it.
            try files.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.moveItem(at: old, to: new)
            return names
        }
        var moved: [String] = []
        for name in names where kind(of: new.appendingPathComponent(name), files) == nil {
            try files.moveItem(at: old.appendingPathComponent(name), to: new.appendingPathComponent(name))
            moved.append(name)
        }
        if try files.contentsOfDirectory(atPath: old.path).isEmpty { try files.removeItem(at: old) }
        return moved
    }

    /// Settings saved under the old name that the new settings don't have yet.
    public static func settingsToCarryOver(old: [String: Any], new: [String: Any]) -> [String: Any] {
        old.filter { new[$0.key] == nil }
    }

    /// What is at a path, without following a link; nil when nothing is there.
    private static func kind(of url: URL, _ files: FileManager) -> FileAttributeType? {
        (try? files.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
    }
}
