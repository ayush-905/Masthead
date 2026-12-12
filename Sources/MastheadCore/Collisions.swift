import Foundation

/// Which session changed which file, and when: used to warn when two sessions work on the same file.
public struct EditLog: Sendable {
    public struct Entry: Equatable, Sendable {
        public var sessionId: String
        public var filePath: String
        public var at: Date
    }

    /// Changes older than this are forgotten.
    public static let keepSeconds: TimeInterval = 30 * 60
    /// Two sessions changing one file within this time is a collision.
    public static let collisionSeconds: TimeInterval = 10 * 60

    public private(set) var entries: [Entry] = []

    public init() {}

    /// Notes that a session changed a file. Only its latest change to each file is kept.
    public mutating func record(sessionId: String, filePath: String, at: Date = Date()) {
        entries.removeAll { ($0.sessionId == sessionId && $0.filePath == filePath) || at.timeIntervalSince($0.at) > Self.keepSeconds }
        entries.append(Entry(sessionId: sessionId, filePath: filePath, at: at))
    }

    /// The latest change to the file by any other session in the last `seconds`.
    public func otherChange(to path: String, besides sessionId: String, within seconds: TimeInterval = EditLog.collisionSeconds, now: Date = Date()) -> Entry? {
        entries.last { $0.filePath == path && $0.sessionId != sessionId && now.timeIntervalSince($0.at) <= seconds }
    }

    /// The other session that changed the file in the last `seconds`, if any.
    public func otherSession(whoChanged path: String, besides sessionId: String, within seconds: TimeInterval = EditLog.collisionSeconds, now: Date = Date()) -> String? {
        otherChange(to: path, besides: sessionId, within: seconds, now: now)?.sessionId
    }

    /// True for a git command that can throw away uncommitted work or rewrite what another session is building on.
    public static func isDestructiveGit(_ command: String) -> Bool {
        // Quoted text (a commit message, say) is not part of the command.
        let bare = command.replacingOccurrences(of: #""[^"]*"|'[^']*'"#, with: "Q", options: .regularExpression)
        let parts = bare.components(separatedBy: CharacterSet(charactersIn: ";&|\n()"))
        for part in parts {
            var words = part.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let git = words.firstIndex(where: { $0 == "git" || $0.hasSuffix("/git") }) else { continue }
            words.removeFirst(git + 1)
            // Options of git itself come before the command: git -C path reset.
            while let first = words.first, first.hasPrefix("-") {
                words.removeFirst(["-C", "-c", "--git-dir", "--work-tree"].contains(first) ? min(2, words.count) : 1)
            }
            guard let verb = words.first else { continue }
            let args = Array(words.dropFirst())
            let short: (Character) -> Bool = { letter in args.contains { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains(letter) } }
            switch verb {
            case "reset": if args.contains("--hard") { return true }
            case "checkout": if args.contains("--") || args.contains(".") || args.contains("--force") || short("f") { return true }
            case "restore":
                let stagedOnly = (args.contains("--staged") || short("S")) && !(args.contains("--worktree") || short("W"))
                if !stagedOnly { return true }
            case "clean": if !(args.contains("--dry-run") || short("n")) { return true }
            case "stash": if args.isEmpty || ["push", "save"].contains(args[0]) || args[0].hasPrefix("-") { return true }
            case "switch": if args.contains("--force") || args.contains("--discard-changes") || short("f") { return true }
            case "rebase": return true
            case "push": if args.contains(where: { $0.hasPrefix("--force") }) || short("f") { return true }
            default: break
            }
        }
        return false
    }
}
