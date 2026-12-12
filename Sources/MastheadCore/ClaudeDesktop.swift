import Foundation

/// The Claude desktop app: links that open one of its sessions, and what it keeps about each session on this Mac.
public enum ClaudeDesktop {
    public static let bundleIdentifier = "com.anthropic.claudefordesktop"

    /// The app's own session ids look like "local_<uuid>". Checking the shape also keeps ids out of paths and links.
    public static func isSessionId(_ id: String?) -> Bool {
        guard let id else { return false }
        return id.range(of: #"^local_[A-Za-z0-9-]{1,64}$"#, options: .regularExpression) != nil
    }

    /// claude://code/continue?session=local_… shows that session in the app.
    public static func link(hostSessionId: String?) -> URL? {
        guard isSessionId(hostSessionId), let id = hostSessionId else { return nil }
        return URL(string: "claude://code/continue?session=\(id)")
    }

    /// What the app keeps about a session that Masthead uses: the name in its sidebar, when it was last in view,
    /// and the Claude Code session ids it has run the session under (the current one first).
    public struct SessionInfo: Equatable, Sendable {
        public var title: String?
        public var lastFocusedAt: Date?
        public var cliSessionIds: [String]

        public init(title: String? = nil, lastFocusedAt: Date? = nil, cliSessionIds: [String] = []) {
            self.title = title
            self.lastFocusedAt = lastFocusedAt
            self.cliSessionIds = cliSessionIds
        }
    }

    /// Where the app keeps one JSON file per session. MASTHEAD_CLAUDE_SESSIONS points elsewhere, for tests.
    public static var sessionsFolder: URL {
        if let folder = TestHooks.environment["MASTHEAD_CLAUDE_SESSIONS"], !folder.isEmpty {
            return URL(fileURLWithPath: folder)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
    }

    /// <folder>/<account>/<organization>/<id>.json
    public static func sessionFile(_ id: String, in folder: URL = sessionsFolder) -> URL? {
        guard isSessionId(id) else { return nil }
        let files = FileManager.default
        let accounts = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for account in accounts {
            let organizations = (try? files.contentsOfDirectory(at: account, includingPropertiesForKeys: nil)) ?? []
            for organization in organizations {
                let file = organization.appendingPathComponent(id + ".json")
                if files.fileExists(atPath: file.path) { return file }
            }
        }
        return nil
    }

    /// Reads only the title, lastFocusedAt (milliseconds since 1970) and Claude Code session ids from a session file.
    public static func info(fromSessionFile data: Data) -> SessionInfo? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let title = (object["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let focused = (object["lastFocusedAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
        let current = (object["cliSessionId"] as? String).map { [$0] } ?? []
        let prior = object["priorCliSessionIds"] as? [String] ?? []
        return SessionInfo(title: title.flatMap { $0.isEmpty ? nil : String($0.prefix(120)) }, lastFocusedAt: focused,
                           cliSessionIds: current + prior)
    }

    public static func info(for id: String, in folder: URL = sessionsFolder) -> SessionInfo? {
        guard let file = sessionFile(id, in: folder), let data = try? Data(contentsOf: file) else { return nil }
        return info(fromSessionFile: data)
    }

    /// The session the app had in view most recently. The app writes lastFocusedAt into a session's file when it comes
    /// into view, so only files changed since `since` can hold a newer one; the rest are never opened.
    public static func sessionInView(changedSince since: Date, in folder: URL = sessionsFolder) -> String? {
        let files = FileManager.default
        var newest: (id: String, at: Date)?
        for account in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            for organization in (try? files.contentsOfDirectory(at: account, includingPropertiesForKeys: nil)) ?? [] {
                let entries = (try? files.contentsOfDirectory(at: organization, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
                for file in entries where file.pathExtension == "json" {
                    let id = file.deletingPathExtension().lastPathComponent
                    guard isSessionId(id),
                          let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                          changed >= since.addingTimeInterval(-1),
                          let data = try? Data(contentsOf: file),
                          let focused = info(fromSessionFile: data)?.lastFocusedAt else { continue }
                    if newest.map({ focused > $0.at }) ?? true { newest = (id, focused) }
                }
            }
        }
        return newest?.id
    }
}
