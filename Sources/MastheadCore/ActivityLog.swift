import Foundation
import SQLite3

/// One decision on a permission request.
public struct ActivityEntry: Equatable, Sendable {
    public enum Outcome: String, Sendable, CaseIterable {
        case allowed = "allow"
        case denied = "deny"
        case alwaysAllowed = "always allow"
        /// The hook went away first: it timed out, or the person answered in the terminal.
        case leftToTerminal = "left to terminal"
        /// Answered in the Claude app or the terminal while the card was showing; the notch saw it in the transcript.
        case answeredElsewhere = "answered elsewhere"
    }

    public var date: Date
    public var agent: String
    public var sessionId: String
    public var project: String
    public var toolName: String
    public var detail: String
    public var risk: RiskLevel
    public var outcome: Outcome
    /// For "always allow": the rules that were saved.
    public var rule: String?

    public init(date: Date, agent: String, sessionId: String, project: String, toolName: String, detail: String,
                risk: RiskLevel, outcome: Outcome, rule: String? = nil) {
        self.date = date
        self.agent = agent
        self.sessionId = sessionId
        self.project = project
        self.toolName = toolName
        self.detail = detail
        self.risk = risk
        self.outcome = outcome
        self.rule = rule
    }
}

/// Every decision, plus the daily ledger (cost, finished turns, pull requests), in a SQLite file in Application Support.
public final class ActivityLog: @unchecked Sendable {
    public struct Failure: Error, CustomStringConvertible {
        public let description: String
    }

    var db: OpaquePointer?
    let queue = DispatchQueue(label: "masthead.activity")
    static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// MASTHEAD_ACTIVITY_PATH overrides it, so test runs keep their made-up requests out of the real log.
    public static var defaultPath: String {
        if let override = TestHooks.environment["MASTHEAD_ACTIVITY_PATH"], !override.isEmpty { return override }
        return MastheadPaths.supportFolder.appendingPathComponent("activity.sqlite").path
    }

    public init(path: String) throws {
        let folder = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard sqlite3_open(path, &db) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(db)
            throw Failure(description: "could not open \(path): \(message)")
        }
        try execute("""
            CREATE TABLE IF NOT EXISTS activity (
                id INTEGER PRIMARY KEY,
                at REAL NOT NULL,
                agent TEXT NOT NULL,
                session TEXT NOT NULL,
                project TEXT NOT NULL,
                tool TEXT NOT NULL,
                detail TEXT NOT NULL,
                risk INTEGER NOT NULL,
                outcome TEXT NOT NULL,
                rule TEXT
            );
            CREATE INDEX IF NOT EXISTS activity_at ON activity (at);
            """)
        try createLedgerTables()
    }

    deinit {
        sqlite3_close(db)
    }

    public func record(_ entry: ActivityEntry) {
        queue.sync {
            var statement: OpaquePointer?
            let sql = "INSERT INTO activity (at, agent, session, project, tool, detail, risk, outcome, rule) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)"
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_double(statement, 1, entry.date.timeIntervalSince1970)
            bind(statement, 2, entry.agent)
            bind(statement, 3, entry.sessionId)
            bind(statement, 4, entry.project)
            bind(statement, 5, entry.toolName)
            // Keep the log small: a Write request carries the whole file.
            bind(statement, 6, String(entry.detail.prefix(2000)))
            sqlite3_bind_int(statement, 7, Int32(entry.risk.rawValue))
            bind(statement, 8, entry.outcome.rawValue)
            if let rule = entry.rule { bind(statement, 9, rule) } else { sqlite3_bind_null(statement, 9) }
            sqlite3_step(statement)
        }
    }

    /// Newest first.
    public func recent(limit: Int = 500) -> [ActivityEntry] {
        queue.sync {
            var statement: OpaquePointer?
            let sql = "SELECT at, agent, session, project, tool, detail, risk, outcome, rule FROM activity ORDER BY at DESC, id DESC LIMIT ?"
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int(statement, 1, Int32(limit))
            var entries: [ActivityEntry] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                entries.append(ActivityEntry(
                    date: Date(timeIntervalSince1970: sqlite3_column_double(statement, 0)),
                    agent: text(statement, 1) ?? "",
                    sessionId: text(statement, 2) ?? "",
                    project: text(statement, 3) ?? "",
                    toolName: text(statement, 4) ?? "",
                    detail: text(statement, 5) ?? "",
                    risk: RiskLevel(rawValue: Int(sqlite3_column_int(statement, 6))) ?? .low,
                    outcome: ActivityEntry.Outcome(rawValue: text(statement, 7) ?? "") ?? .leftToTerminal,
                    rule: text(statement, 8)
                ))
            }
            return entries
        }
    }

    func execute(_ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? "unknown error"
            sqlite3_free(error)
            throw Failure(description: message)
        }
    }

    func bind(_ statement: OpaquePointer?, _ index: Int32, _ value: String) {
        sqlite3_bind_text(statement, index, value, -1, Self.transient)
    }

    func text(_ statement: OpaquePointer?, _ index: Int32) -> String? {
        guard let pointer = sqlite3_column_text(statement, index) else { return nil }
        return String(cString: pointer)
    }
}
