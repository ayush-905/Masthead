import Foundation
import SQLite3

public struct PullRequestRef: Equatable, Sendable {
    public let number: Int?
    public let url: String

    public init(number: Int?, url: String) {
        self.number = number
        self.url = url
    }
}

/// One day of work, per project: what finished, what it cost, which pull requests, how many approvals.
public struct DayReport: Equatable, Sendable {
    public struct Project: Equatable, Sendable {
        public var name: String
        public var agents: [String] = []
        public var sessions = 0
        /// Claude Code's own estimate (the API price of the tokens), summed over the day's sessions.
        public var costUsd = 0.0
        public var finished: [String] = []
        public var pullRequests: [PullRequestRef] = []
        public var allowed = 0
        public var denied = 0

        public init(name: String) {
            self.name = name
        }
    }

    public var day: String
    public var projects: [Project]

    public init(day: String, projects: [Project]) {
        self.day = day
        self.projects = projects
    }
    public var totalCost: Double { projects.reduce(0) { $0 + $1.costUsd } }
    public var isEmpty: Bool { projects.isEmpty }
}

extension ActivityLog {
    func createLedgerTables() throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS cost_by_day (
                day TEXT NOT NULL, session TEXT NOT NULL, agent TEXT NOT NULL, project TEXT NOT NULL,
                first_cost REAL NOT NULL, last_cost REAL NOT NULL, updated REAL NOT NULL,
                PRIMARY KEY (day, session)
            );
            CREATE TABLE IF NOT EXISTS finished (
                at REAL NOT NULL, day TEXT NOT NULL, session TEXT NOT NULL, agent TEXT NOT NULL, project TEXT NOT NULL, message TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS finished_day ON finished (day);
            CREATE TABLE IF NOT EXISTS pull_requests (
                day TEXT NOT NULL, session TEXT NOT NULL, project TEXT NOT NULL, number INTEGER, url TEXT NOT NULL,
                PRIMARY KEY (day, url)
            );
            """)
    }

    /// A session's running cost as Claude Code reports it. The day's share is the rise since the session's last reading
    /// on an earlier day (the turn that ends with today's first reading is today's work); a new session counts from zero.
    public func recordCost(day: String, session: String, agent: String, project: String, cost: Double, at: Date = Date()) {
        queue.sync {
            let baseline = scalarDouble("SELECT last_cost FROM cost_by_day WHERE session = ? AND day < ? ORDER BY day DESC LIMIT 1", [session, day]) ?? 0
            var statement: OpaquePointer?
            let sql = """
                INSERT INTO cost_by_day (day, session, agent, project, first_cost, last_cost, updated) VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT (day, session) DO UPDATE SET last_cost = excluded.last_cost, project = excluded.project, updated = excluded.updated
                """
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(statement) }
            bind(statement, 1, day)
            bind(statement, 2, session)
            bind(statement, 3, agent)
            bind(statement, 4, project)
            sqlite3_bind_double(statement, 5, min(baseline, cost))
            sqlite3_bind_double(statement, 6, cost)
            sqlite3_bind_double(statement, 7, at.timeIntervalSince1970)
            sqlite3_step(statement)
        }
    }

    public func recordFinished(day: String, session: String, agent: String, project: String, message: String, at: Date = Date()) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        run("INSERT INTO finished (at, day, session, agent, project, message) VALUES (?, ?, ?, ?, ?, ?)",
            [at.timeIntervalSince1970, day, session, agent, project, String(trimmed.prefix(300))])
    }

    public func recordPullRequest(day: String, session: String, project: String, number: Int?, url: String) {
        run("INSERT OR IGNORE INTO pull_requests (day, session, project, number, url) VALUES (?, ?, ?, ?, ?)",
            [day, session, project, number.map(Double.init) as Any, url])
    }

    /// Everything recorded for one local day. `dayStart` and `dayEnd` bound the activity log's decisions.
    public func dayReport(day: String, dayStart: Date, dayEnd: Date) -> DayReport {
        queue.sync {
            var projects: [String: DayReport.Project] = [:]
            func project(_ name: String) -> DayReport.Project { projects[name] ?? DayReport.Project(name: name) }
            var sessions: [String: Set<String>] = [:]

            forEachRow("SELECT project, agent, session, first_cost, last_cost FROM cost_by_day WHERE day = ?", [day]) { row in
                var item = project(row.text(0))
                item.costUsd += max(0, row.double(4) - row.double(3))
                if !item.agents.contains(row.text(1)) { item.agents.append(row.text(1)) }
                sessions[item.name, default: []].insert(row.text(2))
                projects[item.name] = item
            }
            forEachRow("SELECT project, agent, session, message FROM finished WHERE day = ? ORDER BY at", [day]) { row in
                var item = project(row.text(0))
                if !item.agents.contains(row.text(1)) { item.agents.append(row.text(1)) }
                sessions[item.name, default: []].insert(row.text(2))
                if item.finished.last != row.text(3) { item.finished.append(row.text(3)) }
                projects[item.name] = item
            }
            forEachRow("SELECT project, number, url FROM pull_requests WHERE day = ? ORDER BY number", [day]) { row in
                var item = project(row.text(0))
                item.pullRequests.append(PullRequestRef(number: row.isNull(1) ? nil : Int(row.double(1)), url: row.text(2)))
                projects[item.name] = item
            }
            forEachRow("SELECT project, outcome, COUNT(*) FROM activity WHERE at >= ? AND at < ? GROUP BY project, outcome",
                       [dayStart.timeIntervalSince1970, dayEnd.timeIntervalSince1970]) { row in
                var item = project(row.text(0))
                let count = Int(row.double(2))
                switch ActivityEntry.Outcome(rawValue: row.text(1)) {
                case .allowed?, .alwaysAllowed?: item.allowed += count
                case .denied?: item.denied += count
                default: break
                }
                projects[item.name] = item
            }
            for (name, ids) in sessions { projects[name]?.sessions = ids.count }
            let ordered = projects.values.sorted { ($0.costUsd, $1.name) > ($1.costUsd, $0.name) }
            return DayReport(day: day, projects: ordered)
        }
    }

    // MARK: Small helpers (call inside `queue`)

    struct Row {
        let statement: OpaquePointer?
        func text(_ index: Int32) -> String { sqlite3_column_text(statement, index).map { String(cString: $0) } ?? "" }
        func double(_ index: Int32) -> Double { sqlite3_column_double(statement, index) }
        func isNull(_ index: Int32) -> Bool { sqlite3_column_type(statement, index) == SQLITE_NULL }
    }

    private func prepare(_ sql: String, _ values: [Any]) -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case let text as String: bind(statement, index, text)
            case let number as Double: sqlite3_bind_double(statement, index, number)
            case let number as Int: sqlite3_bind_int64(statement, index, Int64(number))
            default: sqlite3_bind_null(statement, index)
            }
        }
        return statement
    }

    private func forEachRow(_ sql: String, _ values: [Any], _ body: (Row) -> Void) {
        guard let statement = prepare(sql, values) else { return }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW { body(Row(statement: statement)) }
    }

    private func scalarDouble(_ sql: String, _ values: [Any]) -> Double? {
        var result: Double?
        forEachRow(sql, values) { result = $0.double(0) }
        return result
    }

    private func run(_ sql: String, _ values: [Any]) {
        queue.sync {
            guard let statement = prepare(sql, values) else { return }
            defer { sqlite3_finalize(statement) }
            sqlite3_step(statement)
        }
    }
}

/// The end-of-day wrap-up as plain text, ready to paste into a stand-up.
public enum WrapUp {
    public static func text(_ report: DayReport, title: String) -> String {
        guard !report.isEmpty else { return "\(title)\nNo agent work recorded." }
        var lines = [title]
        if report.totalCost > 0 { lines.append(String(format: "Estimated cost: $%.2f", report.totalCost)) }
        for project in report.projects {
            var head = "\n\(project.name)"
            var facts: [String] = []
            if project.sessions > 0 { facts.append("\(project.sessions) session\(project.sessions == 1 ? "" : "s")") }
            if !project.agents.isEmpty { facts.append(project.agents.map(Self.agentName).joined(separator: " and ")) }
            if project.costUsd > 0 { facts.append(String(format: "about $%.2f", project.costUsd)) }
            if !facts.isEmpty { head += " (" + facts.joined(separator: ", ") + ")" }
            lines.append(head)
            for message in project.finished.suffix(8) { lines.append("• " + message) }
            if project.finished.count > 8 { lines.append("• …and \(project.finished.count - 8) more") }
            for pr in project.pullRequests { lines.append("• Pull request " + (pr.number.map { "#\($0) " } ?? "") + pr.url) }
            if project.allowed + project.denied > 0 {
                lines.append("• " + approvalsLine(allowed: project.allowed, denied: project.denied))
            }
        }
        return lines.joined(separator: "\n")
    }

    public static func approvalsLine(allowed: Int, denied: Int) -> String {
        let total = allowed + denied
        return "\(total) approval\(total == 1 ? "" : "s") in the notch: \(allowed) allowed, \(denied) denied"
    }

    static func agentName(_ raw: String) -> String {
        Agent(rawValue: raw)?.displayName ?? raw
    }
}
