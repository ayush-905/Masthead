import Foundation

/// Adds, checks and removes Masthead's hooks and status line in a Claude Code settings file.
/// Everything else in the file is left as it was, keys in their original order.
public enum ClaudeSettings {
    public struct HookSpec: Equatable, Sendable {
        public let event: String
        public let subcommand: String
        public let timeout: Int
        /// Tool events take a matcher; "*" means every tool.
        public let matcher: String?
    }

    /// The events Masthead listens to. Only PermissionRequest waits for an answer; the rest return at once.
    public static let hooks: [HookSpec] = [
        HookSpec(event: "PermissionRequest", subcommand: "claude-permission", timeout: 600, matcher: "*"),
        HookSpec(event: "SessionStart", subcommand: "claude-event", timeout: 5, matcher: nil),
        HookSpec(event: "SessionEnd", subcommand: "claude-event", timeout: 5, matcher: nil),
        HookSpec(event: "UserPromptSubmit", subcommand: "claude-event", timeout: 5, matcher: nil),
        HookSpec(event: "Notification", subcommand: "claude-event", timeout: 5, matcher: nil),
        HookSpec(event: "Stop", subcommand: "claude-event", timeout: 5, matcher: nil),
        HookSpec(event: "StopFailure", subcommand: "claude-event", timeout: 5, matcher: nil),
        HookSpec(event: "PostToolUseFailure", subcommand: "claude-event", timeout: 5, matcher: "*"),
    ]

    /// The helper's name: a command that holds it is one of ours.
    public static let marker = "notch-hook"
    static let thenFlag = "--then-b64"

