import MastheadCore
import Foundation

/// What is kept of a session between runs of the app, so a restart shows the running sessions again.
struct SavedSession: Codable {
    var id: String
    var agent: Agent
    var cwd: String?
    var project: String
    var title: String?
    var appTitle: String?
    var status: String
    var statusSince: Date
    var lastActivity: Date
    var lastMessage: String?
    var context: TerminalContext?
    var model: String?
    var costUsd: Double?
    var transcriptPath: String?

    init(_ session: AgentSession) {
        id = session.id
        agent = session.agent
        cwd = session.cwd
        project = session.project
        title = session.title
        appTitle = session.appTitle
        status = SavedSession.name(of: session.status)
        statusSince = session.statusSince
        lastActivity = session.lastActivity
        lastMessage = session.lastMessage
        context = session.context
        model = session.model
        costUsd = session.costUsd
        transcriptPath = session.transcriptPath
    }

    /// A request that was waiting can no longer be answered here (its helper went with the old app), so it comes back as working.
    var session: AgentSession {
        var session = AgentSession(id: id, agent: agent, cwd: cwd, project: project, status: restoredStatus, statusSince: statusSince,
                                   lastActivity: lastActivity, context: context)
        session.title = title
        session.appTitle = appTitle
        session.lastMessage = lastMessage
        session.model = model
        session.costUsd = costUsd
        session.transcriptPath = transcriptPath
        return session
    }

    private var restoredStatus: SessionStatus {
        switch status {
        case "working", "needsYou": return .working
        case "waitingForInput": return .waitingForInput
        case "done": return .done
        case "ready": return .ready
        default: return .failed(lastMessage ?? "unknown error")
        }
    }

    private static func name(of status: SessionStatus) -> String {
        switch status {
        case .ready: return "ready"
        case .working: return "working"
        case .needsYou: return "needsYou"
        case .waitingForInput: return "waitingForInput"
        case .done: return "done"
        case .failed: return "failed"
        }
    }
}

/// The file the session list is kept in between runs.
enum SessionStore {
    /// Sessions quiet for longer than this are not brought back.
    static let keepFor: TimeInterval = 8 * 3600

    /// Next to the activity log. A test copy keeps none unless MASTHEAD_SESSIONS_FILE names one.
    static func path(testMode: Bool, environment: [String: String] = TestHooks.environment) -> String? {
        if let path = environment["MASTHEAD_SESSIONS_FILE"], !path.isEmpty { return path }
        if testMode { return nil }
        return URL(fileURLWithPath: ActivityLog.defaultPath).deletingLastPathComponent().appendingPathComponent("sessions.json").path
    }

    /// The saved sessions whose agent is still running, or, when its process isn't known, that were active recently.
    static func load(_ path: String, now: Date = Date()) -> [AgentSession] {
        guard let data = FileManager.default.contents(atPath: path), let saved = try? decoder.decode([SavedSession].self, from: data) else { return [] }
        return saved.filter { session in
            guard now.timeIntervalSince(session.lastActivity) < keepFor else { return false }
            if let pid = session.context?.agentPid, pid > 1 { return ProcessLookup.isAlive(pid) }
            return true
        }.map(\.session)
    }

    static func save(_ sessions: [AgentSession], to path: String) {
        guard let data = try? encoder.encode(sessions.map(SavedSession.init)) else { return }
        try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()
}
