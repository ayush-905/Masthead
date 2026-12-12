import Foundation

/// The tools agents can call to reach the notch.
public enum NotchTool: Codable, Equatable, Sendable {
    /// A status line on the agent's session row, with an optional percentage. `done` clears it.
    case progress(message: String, title: String?, percent: Double?, done: Bool)
    /// A multiple-choice question; the tool call waits until the person picks an option or time runs out.
    case ask(question: String, options: [String], detail: String?, timeoutSeconds: Int)
    /// A short note dropped from the notch, with a sound.
    case notify(message: String, title: String?, level: Level)
    /// A follow-up for the person, added to their task list; `due` in plain words ("tomorrow 10am").
    case task(title: String, due: String?, notes: String?)

    public enum Level: String, Codable, Sendable, CaseIterable {
        case info
        case success
        case warning
        case error
    }

    public static let askDefaultSeconds = 600
    public static let askLimits = 30...3600
    public static let maxOptions = 6

    public struct Invalid: Error, Equatable {
        public let message: String
    }

    /// Checks a tool call's arguments and turns them into a tool, or says plainly what is wrong.
    public static func parse(name: String, arguments: JSONValue) -> Result<NotchTool, Invalid> {
        func text(_ key: String) -> String? {
            arguments[key]?.stringValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        func number(_ key: String) -> Double? {
            if case .number(let value)? = arguments[key] { return value }
            return nil
        }
        switch name {
        case "notch_progress":
            guard let message = text("message") else { return .failure(Invalid(message: "notch_progress needs a message.")) }
            let percent = number("percent").map { min(max($0, 0), 100) }
            var done = false
            if case .bool(let value)? = arguments["done"] { done = value }
            return .success(.progress(message: String(message.prefix(300)), title: text("title").map { String($0.prefix(80)) }, percent: percent, done: done))
        case "notch_ask":
            guard let question = text("question") else { return .failure(Invalid(message: "notch_ask needs a question.")) }
            guard case .array(let raw)? = arguments["options"] else {
                return .failure(Invalid(message: "notch_ask needs options: a list of 2 to \(maxOptions) short answers."))
            }
            let options = raw.compactMap(\.stringValue).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard (2...maxOptions).contains(options.count), options.count == raw.count else {
                return .failure(Invalid(message: "notch_ask needs 2 to \(maxOptions) options, each a non-empty string."))
            }
            guard Set(options).count == options.count else { return .failure(Invalid(message: "notch_ask options must all be different.")) }
            let seconds = number("timeout_seconds").map(\.wholeNumber) ?? askDefaultSeconds
            let timeout = min(max(seconds, askLimits.lowerBound), askLimits.upperBound)
            return .success(.ask(question: String(question.prefix(500)), options: options.map { String($0.prefix(120)) },
                                 detail: text("detail").map { String($0.prefix(1000)) }, timeoutSeconds: timeout))
        case "notch_notify":
            guard let message = text("message") else { return .failure(Invalid(message: "notch_notify needs a message.")) }
            let level = text("level").flatMap(Level.init(rawValue:)) ?? .info
            return .success(.notify(message: String(message.prefix(300)), title: text("title").map { String($0.prefix(80)) }, level: level))
        case "notch_task":
            guard let title = text("title") else { return .failure(Invalid(message: "notch_task needs a title.")) }
            return .success(.task(title: String(title.prefix(200)), due: text("due").map { String($0.prefix(80)) },
                                  notes: text("notes").map { String($0.prefix(1000)) }))
        default:
            return .failure(Invalid(message: "Unknown tool \(name). Masthead has notch_progress, notch_ask, notch_notify and notch_task."))
        }
    }

    /// The same tool with every text cut to its limit and every number inside its range, or nil when it can't be
    /// shown (a question without 2 to 6 different options). `parse` already returns tools like this; the app puts
    /// whatever arrives on its socket through here as well, because not every sender went through `parse`.
    public var sanitized: NotchTool? {
        switch self {
        case .progress(let message, let title, let percent, let done):
            return .progress(message: String(message.prefix(300)), title: title.map { String($0.prefix(80)) },
                             percent: percent.flatMap { $0.isFinite ? min(max($0, 0), 100) : nil }, done: done)
        case .ask(let question, let options, let detail, let timeout):
            let kept = options.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)) }.filter { !$0.isEmpty }
            guard !question.isEmpty, (2...Self.maxOptions).contains(kept.count), kept.count == options.count, Set(kept).count == kept.count else { return nil }
            return .ask(question: String(question.prefix(500)), options: kept, detail: detail.map { String($0.prefix(1000)) },
                        timeoutSeconds: min(max(timeout, Self.askLimits.lowerBound), Self.askLimits.upperBound))
        case .notify(let message, let title, let level):
            return .notify(message: String(message.prefix(300)), title: title.map { String($0.prefix(80)) }, level: level)
        case .task(let title, let due, let notes):
            return .task(title: String(title.prefix(200)), due: due.map { String($0.prefix(80)) }, notes: notes.map { String($0.prefix(1000)) })
        }
    }
}