    public static var userSettingsPath: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json").path
    }

    public static func command(hookPath: String, subcommand: String) -> String {
        "\(quoted(hookPath)) \(subcommand)"
    }

    /// The path in double quotes for the shell that runs the hook, with the four characters that still mean
    /// something inside them escaped. An app kept in a folder with a $, a backtick or a quote in its name then
    /// can't change what the command does.
    public static func quoted(_ path: String) -> String {
        var result = "\""
        for character in path {
            if "\\\"$`".contains(character) { result.append("\\") }
            result.append(character)
        }
        return result + "\""
    }

    static func isOurs(_ command: String) -> Bool {
        command.contains(marker)
    }

    /// The helper path inside a command we wrote: the text between the first pair of quotes, escapes taken off.
    static func helperPath(inCommand command: String) -> String? {
        guard command.hasPrefix("\"") else { return nil }
        var path = ""
        var escaped = false
        for character in command.dropFirst() {
            if escaped {
                path.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "\"" {
                return path
            } else {
                path.append(character)
            }
        }
        return nil
    }

    // MARK: Install and remove

    public static func install(_ settings: OrderedJSON, hookPath: String) -> OrderedJSON {
        var result = installHooks(settings, specs: hooks, hookPath: hookPath)
        result.set("statusLine", installedStatusLine(current: result["statusLine"], hookPath: hookPath))
        return result
    }

    /// Adds one handler per spec, replacing any of ours already there; everything else stays as it was.
    /// Shared with Codex, whose hooks.json has the same shape.
    static func installHooks(_ settings: OrderedJSON, specs: [HookSpec], hookPath: String) -> OrderedJSON {
        var result = settings.isObject ? settings : .emptyObject
        var hooks = result["hooks"].flatMap { $0.isObject ? $0 : nil } ?? .emptyObject
        for spec in specs {
            var groups = removingOurs(from: hooks[spec.event]?.arrayValue ?? [])
            var group: [OrderedJSON.Member] = []
            if let matcher = spec.matcher {
                group.append(.init("matcher", .string(matcher)))
            }
            group.append(.init("hooks", .array([.object([
                .init("type", .string("command")),
                .init("command", .string(command(hookPath: hookPath, subcommand: spec.subcommand))),
                .init("timeout", .number(String(spec.timeout))),
            ])])))
            groups.append(.object(group))
            hooks.set(spec.event, .array(groups))
        }
        result.set("hooks", hooks)
        return result
    }

    public static func uninstall(_ settings: OrderedJSON) -> OrderedJSON {
        guard settings.isObject else { return settings }
        var result = uninstallHooks(settings)
        if let line = result["statusLine"], let command = line["command"]?.stringValue, isOurs(command) {
            if let previous = previousStatusCommand(command) {
                var restored = line
                restored.set("command", .string(previous))
                result.set("statusLine", restored)
            } else {
                result.set("statusLine", nil)
            }
        }
        return result
    }

    /// Removes every handler of ours from every event; an event or "hooks" left empty goes too.
    static func uninstallHooks(_ settings: OrderedJSON) -> OrderedJSON {
        guard settings.isObject else { return settings }
        var result = settings
        if var hooks = result["hooks"], hooks.isObject {
            for member in hooks.members {
                guard let groups = member.value.arrayValue else { continue }
                let kept = removingOurs(from: groups)
                if kept.count != groups.count || kept != groups {
                    hooks.set(member.key, kept.isEmpty ? nil : .array(kept))
                }
            }
            result.set("hooks", hooks.members.isEmpty ? nil : hooks)
        }
        return result
    }

    /// Drops our handlers from a list of hook groups; a group left empty goes too.
    static func removingOurs(from groups: [OrderedJSON]) -> [OrderedJSON] {
        groups.compactMap { group in
            guard let handlers = group["hooks"]?.arrayValue else { return group }
            let kept = handlers.filter { !isOurs($0["command"]?.stringValue ?? "") }
            if kept.isEmpty { return nil }
            if kept.count == handlers.count { return group }
            var copy = group
            copy.set("hooks", .array(kept))
            return copy
        }
    }

    // MARK: Status line

    /// Ours, wrapping any status line the person already had: it still runs and its output still shows.
    static func installedStatusLine(current: OrderedJSON?, hookPath: String) -> OrderedJSON {
        let ours = command(hookPath: hookPath, subcommand: "statusline")
        guard let current, current.isObject, let existing = current["command"]?.stringValue, !existing.isEmpty else {
            return .object([.init("type", .string("command")), .init("command", .string(ours))])
        }
        let wrapped = isOurs(existing) ? previousStatusCommand(existing) : existing
        var line = current
        line.set("command", .string(wrapped.map { ours + " \(thenFlag) " + Data($0.utf8).base64EncodedString() } ?? ours))
        return line
    }

    /// The status line command ours wraps, if any.
    public static func previousStatusCommand(_ command: String) -> String? {
        guard let range = command.range(of: thenFlag + " ") else { return nil }
        let encoded = command[range.upperBound...].trimmingCharacters(in: .whitespaces)
        guard let data = Data(base64Encoded: encoded) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: Check

    public struct Problem: Equatable, Sendable {
        public let message: String
        /// False for things that only limit a feature, such as no usage numbers.
        public let breaksApprovals: Bool

        public init(message: String, breaksApprovals: Bool) {
            self.message = message
            self.breaksApprovals = breaksApprovals
        }
    }

    public static func check(_ settings: OrderedJSON, hookPath: String, isExecutable: (String) -> Bool) -> [Problem] {
        var problems: [Problem] = []
        if settings["disableAllHooks"]?.boolValue == true {
            problems.append(Problem(message: "All hooks are turned off: disableAllHooks is true.", breaksApprovals: true))
        }
        problems += checkHooks(settings, specs: hooks, hookPath: hookPath, isExecutable: isExecutable)
        let statusCommand = settings["statusLine"]?["command"]?.stringValue ?? ""
        if !isOurs(statusCommand) {
            problems.append(Problem(message: "The status line hook is missing, so usage limits can't be shown.", breaksApprovals: false))
        } else if let path = helperPath(inCommand: statusCommand), !isExecutable(path) {
            problems.append(Problem(message: "The status line points to a missing file: \(path)", breaksApprovals: false))
        }
        return problems
    }

    /// Missing, doubled or broken handlers for each spec. Shared with Codex.
    static func checkHooks(_ settings: OrderedJSON, specs: [HookSpec], hookPath: String, isExecutable: (String) -> Bool) -> [Problem] {
        var problems: [Problem] = []
        let hooks = settings["hooks"] ?? .emptyObject
        for spec in specs {
            let commands = (hooks[spec.event]?.arrayValue ?? [])
                .flatMap { $0["hooks"]?.arrayValue ?? [] }
                .compactMap { $0["command"]?.stringValue }
                .filter(isOurs)
            let essential = spec.event == "PermissionRequest"
            if commands.isEmpty {
                problems.append(Problem(message: "\(spec.event) hook is missing.", breaksApprovals: essential))
                continue
            }
            if commands.count > 1 {
                problems.append(Problem(message: "\(spec.event) hook is installed \(commands.count) times.", breaksApprovals: false))
            }
            for command in commands {
                guard let path = helperPath(inCommand: command) else {
                    problems.append(Problem(message: "\(spec.event) hook command is not in the expected form.", breaksApprovals: essential))
                    continue
                }
                if !isExecutable(path) {
                    problems.append(Problem(message: "\(spec.event) hook points to a missing file: \(path)", breaksApprovals: essential))
                } else if path != hookPath {
                    problems.append(Problem(message: "\(spec.event) hook points to another copy of Masthead: \(path)", breaksApprovals: false))
                }
            }
        }
        return problems
    }

    // MARK: Files

    public struct Edit: Equatable, Sendable {
        public let before: String
        public let after: String
        public var changed: Bool { before != after }
        public var diff: [DiffLine] { LineDiff.diff(old: before, new: after) }
    }

    /// Works out the new file text. A missing file counts as `{}`. Throws if the file is not valid JSON,
    /// so a broken file is never overwritten.
    public static func edit(fileText: String?, _ transform: (OrderedJSON) -> OrderedJSON) throws -> Edit {
        let before = fileText ?? ""
        let parsed = before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .emptyObject : try OrderedJSON.parse(before)
        let indent = fileText == nil ? 2 : OrderedJSON.detectIndent(before)
        let transformed = transform(parsed)
        if transformed == parsed { return Edit(before: before, after: before) }
        let trailingNewline = fileText == nil || before.hasSuffix("\n")
        return Edit(before: before, after: transformed.serialized(indent: indent) + (trailingNewline ? "\n" : ""))
    }
}
