import Foundation

// The app and notch-hook talk over a Unix socket, one JSON object per line.
// The helper sends one ClientMessage, the app sends back one ServerReply, then the connection closes.

public enum Agent: String, Codable, Sendable {
    case claude
    case codex
    /// A chat in the Claude desktop app (not Claude Code), through the MCP tools only: no hooks, no transcript.
    case claudeApp = "claude-app"

    public var displayName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .claudeApp: return "Claude app"
        }
    }
}

/// `ask` means "no answer from the notch": the agent falls back to its own terminal prompt.
public enum Decision: String, Codable, Sendable {
    case allow
    case deny
    case ask
}

/// Where the agent runs, so the notch can jump back to the exact terminal tab.
public struct TerminalContext: Codable, Equatable, Sendable {
    public var termProgram: String?
    /// Terminal.app sets TERM_SESSION_ID; iTerm2 sets ITERM_SESSION_ID ("w0t1p0:UUID").
    public var termSessionId: String?
    public var itermSessionId: String?
    public var tmuxPane: String?
    /// TMUX: "socket path,server pid,session".
    public var tmux: String?
    /// __CFBundleIdentifier: the app the terminal runs in, e.g. com.googlecode.iterm2 or com.microsoft.VSCode.
    public var bundleIdentifier: String?
    /// e.g. /dev/ttys003.
    public var tty: String?
    /// The agent's own process, used to notice sessions whose terminal was closed.
    public var agentPid: Int32?
    /// CLAUDE_CODE_HOST_SESSION_ID: the Claude desktop app's own id for the session ("local_…"), when the app runs it.
    public var hostSessionId: String?

    public init(termProgram: String? = nil, termSessionId: String? = nil, itermSessionId: String? = nil, tmuxPane: String? = nil,
                tmux: String? = nil, bundleIdentifier: String? = nil, tty: String? = nil, agentPid: Int32? = nil, hostSessionId: String? = nil) {
        self.termProgram = termProgram
        self.termSessionId = termSessionId
        self.itermSessionId = itermSessionId
        self.tmuxPane = tmuxPane
        self.tmux = tmux
        self.bundleIdentifier = bundleIdentifier
        self.tty = tty
        self.agentPid = agentPid
        self.hostSessionId = hostSessionId
    }

    /// Built inside the hook helper from its environment and its parent processes.
    public static func current(environment: [String: String], hookParent: Int32) -> TerminalContext {
        let agent = ProcessLookup.agentPid(hookParent: hookParent)
        return TerminalContext(
            termProgram: environment["TERM_PROGRAM"],
            termSessionId: environment["TERM_SESSION_ID"],
            itermSessionId: environment["ITERM_SESSION_ID"],
            tmuxPane: environment["TMUX_PANE"],
            tmux: environment["TMUX"],
            bundleIdentifier: environment["__CFBundleIdentifier"],
            tty: ProcessLookup.controllingTTY(of: agent) ?? ProcessLookup.controllingTTY(of: getpid()),
            agentPid: agent,
            hostSessionId: environment["CLAUDE_CODE_HOST_SESSION_ID"]
        )
    }
}

public struct ClientMessage: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// A permission request from a hook. The app replies once the person answers in the notch.
        case permission
        /// Answer the oldest waiting request without a click. Used by the test scripts.
        case debugAnswer = "debug-answer"
        /// Report what the app is showing. Used by the test scripts.
        case status
        /// A Claude Code hook event such as Stop. The app acknowledges once it has queued it, keeping events in order.
        case event
        /// Claude Code's status line input, for the usage bars.
        case statusLine = "status-line"
        /// Open or close the notch as if hovered (payload "on" or "off"). Used by the test scripts.
        case debugExpand = "debug-expand"
        /// Render what each screen shows into PNG files in the folder given as payload. Used by the test scripts.
        case debugSnapshot = "debug-snapshot"
        /// Show the Setup or Activity window without focus, save a picture of it, hide it. Payload "setup|FOLDER". For tests.
        case debugWindow = "debug-window"
        /// Keep these files in Clips, as if dropped on the notch (payload: one path per line). For tests.
        case debugDrop = "debug-drop"
        /// Tasks and notes test commands (payload "verb argument"). For tests.
        case debugTasks = "debug-tasks"
        /// Focus timer test commands (payload "verb argument"). For tests.
        case debugFocus = "debug-focus"
        /// Clipboard history test commands (payload "verb argument"). A test copy only.
        case debugClipboard = "debug-clipboard"
        /// An MCP tool call from an agent (payload: a NotchTool as JSON). For notch_ask the app replies once the
        /// person picks an option; the others are acknowledged at once.
        case tool

        /// The debug-* commands: for the test scripts, and refused by the real app. `status` is not one of them;
        /// the real app answers it with counts only.
        public var isTestCommand: Bool {
            switch self {
            case .debugAnswer, .debugExpand, .debugSnapshot, .debugWindow, .debugDrop, .debugTasks, .debugFocus, .debugClipboard: return true
            case .permission, .status, .event, .statusLine, .tool: return false
            }
        }
    }

    public var type: Kind
    public var agent: Agent?
    /// The hook's stdin exactly as the agent sent it (or the argument of a debug message).
    public var payload: String?
    public var context: TerminalContext?
    public var decision: Decision?
    /// The folder the sender runs in, when there is no hook payload to carry it (MCP tool calls).
    public var cwd: String?

    public init(type: Kind, agent: Agent? = nil, payload: String? = nil, context: TerminalContext? = nil, decision: Decision? = nil, cwd: String? = nil) {
        self.type = type
        self.agent = agent
        self.payload = payload
        self.context = context
        self.decision = decision
        self.cwd = cwd
    }
}

public struct ServerReply: Codable, Equatable, Sendable {
    public var decision: Decision?
    public var message: String?
    /// With allow: rules for the agent to save, so it stops asking ("Always allow").
    public var updatedPermissions: [JSONValue]?
    /// With allow: the tool's input to use instead, e.g. Claude's question with the answers filled in.
    public var updatedInput: JSONValue?
    public var ok: Bool?
    public var error: String?

    public init(decision: Decision? = nil, message: String? = nil, updatedPermissions: [JSONValue]? = nil, updatedInput: JSONValue? = nil,
                ok: Bool? = nil, error: String? = nil) {
        self.decision = decision
        self.message = message
        self.updatedPermissions = updatedPermissions
        self.updatedInput = updatedInput
        self.ok = ok
        self.error = error
    }
}

public enum WireCoding {
    /// One line of JSON, newline included.
    public static func encodeLine<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }

    public static func decode<T: Decodable>(_ type: T.Type, from line: Data) throws -> T {
        try JSONDecoder().decode(type, from: line)
    }
}