/// The Model Context Protocol, as far as Masthead's tools need it: JSON-RPC 2.0, one message per line on stdio.
public enum MCPProtocol {
    public static let serverName = "masthead"
    public static let serverVersion = "0.2.0"
    public static let fallbackVersion = "2025-06-18"
    public static let instructions = """
        Masthead shows your work in the user's Mac notch. Use notch_progress for a one-line status on long tasks, \
        notch_notify for something they should see now, notch_ask when you need them to choose between options \
        to continue (it waits for their pick), and notch_task to add a follow-up the user should do later to their task list.
        """

    /// For chats in the Claude app: the person has often switched to another app while a long answer is written, and
    /// unlike Claude Code nothing else tells the notch the chat is done, so the tools are the only signal.
    public static let chatInstructions = """
        Masthead is the user's Mac notch. The user often switches to another app while you work, so whenever a reply \
        takes real work (research, searching the web, long writing, analysis, code, an artifact or document, several \
        tool calls), call notch_notify as your last step with a one-line summary of what is ready, level "success". \
        Skip it for quick back-and-forth replies. For long multi-step work, call notch_progress with a short status as \
        you go and notch_progress with done true at the end. Use notch_ask only when you need the user to choose \
        between options to continue (they have 50 seconds), and notch_task when the user asks to be reminded of \
        something or there is a clear follow-up for them to do later.
        """

    /// The guidance sent at initialize: chat-specific for the Claude app, the general one for coding agents.
    public static func instructions(for agent: Agent) -> String {
        agent == .claudeApp ? chatInstructions : instructions
    }

    public struct ToolResult: Equatable, Sendable {
        public let text: String
        public let isError: Bool

        public init(text: String, isError: Bool) {
            self.text = text
            self.isError = isError
        }
    }

    public static let tools: [JSONValue] = [
        tool("notch_progress",
             "Show what you are working on in the user's Mac notch (Masthead): one short status line on your session, optionally with a percentage. Use it during long tasks. Returns at once.",
             properties: [
                 "message": ["type": "string", "description": "What you are doing now, in one short line."],
                 "title": ["type": "string", "description": "Optional name of the task."],
                 "percent": ["type": "number", "minimum": 0, "maximum": 100, "description": "Optional progress from 0 to 100."],
                 "done": ["type": "boolean", "description": "true when the task is finished; clears the status."],
             ], required: ["message"]),
        tool("notch_ask",
             "Ask the user a multiple-choice question in their Mac notch and wait for their pick. Use it when you need a decision to continue. Give 2 to 6 short options. Returns the option they picked, or says that no answer came in time.",
             properties: [
                 "question": ["type": "string", "description": "The question, in one or two sentences."],
                 "options": ["type": "array", "items": ["type": "string"], "minItems": 2, "maxItems": 6, "description": "2 to 6 short answers to choose from."],
                 "detail": ["type": "string", "description": "Optional context shown under the question."],
                 "timeout_seconds": ["type": "integer", "minimum": 30, "maximum": 3600, "description": "How long to wait for an answer; 600 if left out."],
             ], required: ["question", "options"]),
        tool("notch_notify",
             "Send the user a short note in their Mac notch, with a sound: for something they should know now, such as a long build finishing. Returns at once.",
             properties: [
                 "message": ["type": "string", "description": "The note, in one short line."],
                 "title": ["type": "string", "description": "Optional heading."],
                 "level": ["type": "string", "enum": ["info", "success", "warning", "error"], "description": "How it is shown; info if left out."],
             ], required: ["message"]),
        tool("notch_task",
             "Add a follow-up task to the user's task list in Masthead (their Apple Reminders list \"Masthead\"), for something the user should do later, such as reviewing a pull request or checking a deploy. Not for your own steps. Returns at once.",
             properties: [
                 "title": ["type": "string", "description": "The task, short, starting with a verb."],
                 "due": ["type": "string", "description": "Optional, in plain words: \"tomorrow 10am\", \"Friday\", \"at 5pm\". With a time, it pops up in the notch then."],
                 "notes": ["type": "string", "description": "Optional details or a link."],
             ], required: ["title"]),
    ]

