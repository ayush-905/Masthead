import Foundation

/// Masthead's MCP tools in the Claude desktop app's own chats (not Claude Code): one entry under "mcpServers" in
/// claude_desktop_config.json. The app reads the file when it starts, so it needs a restart to pick up a change.
public enum ClaudeAppSettings {
    /// The name of our entry under "mcpServers"; the chat's tool list shows it as "masthead".
    public static let serverName = "masthead"

    /// The Claude app's config file. MASTHEAD_CLAUDE_APP_CONFIG points elsewhere, for tests.
    public static var configPath: String {
        if let path = TestHooks.environment["MASTHEAD_CLAUDE_APP_CONFIG"], !path.isEmpty { return path }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json").path
    }

    /// The app times a tool call out after about a minute, so a question from a chat waits less than that.
    public static let askLimitSeconds = 50

    static func entry(hookPath: String) -> OrderedJSON {
        .object([
            .init("command", .string(hookPath)),
            .init("args", .array([.string("mcp"), .string("--agent"), .string(Agent.claudeApp.rawValue)])),
        ])
    }

    /// The config with our server added or brought up to date; every other key and server stays as it was.
    public static func install(_ config: OrderedJSON, hookPath: String) -> OrderedJSON {
        guard config.isObject else { return config }
        var servers = config["mcpServers"].flatMap { $0.isObject ? $0 : nil } ?? .emptyObject
        if hasOldEntry(servers) { servers.set(LegacyName.serverName, nil) }
        servers.set(serverName, entry(hookPath: hookPath))
        var result = config
        result.set("mcpServers", servers)
        return result
    }

    /// The config without our server. An "mcpServers" left empty goes too, as if it had never been added.
    public static func uninstall(_ config: OrderedJSON) -> OrderedJSON {
        guard var servers = config["mcpServers"], servers.isObject, servers[serverName] != nil || hasOldEntry(servers) else { return config }
        servers.set(serverName, nil)
        if hasOldEntry(servers) { servers.set(LegacyName.serverName, nil) }
        var result = config
        result.set("mcpServers", servers.members.isEmpty ? nil : servers)
        return result
    }

    /// True when the entry written while the app was called Crowsnest is there. It counts as ours only when it
    /// starts notch-hook: another tool may use the same name.
    static func hasOldEntry(_ servers: OrderedJSON) -> Bool {
        servers[LegacyName.serverName]?["command"]?.stringValue?.contains(ClaudeSettings.marker) == true
    }

    /// What stands between the app's chats and the tools: nothing, a missing entry, or one pointing somewhere else.
    public static func check(_ config: OrderedJSON, hookPath: String, isExecutable: (String) -> Bool) -> [ClaudeSettings.Problem] {
        guard let ours = config["mcpServers"]?[serverName] else {
            return [ClaudeSettings.Problem(message: "Masthead's tools are not in the Claude app's config.", breaksApprovals: false)]
        }
        var problems: [ClaudeSettings.Problem] = []
        let command = ours["command"]?.stringValue
        if command != hookPath {
            problems.append(ClaudeSettings.Problem(message: "The Claude app's entry points at another copy of Masthead (\(command ?? "no command")).", breaksApprovals: false))
        } else if !isExecutable(hookPath) {
            problems.append(ClaudeSettings.Problem(message: "notch-hook isn't executable at \(hookPath).", breaksApprovals: false))
        }
        let args = ours["args"]?.arrayValue?.compactMap(\.stringValue) ?? []
        if args != ["mcp", "--agent", Agent.claudeApp.rawValue] {
            problems.append(ClaudeSettings.Problem(message: "The Claude app's entry starts notch-hook the old way; install again to update it.", breaksApprovals: false))
        }
        return problems
    }
}
