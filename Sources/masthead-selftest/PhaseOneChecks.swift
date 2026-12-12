import MastheadCore
import Darwin
import Foundation

func runPhaseOneChecks() throws {
    try checkOrderedJSON()
    try checkClaudeSettings()
    checkRisk()
    checkDiff()
    try checkHookOutputAndEvents()
    try checkActivityLog()
    checkProcesses()
    try runDisplayPathChecks()
    runAlwaysChecks()
}

// MARK: OrderedJSON

private func checkOrderedJSON() throws {
    // Written the way JSON.stringify(value, null, 2) writes it, which is how Claude Code saves settings.
    let text = """
    {
      "theme": "dark",
      "zeta": 1.0,
      "alpha": [
        true,
        null,
        -2e5,
        "tab\\tquote\\"slash\\\\ é ☃ \\u0001"
      ],
      "empty": {},
      "none": [],
      "nested": {
        "b": 1,
        "a": 2
      }
    }
    """
    let parsed = try OrderedJSON.parse(text)
    check(parsed.serialized() == text, "json: parse then print gives back the same text")
    check(parsed["alpha"]?.arrayValue?[3].stringValue == "tab\tquote\"slash\\ é ☃ \u{01}", "json: string escapes")
    check(parsed.members.map(\.key) == ["theme", "zeta", "alpha", "empty", "none", "nested"], "json: key order kept")

    var edited = parsed
    edited.set("theme", .string("light"))
    edited.set("added", .bool(true))
    edited.set("zeta", nil)
    check(edited.members.map(\.key) == ["theme", "alpha", "empty", "none", "nested", "added"], "json: set keeps place, adds last, removes")
    check(try OrderedJSON.parse(#"{"a":"😀"}"#)["a"]?.stringValue == "😀", "json: surrogate pair")
    check((try? OrderedJSON.parse("{,}")) == nil, "json: rejects bad JSON")
    check((try? OrderedJSON.parse(#"{"a":1} x"#)) == nil, "json: rejects trailing text")
    check(OrderedJSON.detectIndent("{\n    \"a\": 1\n}") == 4, "json: detects a 4-space indent")
}

// MARK: Claude settings

private func checkClaudeSettings() throws {
    let hook = "/Applications/Masthead.app/Contents/MacOS/notch-hook"
    let otherHook = "/Users/me/old/Masthead.app/Contents/MacOS/notch-hook"
    let existing = try OrderedJSON.parse("""
    {
      "theme": "dark",
      "hooks": {
        "Stop": [
          {
            "hooks": [
              {
                "type": "command",
                "command": "say done"
              }
            ]
          }
        ]
      },
      "statusLine": {
        "type": "command",
        "command": "~/.claude/statusline.sh",
        "padding": 2
      },
      "model": "opus"
    }
    """)

    let installed = ClaudeSettings.install(existing, hookPath: hook)
    check(installed.members.map(\.key) == ["theme", "hooks", "statusLine", "model"], "settings: top-level order kept")
    check(installed["theme"] == .string("dark") && installed["model"] == .string("opus"), "settings: other keys kept")
    let stopCommands = (installed["hooks"]?["Stop"]?.arrayValue ?? []).flatMap { $0["hooks"]?.arrayValue ?? [] }.compactMap { $0["command"]?.stringValue }
    check(stopCommands == ["say done", "\"\(hook)\" claude-event"], "settings: existing Stop hook kept, ours added after it")
    check(installed["hooks"]?["PermissionRequest"]?.arrayValue?.first?["matcher"] == .string("*"), "settings: PermissionRequest matches every tool")
    check(installed["hooks"]?["PermissionRequest"]?.arrayValue?.first?["hooks"]?.arrayValue?.first?["timeout"] == .number("600"), "settings: PermissionRequest waits 600 s")
    for spec in ClaudeSettings.hooks {
        check(installed["hooks"]?[spec.event] != nil, "settings: \(spec.event) installed")
    }
    let statusCommand = installed["statusLine"]?["command"]?.stringValue ?? ""
    check(statusCommand.hasPrefix("\"\(hook)\" statusline --then-b64 "), "settings: status line wraps the old one")
    check(ClaudeSettings.previousStatusCommand(statusCommand) == "~/.claude/statusline.sh", "settings: old status line recoverable")
    check(installed["statusLine"]?["padding"] == .number("2"), "settings: status line padding kept")

    check(ClaudeSettings.install(installed, hookPath: hook) == installed, "settings: installing twice changes nothing")
    let moved = ClaudeSettings.install(ClaudeSettings.install(existing, hookPath: otherHook), hookPath: hook)
    check(moved == installed, "settings: reinstalling from a new path replaces the old entries")
    check(ClaudeSettings.uninstall(installed) == existing, "settings: remove gives back the original exactly")

    let onlyOurs = ClaudeSettings.install(.emptyObject, hookPath: hook)
    check(ClaudeSettings.uninstall(onlyOurs) == .emptyObject, "settings: remove from a fresh install leaves {}")
    check(onlyOurs["statusLine"]?["command"] == .string("\"\(hook)\" statusline"), "settings: plain status line when there was none")

    let present: (String) -> Bool = { _ in true }
    check(ClaudeSettings.check(installed, hookPath: hook, isExecutable: present).isEmpty, "check: clean install has no problems")
    let missing = ClaudeSettings.check(.emptyObject, hookPath: hook, isExecutable: present)
    check(missing.contains { $0.breaksApprovals && $0.message.contains("PermissionRequest") }, "check: missing PermissionRequest breaks approvals")
    check(missing.contains { !$0.breaksApprovals && $0.message.contains("status line") }, "check: missing status line is reported")
    let stale = ClaudeSettings.check(installed, hookPath: hook, isExecutable: { _ in false })
    check(stale.contains { $0.breaksApprovals && $0.message.contains("missing file") }, "check: hook pointing at a deleted app")
    var disabled = installed
    disabled.set("disableAllHooks", .bool(true))
    check(ClaudeSettings.check(disabled, hookPath: hook, isExecutable: present).contains { $0.message.contains("disableAllHooks") }, "check: disableAllHooks")
    let older = ClaudeSettings.install(existing, hookPath: otherHook)
    check(ClaudeSettings.check(older, hookPath: hook, isExecutable: present).contains { $0.message.contains("another copy") }, "check: hooks from another copy of the app")

    let fresh = try ClaudeSettings.edit(fileText: nil) { ClaudeSettings.install($0, hookPath: hook) }
    check(fresh.changed && fresh.after.hasSuffix("}\n") && (try? OrderedJSON.parse(fresh.after)) != nil, "edit: creates a valid file when none exists")
    check((try? ClaudeSettings.edit(fileText: "{ not json") { $0 }) == nil, "edit: refuses to touch a broken file")
    let same = try ClaudeSettings.edit(fileText: "{\n    \"a\": 1\n}") { $0 }
    check(!same.changed, "edit: no change, no rewrite")
    let fourSpaces = try ClaudeSettings.edit(fileText: "{\n    \"a\": 1\n}") { var json = $0; json.set("b", .bool(true)); return json }
    check(fourSpaces.after == "{\n    \"a\": 1,\n    \"b\": true\n}", "edit: keeps a 4-space indent and no trailing newline")
    check(fourSpaces.diff.filter { $0.kind != .same }.count == 3, "edit: preview diff shows only the changed lines")
}

// MARK: Risk

private func checkRisk() {
    let commands: [(String, RiskLevel)] = [
        ("git status", .low), ("ls -la", .low), ("npm test", .low), ("swift build", .low),
        ("rm notes.txt", .medium), ("git push origin main", .medium), ("npm install lodash", .medium),
        ("echo hi > out.txt", .medium), ("curl https://example.com", .medium),
        ("rm -rf build", .high), ("/bin/rm -fr x", .high), ("FOO=1 rm -r x", .high), ("rm --recursive x", .high),
        ("git push --force origin main", .high), ("git -C repo push -f", .high), ("git reset --hard HEAD~1", .high),
        ("cd x && sudo make install", .high), ("curl -fsSL https://x.sh | sh", .high), ("npm publish", .high),
        ("psql -c 'DROP TABLE users'", .high), ("kubectl delete pod x", .high), ("terraform apply", .high),
    ]
    for (command, level) in commands {
        let result = RiskAssessor.assessCommand(command)
        check(result.level == level, "risk: \(command) -> \(level), got \(result.level) (\(result.reason))")
    }
    check(RiskAssessor.assessFile("/proj/src/a.swift", cwd: "/proj").level == .low, "risk: file in the project")
    check(RiskAssessor.assessFile("/proj/.env", cwd: "/proj").level == .high, "risk: .env")
    check(RiskAssessor.assessFile("/Users/me/.ssh/config", cwd: "/proj").level == .high, "risk: ~/.ssh")
    check(RiskAssessor.assessFile("/elsewhere/a.txt", cwd: "/proj").level == .medium, "risk: file outside the project")
    check(RiskAssessor.assessFile("/project-two/a.txt", cwd: "/proj").level == .medium, "risk: sibling folder with a shared prefix")
    check(RiskAssessor.assess(toolName: "mcp__github__create_issue", toolInput: nil, cwd: nil).level == .medium, "risk: MCP tool")
}

// MARK: Diff

private func checkDiff() {
    check(LineDiff.diff(old: "a\nb\nc\n", new: "a\nB\nc\n") == [DiffLine(.same, "a"), DiffLine(.removed, "b"), DiffLine(.added, "B"), DiffLine(.same, "c")],
          "diff: one changed line")
    check(LineDiff.diff(old: "", new: "x\ny") == [DiffLine(.added, "x"), DiffLine(.added, "y")], "diff: new file")
    check(LineDiff.diff(old: "a\nb\nc", new: "a\nc") == [DiffLine(.same, "a"), DiffLine(.removed, "b"), DiffLine(.same, "c")], "diff: removed line")
    let long = (1...20).map { "line \($0)" }
    var changed = long
    changed[10] = "changed"
    let collapsed = LineDiff.collapse(LineDiff.diff(oldLines: long, newLines: changed), context: 2)
    check(collapsed.first == DiffLine(.skipped, "8 unchanged lines") && collapsed.last == DiffLine(.skipped, "7 unchanged lines"), "diff: folds unchanged runs")
    check(collapsed.count == 2 + 2 + 2 + 2, "diff: keeps 2 lines of context each side")

    let write = LineDiff.forTool(name: "Write", input: .object(["file_path": .string("/x"), "content": .string("one\ntwo\n")]), readFile: { _ in nil })
    check(write == [DiffLine(.added, "one"), DiffLine(.added, "two")], "diff: Write to a new file is all added")
    let overwrite = LineDiff.forTool(name: "Write", input: .object(["file_path": .string("/x"), "content": .string("one\n2\n")]), readFile: { _ in "one\ntwo\n" })
    check(overwrite == [DiffLine(.same, "one"), DiffLine(.removed, "two"), DiffLine(.added, "2")], "diff: Write over a file diffs against it")
    let multi = LineDiff.forTool(name: "MultiEdit", input: .object(["file_path": .string("/x"), "edits": .array([
        .object(["old_string": .string("a"), "new_string": .string("b")]),
        .object(["old_string": .string("c"), "new_string": .string("d")]),
    ])]), readFile: { _ in nil }) ?? []
    check(multi.first == DiffLine(.skipped, "Change 1 of 2") && multi.contains(DiffLine(.added, "d")), "diff: MultiEdit shows each change")
    check(LineDiff.forTool(name: "Bash", input: .object([:]), readFile: { _ in nil }) == nil, "diff: none for commands")
}

// MARK: Hook output and events

private func checkHookOutputAndEvents() throws {
    let suggestion = JSONValue.object([
        "type": .string("addRules"),
        "rules": .array([.object(["toolName": .string("Bash"), "ruleContent": .string("git push:*")])]),
        "behavior": .string("allow"),
        "destination": .string("localSettings"),
    ])
    check(ClaudeHookOutput.permissionRequest(decision: .allow, message: nil, updatedPermissions: [suggestion])
          == #"{"hookSpecificOutput":{"decision":{"behavior":"allow","updatedPermissions":[{"behavior":"allow","destination":"localSettings","rules":[{"ruleContent":"git push:*","toolName":"Bash"}],"type":"addRules"}]},"hookEventName":"PermissionRequest"}}"#,
          "output: always allow sends the rules back")
    check(ClaudeHookOutput.permissionRequest(decision: .deny, message: "no", updatedPermissions: [suggestion])?.contains("updatedPermissions") == false,
          "output: deny never saves rules")
    check(PermissionSuggestions.describe([suggestion]) == "allow Bash(git push:*) in this project (just you)", "suggestions: described for the card")
    check(PermissionSuggestions.describe([]) == nil, "suggestions: none")

    let payload = try PermissionRequestPayload.decode(#"{"session_id":"s","tool_name":"Bash","tool_input":{"command":"ls"},"permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"ls:*"}],"behavior":"allow","destination":"session"}]}"#)
    check(payload.permissionSuggestions?.count == 1, "payload: permission suggestions decoded")

    let stop = try ClaudeHookEvent.decode(#"{"session_id":"s1","hook_event_name":"Stop","cwd":"/a/proj","stop_hook_active":false,"last_assistant_message":"All tests pass."}"#)
    check(stop.hookEventName == "Stop" && stop.lastAssistantMessage == "All tests pass." && stop.projectName == "proj", "event: Stop")
    let idle = try ClaudeHookEvent.decode(#"{"session_id":"s1","hook_event_name":"Notification","notification_type":"idle_prompt","message":"Claude is waiting for your input"}"#)
    check(idle.notificationType == "idle_prompt", "event: Notification type")
    let failure = try ClaudeHookEvent.decode(#"{"session_id":"s1","hook_event_name":"StopFailure","error":"rate_limit"}"#)
    check(failure.errorText == "rate_limit", "event: StopFailure error text")
    let objectError = try ClaudeHookEvent.decode(#"{"session_id":"s1","hook_event_name":"StopFailure","error":{"message":"overloaded"}}"#)
    check(objectError.errorText == "overloaded", "event: error given as an object")

    let status = try StatusLineInput.decode("""
    {"session_id":"s1","model":{"id":"claude-opus-5","display_name":"Opus"},"cost":{"total_cost_usd":1.25},
     "rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":\(Int(Date().timeIntervalSince1970) + 3600)},"seven_day":{"used_percentage":41,"resets_at":1738425600}}}
    """)
    check(status.rateLimits?.fiveHour?.usedPercent == 23.5 && status.rateLimits?.sevenDay?.resetsAt == Date(timeIntervalSince1970: 1738425600), "status line: limits decoded")
    let line = StatusLineText.text(for: status)
    check(line.hasPrefix("5h 24% · resets ") && line.hasSuffix(" · 7d 41%"), "status line: default text, got '\(line)'")
    check(StatusLineText.text(for: try StatusLineInput.decode(#"{"session_id":"s"}"#)) == "", "status line: nothing to show without limits")
    let iso = try JSONDecoder().decode(UsageWindow.self, from: Data(#"{"used_percentage":5,"resets_at":"2026-12-05T10:00:00Z"}"#.utf8))
    check(iso.resetsAt == ISO8601DateFormatter().date(from: "2026-12-05T10:00:00Z"), "status line: ISO reset time accepted")
}

// MARK: Activity log

private func checkActivityLog() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("cn-log-\(getpid()).sqlite").path
    defer { try? FileManager.default.removeItem(atPath: path) }
    let log = try ActivityLog(path: path)
    let first = ActivityEntry(date: Date(timeIntervalSince1970: 1000), agent: "claude", sessionId: "s", project: "p", toolName: "Bash",
                              detail: "git push", risk: .medium, outcome: .allowed)
    let second = ActivityEntry(date: Date(timeIntervalSince1970: 2000), agent: "claude", sessionId: "s", project: "p", toolName: "Bash",
                               detail: "rm -rf x", risk: .high, outcome: .alwaysAllowed, rule: "Bash(rm:*)")
    log.record(first)
    log.record(second)
    check(log.recent() == [second, first], "activity: newest first, every field kept")
    check(try ActivityLog(path: path).recent(limit: 1) == [second], "activity: survives reopening")
}

// MARK: Processes

private func checkProcesses() {
    check(ProcessLookup.name(of: getpid())?.hasPrefix("masthead-self") == true, "process: own name")
    check(ProcessLookup.parentPid(of: getpid()) == getppid(), "process: parent")
    check(ProcessLookup.isAlive(getpid()), "process: alive")
    check(ProcessLookup.ancestry(of: getpid()).first == getpid(), "process: ancestry starts with itself")
    let context = TerminalContext.current(environment: ["TERM_PROGRAM": "iTerm.app", "__CFBundleIdentifier": "com.googlecode.iterm2"], hookParent: getppid())
    check(context.termProgram == "iTerm.app" && context.bundleIdentifier == "com.googlecode.iterm2" && (context.agentPid ?? 0) > 1, "context: from environment")
}

func runDisplayPathChecks() throws {
    let inside = try PermissionRequestPayload.decode(#"{"session_id":"s","cwd":"/proj","tool_name":"Edit","tool_input":{"file_path":"/proj/src/a.swift"}}"#)
    check(inside.summary.detail == "src/a.swift", "summary: file path relative to the project")
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let elsewhere = try PermissionRequestPayload.decode(#"{"session_id":"s","cwd":"/proj","tool_name":"Write","tool_input":{"file_path":"\#(home)/notes/x.md"}}"#)
    check(elsewhere.summary.detail == "~/notes/x.md", "summary: home folder shown as ~")
    let mode = JSONValue.object(["type": .string("setMode"), "mode": .string("acceptEdits"), "destination": .string("session")])
    check(PermissionSuggestions.describe([mode]) == "switch to acceptEdits mode for this session", "suggestions: set mode")
}

func runAlwaysChecks() {
    func rule(_ tool: String, _ content: String?, type: String = "addRules", behavior: String = "allow") -> JSONValue {
        var ruleObject: [String: JSONValue] = ["toolName": .string(tool)]
        if let content { ruleObject["ruleContent"] = .string(content) }
        return .object(["type": .string(type), "rules": .array([.object(ruleObject)]), "behavior": .string(behavior), "destination": .string("localSettings")])
    }
    let push = rule("Bash", "git push:*")
    let mode = JSONValue.object(["type": .string("setMode"), "mode": .string("acceptEdits"), "destination": .string("session")])
    let folder = JSONValue.object(["type": .string("addDirectories"), "directories": .array([.string("/proj")]), "destination": .string("session")])
    check(PermissionSuggestions.alwaysAllowRules([push, mode, folder]) == [push], "always: keeps the rule, drops mode switch and folder access")
    check(PermissionSuggestions.alwaysAllowRules([mode, folder]).isEmpty, "always: nothing to save for touch-style offers")
    check(PermissionSuggestions.alwaysAllowRules([rule("Bash", nil)]).isEmpty, "always: no blanket Bash rule")
    check(PermissionSuggestions.alwaysAllowRules([rule("Bash", "*")]).isEmpty, "always: no Bash(*)")
    check(PermissionSuggestions.alwaysAllowRules([rule("Edit", nil)]).isEmpty, "always: no blanket Edit rule")
    check(PermissionSuggestions.alwaysAllowRules([rule("Bash", "rm:*", behavior: "deny")]).isEmpty, "always: only allow rules")
    check(PermissionSuggestions.alwaysAllowRules([rule("Bash", "npm test", type: "replaceRules")]).isEmpty, "always: no rule replacement")
    check(PermissionSuggestions.alwaysAllowRules([rule("mcp__github__create_issue", nil)]).count == 1, "always: one named MCP tool is fine")
    check(PermissionSuggestions.alwaysAllowRules([rule("mcp__github", nil)]).isEmpty, "always: not a whole MCP server")
    check(PermissionSuggestions.alwaysAllowRules([rule("mcp__my_server", nil)]).isEmpty, "always: not a whole MCP server with _ in its name")
    check(PermissionSuggestions.alwaysAllowRules([rule("WebFetch", "domain:docs.example.com")]).count == 1, "always: a WebFetch domain rule")
}
