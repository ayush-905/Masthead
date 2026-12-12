import Foundation

/// Any Claude Code or Codex hook payload Masthead follows besides PermissionRequest. The two agents use the same
/// field names. Every field but the session id and event name is optional: each event sends a different set.
public struct ClaudeHookEvent: Decodable, Sendable {
    public let sessionId: String
    public let hookEventName: String
    public let cwd: String?
    public let transcriptPath: String?
    public let permissionMode: String?
    /// SessionStart: startup, resume, clear, compact or fork.
    public let source: String?
    /// SessionEnd: clear, resume, logout, prompt_input_exit or other.
    public let reason: String?
    /// UserPromptSubmit.
    public let prompt: String?
    /// Notification: permission_prompt, idle_prompt, agent_needs_input and others.
    public let notificationType: String?
    public let message: String?
    public let title: String?
    /// Stop and StopFailure.
    public let lastAssistantMessage: String?
    /// StopFailure and PostToolUseFailure. Text in the docs; kept loose in case it arrives as an object.
    public let error: JSONValue?
    public let toolName: String?
    public let toolInput: JSONValue?
    /// Codex PostToolUse: what the tool returned, including how a command exited.
    public let toolResponse: JSONValue?
    public let isInterrupt: Bool?
    public let sessionTitle: String?

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case hookEventName = "hook_event_name"
        case cwd
        case transcriptPath = "transcript_path"
        case permissionMode = "permission_mode"
        case source
        case reason
        case prompt
        case notificationType = "notification_type"
        case message
        case title
        case lastAssistantMessage = "last_assistant_message"
        case error
        case toolName = "tool_name"
        case toolInput = "tool_input"
        case toolResponse = "tool_response"
        case isInterrupt = "is_interrupt"
        case sessionTitle = "session_title"
    }

    public static func decode(_ text: String) throws -> ClaudeHookEvent {
        try JSONDecoder().decode(ClaudeHookEvent.self, from: Data(text.utf8))
    }

    public var projectName: String {
        guard let cwd, !cwd.isEmpty else { return "unknown project" }
        return URL(fileURLWithPath: cwd).lastPathComponent
    }

    public var errorText: String? {
        guard let error else { return nil }
        if let text = error.stringValue { return text }
        if let text = error["message"]?.stringValue { return text }
        return error.compactText
    }
}

/// Claude Code's `permission_suggestions`: the rules "Always allow" saves, in Claude Code's own words.
public enum PermissionSuggestions {
    /// The part of Claude Code's suggestions that "Always" may save: rules that allow one named kind of tool use,
    /// such as Bash(git push:*). Left out, because they reach far beyond the request on the card: mode switches
    /// (acceptEdits stops all file-edit prompts for the session), folder access, rule removals or replacements,
    /// and blanket rules such as all of Bash or all of Edit.
    public static func alwaysAllowRules(_ suggestions: [JSONValue]) -> [JSONValue] {
        suggestions.filter { entry in
            guard entry["type"]?.stringValue == "addRules", entry["behavior"]?.stringValue == "allow",
                  case .array(let rules)? = entry["rules"], !rules.isEmpty else { return false }
            return rules.allSatisfy(isNarrowRule)
        }
    }

    /// A rule with a real pattern, or one MCP tool by full name (mcp__server__tool, not the whole server).
    /// "Bash" alone, or "Bash(*)", allows every command.
    static func isNarrowRule(_ rule: JSONValue) -> Bool {
        guard let tool = rule["toolName"]?.stringValue, !tool.isEmpty else { return false }
        let pattern = (rule["ruleContent"]?.stringValue ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "*: "))
        return !pattern.isEmpty || (tool.hasPrefix("mcp__") && tool.components(separatedBy: "__").count >= 3)
    }

    /// What "Always" will do, for the card, e.g. "allow Bash(git push:*) in this project (just you)".
    public static func describe(_ suggestions: [JSONValue]) -> String? {
        let parts = suggestions.compactMap(describeOne)
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    static func describeOne(_ entry: JSONValue) -> String? {
        let place = destinationText(entry["destination"]?.stringValue)
        switch entry["type"]?.stringValue {
        case "addRules", "replaceRules":
            guard case .array(let rules)? = entry["rules"] else { return nil }
            let names = rules.compactMap { rule -> String? in
                guard let tool = rule["toolName"]?.stringValue else { return nil }
                if let content = rule["ruleContent"]?.stringValue, !content.isEmpty { return "\(tool)(\(content))" }
                return tool
            }
            guard !names.isEmpty else { return nil }
            let verb: String
            switch entry["behavior"]?.stringValue {
            case "deny": verb = "deny"
            case "ask": verb = "ask before"
            default: verb = "allow"
            }
            return "\(verb) " + names.joined(separator: ", ") + place
        case "setMode":
            return entry["mode"]?.stringValue.map { "switch to \($0) mode" + place }
        case "addDirectories":
            guard case .array(let folders)? = entry["directories"] else { return nil }
            let paths = folders.compactMap(\.stringValue)
            return paths.isEmpty ? nil : "allow access to " + paths.joined(separator: ", ") + place
        default:
            return nil
        }
    }

    static func destinationText(_ destination: String?) -> String {
        switch destination {
        case "session": return " for this session"
        case "localSettings": return " in this project (just you)"
        case "projectSettings": return " in this project (shared)"
        case "userSettings": return " in every project"
        default: return ""
        }
    }
}
