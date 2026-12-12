import MastheadCore
import Foundation

/// The app was called Crowsnest once. What a copy with that name left behind is carried over or replaced, and
/// nothing of anybody else's is touched.
func checkLegacyName() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent("masthead-legacy-\(UUID().uuidString)")
    defer { try? files.removeItem(at: root) }
    func write(_ text: String, _ url: URL) {
        try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
    func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
    func isThere(_ url: URL) -> Bool { (try? files.attributesOfItem(atPath: url.path)) != nil }
    func carry(_ old: URL, _ new: URL) -> [String]? { try? LegacyName.moveSupportFolder(from: old, to: new, files: files) }

    // The support folder, on a first start: the whole folder moves.
    var old = root.appendingPathComponent("first/Crowsnest"), new = root.appendingPathComponent("first/Masthead")
    write("log", old.appendingPathComponent("activity.sqlite"))
    write("notes", old.appendingPathComponent("notes.txt"))
    write("{}", old.appendingPathComponent("Backups/settings.json"))
    write("", old.appendingPathComponent("crowsnest.sock"))
    try files.createSymbolicLink(atPath: old.appendingPathComponent("notch-hook").path, withDestinationPath: "/nowhere/notch-hook")
    try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: old.path)
    check(carry(old, new) == ["Backups", "activity.sqlite", "notes.txt"], "old name: the old folder's files are carried over")
    check(read(new.appendingPathComponent("notes.txt")) == "notes" && read(new.appendingPathComponent("Backups/settings.json")) == "{}",
          "old name: with what was in them")
    check(!isThere(old), "old name: the old folder is gone")
    check(!isThere(new.appendingPathComponent("crowsnest.sock")) && !isThere(new.appendingPathComponent("notch-hook")),
          "old name: the old socket and the old link to notch-hook are dropped")
    check(((try files.attributesOfItem(atPath: new.path))[.posixPermissions] as? NSNumber)?.intValue == 0o700,
          "old name: the folder stays closed to other users")
    check(carry(old, new) == [], "old name: a second start finds nothing to carry over")

    // Both folders exist: nothing in the new one is replaced.
    old = root.appendingPathComponent("both/Crowsnest")
    new = root.appendingPathComponent("both/Masthead")
    write("old notes", old.appendingPathComponent("notes.txt"))
    write("old log", old.appendingPathComponent("activity.sqlite"))
    write("new notes", new.appendingPathComponent("notes.txt"))
    check(carry(old, new) == ["activity.sqlite"], "old name: only what the new folder lacks is moved")
    check(read(new.appendingPathComponent("notes.txt")) == "new notes" && read(old.appendingPathComponent("notes.txt")) == "old notes",
          "old name: a file the new folder has is not replaced, and the old one is kept")
    check(read(new.appendingPathComponent("activity.sqlite")) == "old log", "old name: the moved file arrived")

    // An empty new folder is no reason to split the files: the old folder takes its place, closed to others.
    old = root.appendingPathComponent("empty/Crowsnest")
    new = root.appendingPathComponent("empty/Masthead")
    write("notes", old.appendingPathComponent("notes.txt"))
    try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: old.path)
    try files.createDirectory(at: new, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    let carriedIntoEmpty = carry(old, new)
    let modeAfter = ((try? files.attributesOfItem(atPath: new.path))?[.posixPermissions] as? NSNumber)?.intValue
    check(carriedIntoEmpty == ["notes.txt"] && !isThere(old) && modeAfter == 0o700, "old name: an empty new folder makes way for the old one")

    // Nothing there, or a link in the folder's place.
    let fresh = root.appendingPathComponent("none/Masthead")
    check(carry(root.appendingPathComponent("none/Crowsnest"), fresh) == [] && !isThere(fresh), "old name: no old folder makes no new one")
    let elsewhere = root.appendingPathComponent("link/elsewhere")
    write("keep", elsewhere.appendingPathComponent("keep.txt"))
    let link = root.appendingPathComponent("link/Crowsnest")
    try files.createSymbolicLink(at: link, withDestinationURL: elsewhere)
    check(carry(link, root.appendingPathComponent("link/Masthead")) == [] && read(elsewhere.appendingPathComponent("keep.txt")) == "keep" && isThere(link),
          "old name: a link in the old folder's place is left alone")

    // Settings.
    let carried = LegacyName.settingsToCarryOver(old: ["touchIDForRisky": false, "wrapUpHour": 17], new: ["wrapUpHour": 19])
    check(carried.count == 1 && carried["touchIDForRisky"] as? Bool == false, "old name: only settings the new app doesn't have yet are copied")

    // An agent must not change the old settings quietly either: they are read once, when Masthead first starts.
    check(RiskAssessor.assessCommand("defaults write local.crowsnest.spike touchIDForRisky -bool false").level == .high,
          "old name: a command that changes the old settings is still risky")

    // Codex's config.toml.
    let hook = "/Applications/Masthead.app/Contents/MacOS/notch-hook"
    let oldToml = """
    model = "x"

    # Added by Crowsnest: lets Codex show progress, questions and notes in the notch.
    [mcp_servers.crowsnest]
    command = "/Applications/Crowsnest.app/Contents/MacOS/notch-hook"
    args = ["mcp", "--agent", "codex"]
    tool_timeout_sec = 3700

    """
    let newToml = CodexSettings.installMCP(oldToml, hookPath: hook)
    check(!newToml.lowercased().contains("crowsnest") && newToml.components(separatedBy: "[mcp_servers.masthead]").count == 2 && newToml.hasPrefix("model = \"x\"\n"),
          "old name, codex: the block written under the old name is replaced")
    check(CodexSettings.uninstallMCP(oldToml) == "model = \"x\"\n", "old name, codex: removal takes the old block out too")
    let foreignToml = "[mcp_servers.crowsnest]\ncommand = \"/usr/local/bin/crowsnest\"\n"
    check(CodexSettings.uninstallMCP(foreignToml) == foreignToml && CodexSettings.installMCP(foreignToml, hookPath: hook).contains("/usr/local/bin/crowsnest"),
          "old name, codex: another tool that uses the old name stays")

    // The Claude app's config.
    let oldConfig = try OrderedJSON.parse(#"{"mcpServers":{"other":{"command":"/bin/other"},"crowsnest":{"command":"/Applications/Crowsnest.app/Contents/MacOS/notch-hook","args":["mcp","--agent","claude-app"]}}}"#)
    let newConfig = ClaudeAppSettings.install(oldConfig, hookPath: hook)
    check(newConfig["mcpServers"]?["crowsnest"] == nil && newConfig["mcpServers"]?["masthead"]?["command"]?.stringValue == hook
          && newConfig["mcpServers"]?["other"] == oldConfig["mcpServers"]?["other"], "old name, claude app: the entry written under the old name is replaced")
    let cleared = ClaudeAppSettings.uninstall(oldConfig)
    check(cleared["mcpServers"]?["crowsnest"] == nil && cleared["mcpServers"]?["other"] != nil, "old name, claude app: removal takes the old entry out too")
    let foreignConfig = try OrderedJSON.parse(#"{"mcpServers":{"crowsnest":{"command":"/usr/local/bin/crowsnest"}}}"#)
    check(ClaudeAppSettings.uninstall(foreignConfig) == foreignConfig
          && ClaudeAppSettings.install(foreignConfig, hookPath: hook)["mcpServers"]?["crowsnest"] == foreignConfig["mcpServers"]?["crowsnest"],
          "old name, claude app: another tool that uses the old name stays")
}