    /// The reply to one incoming line, or nil when none is due (notifications, or replies to us).
    /// `call` runs a tool and may block, for notch_ask, until the person answers.
    public static func respond(to line: String, instructions: String = instructions, call: (String, JSONValue) -> ToolResult) -> String? {
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)), case .object = message else {
            return encode(id: .null, result: nil, error: (-32700, "Parse error"))
        }
        let id = message["id"]
        guard let method = message["method"]?.stringValue else { return nil }
        switch method {
        case "initialize":
            // The tools use only what every protocol version has, so agree to the client's version.
            let version = message["params"]?["protocolVersion"]?.stringValue ?? fallbackVersion
            return encode(id: id ?? .null, result: .object([
                "protocolVersion": .string(version),
                "capabilities": .object(["tools": .object(["listChanged": .bool(false)])]),
                "serverInfo": .object(["name": .string(serverName), "version": .string(serverVersion)]),
                "instructions": .string(instructions),
            ]), error: nil)
        case "ping":
            return id.map { encode(id: $0, result: .object([:]), error: nil) }
        case "tools/list":
            return id.map { encode(id: $0, result: .object(["tools": .array(tools)]), error: nil) }
        case "tools/call":
            guard let id else { return nil }
            let name = message["params"]?["name"]?.stringValue ?? ""
            let arguments = message["params"]?["arguments"] ?? .object([:])
            let result = call(name, arguments)
            return encode(id: id, result: .object([
                "content": .array([.object(["type": .string("text"), "text": .string(result.text)])]),
                "isError": .bool(result.isError),
            ]), error: nil)
        default:
            // Notifications such as notifications/initialized need no reply.
            return id.map { encode(id: $0, result: nil, error: (-32601, "Method not found: \(method)")) }
        }
    }

    private struct Response: Encodable {
        let jsonrpc = "2.0"
        let id: JSONValue
        let result: JSONValue?
        let error: ErrorBody?
    }

    private struct ErrorBody: Encodable {
        let code: Int
        let message: String
    }

    private static func encode(id: JSONValue, result: JSONValue?, error: (Int, String)?) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let response = Response(id: id, result: result, error: error.map { ErrorBody(code: $0.0, message: $0.1) })
        return (try? encoder.encode(response)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    private static func tool(_ name: String, _ description: String, properties: [String: [String: Any]], required: [String]) -> JSONValue {
        .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": .object([
                "type": .string("object"),
                "properties": .object(properties.mapValues { .object($0.mapValues(jsonValue)) }),
                "required": .array(required.map(JSONValue.string)),
            ]),
        ])
    }

    private static func jsonValue(_ value: Any) -> JSONValue {
        switch value {
        case let text as String: return .string(text)
        case let number as Int: return .number(Double(number))
        case let number as Double: return .number(number)
        case let flag as Bool: return .bool(flag)
        case let list as [String]: return .array(list.map(JSONValue.string))
        case let object as [String: Any]: return .object(object.mapValues(jsonValue))
        default: return .null
        }
    }
}
