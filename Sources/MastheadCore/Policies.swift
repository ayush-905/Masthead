import Foundation

/// When Allow (or Always) needs Touch ID or the Mac password first.
public enum TouchIDPolicy {
    /// Risky requests when switched on, and any request whose command or path contains one of the person's phrases.
    public static func requiresAuth(risk: RiskLevel, detail: String, riskyNeedsAuth: Bool, phrases: [String]) -> Bool {
        if riskyNeedsAuth && risk == .high { return true }
        let text = detail.lowercased()
        return phrases.contains { phrase in
            let trimmed = phrase.trimmingCharacters(in: .whitespaces).lowercased()
            return !trimmed.isEmpty && text.contains(trimmed)
        }
    }
}

/// Spots an agent that keeps hitting the same failure.
public struct StuckTracker: Equatable, Sendable {
    /// The same failure this many times in a row raises the alert, once.
    public static let threshold = 3

    public private(set) var signature: String?
    public private(set) var count = 0

    public init() {}

    /// Records one failure; true exactly when this one reaches the threshold.
    public mutating func recordFailure(_ signature: String) -> Bool {
        if signature == self.signature {
            count += 1
        } else {
            self.signature = signature
            count = 1
        }
        return count == Self.threshold
    }

    /// A new prompt or a finished turn starts over.
    public mutating func reset() {
        signature = nil
        count = 0
    }

    /// The same tool with the same command or file and the same first line of error counts as the same failure.
    public static func signature(toolName: String?, toolInput: JSONValue?, error: String?) -> String {
        let target = CommandText.from(toolInput) ?? toolInput?["file_path"]?.stringValue ?? ""
        let firstError = error?.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return [toolName ?? "", String(target.prefix(200)), String(firstError.prefix(200))].joined(separator: "\u{1F}")
    }
}

/// The command text in a tool input. Claude Code sends a string; Codex may send a string or a list of words.
public enum CommandText {
    public static func from(_ input: JSONValue?) -> String? {
        guard let input else { return nil }
        for key in ["command", "cmd"] {
            switch input[key] {
            case .string(let text)?:
                return text
            case .array(let words)?:
                let parts = words.compactMap(\.stringValue)
                // ["bash", "-lc", "npm test"] is really "npm test".
                if parts.count == 3, ["bash", "sh", "zsh"].contains((parts[0] as NSString).lastPathComponent), parts[1].hasPrefix("-") {
                    return parts[2]
                }
                return parts.joined(separator: " ")
            default:
                continue
            }
        }
        return nil
    }
}

/// Codex can't save permission rules from a hook, so Masthead keeps its own "Always" list for Codex:
/// a command that starts with the same one or two words, with nothing chained after it.
public struct CodexRule: Codable, Hashable, Sendable {
    public let tool: String
    public let prefix: String

    public init(tool: String, prefix: String) {
        self.tool = tool
        self.prefix = prefix
    }

    public var label: String { "\(tool)(\(prefix) …)" }

    /// The rule "Always" would add for this request, or nil when the request is too risky or too complex for one.
    public static func offer(toolName: String, toolInput: JSONValue?) -> CodexRule? {
        guard let command = CommandText.from(toolInput)?.trimmingCharacters(in: .whitespaces), isSimple(command) else { return nil }
        let risk = RiskAssessor.assessCommand(command).level
        guard risk != .high else { return nil }
        let words = command.split(separator: " ").map(String.init)
        guard let first = words.first, canHaveRule(program: first) else { return nil }
        // A second word that is a subcommand (git push, npm test) narrows the rule; a flag or a path does not.
        let second = words.count > 1 && words[1].first.map { $0.isLetter } == true && !words[1].contains("/") ? words[1] : nil
        // git alone would cover every git command, its options included (git -c …), and python3 alone any code at
        // all (python3 -c …): these need their second word.
        if needsSubcommand.contains(first), second == nil { return nil }
        // A rule of one word covers everything that program can do, so only programs that read and list get one:
        // never rm, mv, curl and the like.
        if second == nil, risk != .low { return nil }
        return CodexRule(tool: toolName, prefix: second.map { "\(first) \($0)" } ?? first)
    }

    public func matches(toolName: String, toolInput: JSONValue?) -> Bool {
        guard toolName == tool, let command = CommandText.from(toolInput)?.trimmingCharacters(in: .whitespaces),
              Self.isSimple(command),
              // A rule saved by an earlier version for a shell or an interpreter no longer answers anything.
              let program = prefix.split(separator: " ").first, Self.canHaveRule(program: String(program)) else { return false }
        let risk = RiskAssessor.assessCommand(command).level
        // Never a risky command. A one-word rule only for what is plainly harmless, and never for a program that
        // needs its second word.
        guard risk != .high, prefix.contains(" ") || (risk == .low && !Self.needsSubcommand.contains(String(program))) else { return false }
        return command == prefix || command.hasPrefix(prefix + " ")
    }

    /// No chaining, background jobs, pipes, redirects or command substitution: "git push && rm -rf ~" and
    /// "git push & rm -rf ~" must never ride on "git push". Any `&` at all is refused, whatever it is part of.
    static func isSimple(_ command: String) -> Bool {
        !command.isEmpty && !["&", ";", "|", "`", "$(", ">", "<", "\n", "\r"].contains { command.contains($0) }
    }

    /// Programs that only start another program or change the Mac's own settings: a rule for one would allow
    /// anything. Also find, which deletes and runs commands with its options.
    static let neverRule: Set<String> = RiskAssessor.wrappers
        .union(["eval", "xargs", "find", "sudo", "doas", "su", "ssh", "watch", "source", "open", "defaults", "launchctl"])
    /// Programs whose first word alone says nothing about what they will do: tools with subcommands, and shells and
    /// interpreters, which may have a rule for one script (python3 build.py) but never for themselves (python3 -c …).
    static let needsSubcommand: Set<String> = RiskAssessor.shells.union(RiskAssessor.interpreters)
        .union(["git", "gh", "docker", "kubectl", "npm", "pnpm", "yarn", "cargo", "go", "brew", "pip", "pip3", "uv", "aws", "terraform", "helm", "make", "just"])

    /// A plain program name (no path, no quoting, no leading VAR=value) that may start a rule: not one of the
    /// never-list, and either a tool with subcommands or a program that is harmless whatever it is given. rm, mv,
    /// curl and the like never get a rule: "rm notes.txt" as a rule would also allow "rm notes.txt ~/.ssh/id_ed25519".
    static func canHaveRule(program: String) -> Bool {
        let plain = program.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }
        guard plain, program.first?.isLetter == true, !neverRule.contains(program) else { return false }
        return needsSubcommand.contains(program) || RiskAssessor.assessCommand(program).level == .low
    }
}

/// Whether a Codex tool call failed, from its PostToolUse tool_response. Codex's docs don't name the field,
/// so this looks for the usual ones and says nothing when it can't tell.
public enum ToolOutcome {
    public static func failure(in response: JSONValue?) -> String? {
        guard let response else { return nil }
        for key in ["exit_code", "exitCode", "returncode", "status_code"] {
            if case .number(let code)? = response[key], code != 0 {
                let output = response["stderr"]?.stringValue ?? response["output"]?.stringValue ?? ""
                return "exit code \(code.wholeNumber)" + (output.isEmpty ? "" : ": " + (output.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""))
            }
        }
        if case .bool(false)? = response["success"] {
            return response["error"]?.stringValue ?? response["output"]?.stringValue ?? "failed"
        }
        if let error = response["error"]?.stringValue, !error.isEmpty { return error }
        return nil
    }
}
