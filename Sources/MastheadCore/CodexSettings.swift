import Foundation

/// Adds, checks and removes Masthead's hooks in Codex's hooks.json (same shape as Claude Code's settings) and its
/// MCP server in Codex's config.toml. Codex skips new hooks until the person trusts them once in Codex's /hooks screen.
public enum CodexSettings {
    /// Codex matchers are regular expressions, so none is set: no matcher means every tool.
    /// SessionEnd may take at most 3 seconds in Codex.
    public static let hooks: [ClaudeSettings.HookSpec] = [
        .init(event: "PermissionRequest", subcommand: "codex-permission", timeout: 600, matcher: nil),
        .init(event: "SessionStart", subcommand: "codex-event", timeout: 5, matcher: nil),
        .init(event: "SessionEnd", subcommand: "codex-event", timeout: 3, matcher: nil),
        .init(event: "UserPromptSubmit", subcommand: "codex-event", timeout: 5, matcher: nil),
        .init(event: "Stop", subcommand: "codex-event", timeout: 5, matcher: nil),
        .init(event: "PostToolUse", subcommand: "codex-event", timeout: 5, matcher: nil),
    ]

    /// Long enough for notch_ask's longest wait; Codex stops a tool call after 60 seconds otherwise.
    public static let toolTimeoutSeconds = 3700

    public static var codexHome: URL {
        if let custom = ProcessInfo.processInfo.environment["CODEX_HOME"], !custom.isEmpty { return URL(fileURLWithPath: custom) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    public static var hooksPath: String { codexHome.appendingPathComponent("hooks.json").path }
    public static var configPath: String { codexHome.appendingPathComponent("config.toml").path }

    public static func install(_ settings: OrderedJSON, hookPath: String) -> OrderedJSON {
        ClaudeSettings.installHooks(settings, specs: hooks, hookPath: hookPath)
    }

    public static func uninstall(_ settings: OrderedJSON) -> OrderedJSON {
        ClaudeSettings.uninstallHooks(settings)
    }

    public static func check(_ settings: OrderedJSON, hookPath: String, isExecutable: (String) -> Bool) -> [ClaudeSettings.Problem] {
        ClaudeSettings.checkHooks(settings, specs: hooks, hookPath: hookPath, isExecutable: isExecutable)
    }

    // MARK: config.toml

    static let header = "[mcp_servers.masthead]"
    static let comment = "# Added by Masthead: lets Codex show progress, questions and notes in the notch."
    /// The same block as it was written while the app was called Crowsnest. Adding and removing take it out too.
    static let oldHeader = "[mcp_servers.\(LegacyName.serverName)]"
    static let oldComment = "# Added by \(LegacyName.appName): lets Codex show progress, questions and notes in the notch."

    /// config.toml with Masthead's MCP server block added or brought up to date; every other line stays as it was.
    public static func installMCP(_ toml: String, hookPath: String) -> String {
        let block = [
            comment,
            header,
            "command = \(quoted(hookPath))",
            "args = [\"mcp\", \"--agent\", \"codex\"]",
            "tool_timeout_sec = \(toolTimeoutSeconds)",
        ]
        var lines = removingBlock(from: lines(of: toml))
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        if !lines.isEmpty { lines.append("") }
        return (lines + block).joined(separator: "\n") + "\n"
    }

    public static func uninstallMCP(_ toml: String) -> String {
        var lines = removingBlock(from: lines(of: toml))
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    public static func hasMCP(_ toml: String) -> Bool {
        lines(of: toml).contains { $0.trimmingCharacters(in: .whitespaces) == header }
    }

    /// Drops our table, and the one written under the app's old name when it starts our helper.
    static func removingBlock(from lines: [String]) -> [String] {
        let withoutOurs = removingBlock(header: header, comment: comment, onlyWithHelper: false, from: lines)
        return removingBlock(header: oldHeader, comment: oldComment, onlyWithHelper: true, from: withoutOurs)
    }

    /// Drops one table: from its header (and its comment just above) up to the next table header. With
    /// onlyWithHelper, a table that doesn't start notch-hook is somebody else's and stays.
    static func removingBlock(header: String, comment: String, onlyWithHelper: Bool, from lines: [String]) -> [String] {
        guard let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == header }) else { return lines }
        var end = start + 1
        while end < lines.count, !lines[end].trimmingCharacters(in: .whitespaces).hasPrefix("[") { end += 1 }
        if onlyWithHelper, !lines[start..<end].contains(where: { $0.contains(ClaudeSettings.marker) }) { return lines }
        // Keep blank lines that belong before the next table.
        while end > start + 1, lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty { end -= 1 }
        var from = start
        if from > 0, lines[from - 1] == comment { from -= 1 }
        var result = Array(lines[..<from]) + Array(lines[end...])
        // Close the gap left behind.
        if from > 0, from < result.count, result[from - 1].trimmingCharacters(in: .whitespaces).isEmpty,
           result[from].trimmingCharacters(in: .whitespaces).isEmpty {
            result.remove(at: from)
        }
        return result
    }

    static func lines(of toml: String) -> [String] {
        guard !toml.isEmpty else { return [] }
        var lines = toml.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    /// A TOML basic string.
    public static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
