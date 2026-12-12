import MastheadCore
import Darwin
import Foundation

func runPhaseTwoChecks() throws {
    checkMCP()
    checkNotchTools()
    checkPolicies()
    checkForecast()
    try checkLedger()
    try checkCodexSettings()
    try checkClaudeAppSettings()
    checkAgendaAndMedia()
    checkDesktopLink()
    try checkClips()
    checkQuestionsAndCards()
    checkTasks()
    checkFocus()
    checkClipboard()
    checkPeekAndPullRequests()
    checkAlertLogAndRowWindow()
    checkFinishAndCollisions()
    checkPeekSteps()
    checkActivityText()
}

// MARK: Claude desktop app sessions

private func checkDesktopLink() {
    let context = TerminalContext.current(environment: ["CLAUDE_CODE_HOST_SESSION_ID": "local_f56ce907-6d2a-4f75-ae35-4799168f9ac8",
                                                        "__CFBundleIdentifier": ClaudeDesktop.bundleIdentifier], hookParent: getpid())
    check(context.hostSessionId == "local_f56ce907-6d2a-4f75-ae35-4799168f9ac8", "desktop: the hook keeps the app's session id")
    check(ClaudeDesktop.link(hostSessionId: context.hostSessionId)?.absoluteString
          == "claude://code/continue?session=local_f56ce907-6d2a-4f75-ae35-4799168f9ac8", "desktop: link to that exact session")
    check(ClaudeDesktop.link(hostSessionId: nil) == nil, "desktop: no link for terminal sessions")
    check(ClaudeDesktop.link(hostSessionId: "95741fbc-ab3b-4bec-bfc7-8d4e9cdcc893") == nil, "desktop: no link for a Claude Code session id")
    check(ClaudeDesktop.link(hostSessionId: "local_x&session=last") == nil, "desktop: no link for an id that would change the query")
    let old = try? JSONDecoder().decode(TerminalContext.self, from: Data(#"{"agentPid":42}"#.utf8))
    check(old?.agentPid == 42 && old?.hostSessionId == nil, "desktop: messages from an older hook still decode")
    try? checkDesktopSessionFiles()
}

/// A throwaway copy of the desktop app's folder: <folder>/<account>/<organization>/local_….json
private func checkDesktopSessionFiles() throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appendingPathComponent("masthead-desktop-\(UUID().uuidString)")
    defer { try? files.removeItem(at: folder) }
    let organization = folder.appendingPathComponent("account-1/org-1")
    try files.createDirectory(at: organization, withIntermediateDirectories: true)
    func write(_ id: String, _ json: String, changed: Date) throws {
        let file = organization.appendingPathComponent(id + ".json")
        try Data(json.utf8).write(to: file)
        try files.setAttributes([.modificationDate: changed], ofItemAtPath: file.path)
    }
    let now = Date()
    let ms = { (date: Date) in Int(date.timeIntervalSince1970 * 1000) }
    try write("local_aaa", #"{"sessionId":"local_aaa","title":"  NotchOne product analysis  ","lastFocusedAt":\#(ms(now.addingTimeInterval(-60))),"toolSurfaceSnapshot":{"big":[1,2,3]}}"#, changed: now.addingTimeInterval(-60))
    try write("local_bbb", #"{"sessionId":"local_bbb","cliSessionId":"cli-2","priorCliSessionIds":["cli-1"],"title":"Dummy data file","lastFocusedAt":\#(ms(now.addingTimeInterval(-5)))}"#, changed: now.addingTimeInterval(-5))
    try write("local_old", #"{"sessionId":"local_old","title":"","lastFocusedAt":\#(ms(now.addingTimeInterval(-86400)))}"#, changed: now.addingTimeInterval(-86400))

    check(ClaudeDesktop.sessionFile("local_aaa", in: folder)?.lastPathComponent == "local_aaa.json", "desktop: finds a session's file under any account")
    check(ClaudeDesktop.info(for: "local_aaa", in: folder)?.title == "NotchOne product analysis", "desktop: reads the sidebar title, trimmed")
    check(ClaudeDesktop.info(for: "local_old", in: folder)?.title == nil, "desktop: an empty title is no title")
    check(ClaudeDesktop.info(for: "local_missing", in: folder) == nil, "desktop: no file, no info")
    check(ClaudeDesktop.info(for: "local_bbb", in: folder)?.cliSessionIds == ["cli-2", "cli-1"], "desktop: current and earlier Claude Code ids")
    check(ClaudeDesktop.info(for: "local_aaa", in: folder)?.cliSessionIds == [], "desktop: no ids listed, none trusted")
    check(ClaudeDesktop.sessionFile("../account-1/org-1/local_aaa", in: folder) == nil, "desktop: ids can't reach other paths")
    let focusedA = ClaudeDesktop.info(for: "local_aaa", in: folder)?.lastFocusedAt ?? now
    check(abs(focusedA.timeIntervalSince(now.addingTimeInterval(-60))) < 0.01, "desktop: lastFocusedAt is read in milliseconds")
    check(ClaudeDesktop.sessionInView(changedSince: focusedA, in: folder) == "local_bbb", "desktop: a session looked at later is the one in view")
    let focusedB = ClaudeDesktop.info(for: "local_bbb", in: folder)?.lastFocusedAt ?? now
    check(ClaudeDesktop.sessionInView(changedSince: focusedB, in: folder) == "local_bbb", "desktop: the newest one is in view")
    check(ClaudeDesktop.sessionInView(changedSince: now.addingTimeInterval(60), in: folder) == nil, "desktop: nothing changed, nothing found")
}

// MARK: MCP protocol

private func checkMCP() {
    var calls: [(String, JSONValue)] = []
    let call: (String, JSONValue) -> MCPProtocol.ToolResult = { name, arguments in
        calls.append((name, arguments))
        return MCPProtocol.ToolResult(text: "done \(name)", isError: false)
    }
    func reply(_ line: String) -> JSONValue? {
        MCPProtocol.respond(to: line, call: call).flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
    }

    let initialize = reply(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
    check(initialize?["result"]?["protocolVersion"]?.stringValue == "2025-11-25", "mcp: agrees to the client's protocol version")
    check(initialize?["result"]?["serverInfo"]?["name"]?.stringValue == "masthead", "mcp: names itself")
    check(initialize?["result"]?["capabilities"]?["tools"] != nil, "mcp: offers tools")
    check(initialize?["id"] == .number(1) && initialize?["jsonrpc"]?.stringValue == "2.0", "mcp: answers with the request id")
    check(MCPProtocol.respond(to: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, call: call) == nil, "mcp: no reply to notifications")

    let list = reply(#"{"jsonrpc":"2.0","id":"a","method":"tools/list"}"#)
    guard case .array(let tools)? = list?["result"]?["tools"] else { return check(false, "mcp: tools/list returns tools") }
    check(tools.compactMap { $0["name"]?.stringValue } == ["notch_progress", "notch_ask", "notch_notify", "notch_task"], "mcp: the four tools")
    check(tools.allSatisfy { $0["inputSchema"]?["type"]?.stringValue == "object" }, "mcp: every tool has an object schema")
    check(list?["id"] == .string("a"), "mcp: string ids are kept")

    let result = reply(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"notch_notify","arguments":{"message":"hi"}}}"#)
    check(result?["result"]?["content"]?.compactText.contains("done notch_notify") == true, "mcp: tools/call runs the tool")
    check(result?["result"]?["isError"] == .bool(false), "mcp: success is not an error")
    check(calls.first?.1["message"]?.stringValue == "hi", "mcp: arguments reach the tool")

    check(reply(#"{"jsonrpc":"2.0","id":3,"method":"ping"}"#)?["result"] == .object([:]), "mcp: ping")
    check(reply(#"{"jsonrpc":"2.0","id":4,"method":"resources/list"}"#)?["error"]?["code"] == .number(-32601), "mcp: unknown method is an error")
    check(reply("not json")?["error"]?["code"] == .number(-32700), "mcp: parse error")
}

private func checkNotchTools() {
    func parse(_ name: String, _ json: String) -> Result<NotchTool, NotchTool.Invalid> {
        NotchTool.parse(name: name, arguments: (try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))) ?? .null)
    }
    check(parse("notch_progress", #"{"message":"Running tests","percent":140}"#) == .success(.progress(message: "Running tests", title: nil, percent: 100, done: false)),
          "tools: progress, percent capped at 100")
    check(parse("notch_progress", #"{"message":"  "}"#).isFailure, "tools: progress needs a message")
    check(parse("notch_ask", #"{"question":"Which DB?","options":["Postgres","SQLite"]}"#)
          == .success(.ask(question: "Which DB?", options: ["Postgres", "SQLite"], detail: nil, timeoutSeconds: 600)), "tools: ask with defaults")
    check(parse("notch_ask", #"{"question":"Q","options":["a","b"],"timeout_seconds":5}"#)
          == .success(.ask(question: "Q", options: ["a", "b"], detail: nil, timeoutSeconds: 30)), "tools: ask timeout raised to 30 s")
    check(parse("notch_ask", #"{"question":"Q","options":["only one"]}"#).isFailure, "tools: ask needs 2 options")
    check(parse("notch_task", #"{"title":" Review PR #12 ","due":"tomorrow 10am"}"#) == .success(.task(title: "Review PR #12", due: "tomorrow 10am", notes: nil)),
          "tools: task with a due time in plain words")
    check(parse("notch_task", #"{"due":"tomorrow"}"#).isFailure, "tools: task needs a title")
    check(parse("notch_ask", #"{"question":"Q","options":["a","b","c","d","e","f","g"]}"#).isFailure, "tools: ask allows at most 6")
    check(parse("notch_ask", #"{"question":"Q","options":["a","a"]}"#).isFailure, "tools: ask options differ")
    check(parse("notch_ask", #"{"question":"Q","options":["a",3]}"#).isFailure, "tools: ask options are text")
    check(parse("notch_notify", #"{"message":"Build done","level":"success"}"#) == .success(.notify(message: "Build done", title: nil, level: .success)), "tools: notify")
    check(parse("notch_notify", #"{"message":"x","level":"shout"}"#) == .success(.notify(message: "x", title: nil, level: .info)), "tools: unknown level is info")
    check(parse("rm_rf", "{}").isFailure, "tools: unknown tool")
}

// MARK: Policies

private func checkPolicies() {
    check(TouchIDPolicy.requiresAuth(risk: .high, detail: "rm -rf x", riskyNeedsAuth: true, phrases: []), "touch id: risky")
    check(!TouchIDPolicy.requiresAuth(risk: .high, detail: "rm -rf x", riskyNeedsAuth: false, phrases: []), "touch id: off")
    check(TouchIDPolicy.requiresAuth(risk: .low, detail: "npm run deploy:PROD", riskyNeedsAuth: true, phrases: ["prod"]), "touch id: phrase, any case")
    check(!TouchIDPolicy.requiresAuth(risk: .medium, detail: "git push", riskyNeedsAuth: true, phrases: ["", " "]), "touch id: blank phrases ignored")

    var tracker = StuckTracker()
    let same = StuckTracker.signature(toolName: "Bash", toolInput: .object(["command": .string("npm test")]), error: "1 failing\nmore")
    check(!tracker.recordFailure(same) && !tracker.recordFailure(same), "stuck: not after two")
    check(tracker.recordFailure(same), "stuck: alert on the third")
    check(!tracker.recordFailure(same), "stuck: only once")
    tracker.reset()
    let other = StuckTracker.signature(toolName: "Bash", toolInput: .object(["command": .string("npm run lint")]), error: "x")
    _ = tracker.recordFailure(same)
    _ = tracker.recordFailure(other)
    check(!tracker.recordFailure(same), "stuck: a different failure starts over")

    check(CommandText.from(.object(["command": .string("ls -la")])) == "ls -la", "command: string")
    check(CommandText.from(.object(["command": .array([.string("git"), .string("status")])])) == "git status", "command: list of words")
    check(CommandText.from(.object(["command": .array([.string("/bin/bash"), .string("-lc"), .string("npm test")])])) == "npm test", "command: bash -lc unwrapped")

    let push = CodexRule.offer(toolName: "Bash", toolInput: .object(["command": .string("git push origin main")]))
    check(push == CodexRule(tool: "Bash", prefix: "git push"), "codex rule: two-word prefix")
    check(CodexRule.offer(toolName: "Bash", toolInput: .object(["command": .string("ls -la /tmp")])) == CodexRule(tool: "Bash", prefix: "ls"), "codex rule: a flag is not a subcommand")
    check(CodexRule.offer(toolName: "Bash", toolInput: .object(["command": .string("rm -rf build")])) == nil, "codex rule: never for risky commands")
    check(CodexRule.offer(toolName: "Bash", toolInput: .object(["command": .string("git push && rm x")])) == nil, "codex rule: never for chained commands")
    if let push {
        check(push.matches(toolName: "Bash", toolInput: .object(["command": .string("git push origin feature")])), "codex rule: matches the same start")
        check(!push.matches(toolName: "Bash", toolInput: .object(["command": .string("git pushx")])), "codex rule: whole words only")
        check(!push.matches(toolName: "Bash", toolInput: .object(["command": .string("git push; rm -rf ~")])), "codex rule: no chaining")
        check(!push.matches(toolName: "Bash", toolInput: .object(["command": .string("git push --force origin main")])), "codex rule: never a risky variant")
        check(!push.matches(toolName: "apply_patch", toolInput: .object(["command": .string("git push")])), "codex rule: same tool only")
    }

    check(ToolOutcome.failure(in: .object(["exit_code": .number(1), "stderr": .string("boom\nmore")])) == "exit code 1: boom", "outcome: exit code")
    check(ToolOutcome.failure(in: .object(["exit_code": .number(0)])) == nil, "outcome: success")
    check(ToolOutcome.failure(in: .object(["success": .bool(false), "error": .string("denied")])) == "denied", "outcome: success false")
    check(ToolOutcome.failure(in: .string("plain output")) == nil, "outcome: can't tell, say nothing")
}

// MARK: Forecast

private func checkForecast() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let samples = [UsageSample(at: now.addingTimeInterval(-30 * 60), percent: 40), UsageSample(at: now, percent: 60)]
    // 20% in 30 minutes: 40% more takes an hour.
    check(LimitForecast.forecast(samples: samples, resetsAt: now.addingTimeInterval(3 * 3600), now: now) == .hitsLimit(at: now.addingTimeInterval(3600)),
          "forecast: hits the limit in an hour")
    check(LimitForecast.forecast(samples: samples, resetsAt: now.addingTimeInterval(1800), now: now) == .notBeforeReset(resetsAt: now.addingTimeInterval(1800)),
          "forecast: resets first")
    check(LimitForecast.forecast(samples: [samples[1]], resetsAt: nil, now: now) == .notEnoughData, "forecast: one reading is not enough")
    check(LimitForecast.forecast(samples: [UsageSample(at: now.addingTimeInterval(-120), percent: 40), samples[1]], resetsAt: nil, now: now) == .notEnoughData,
          "forecast: readings two minutes apart are not enough")
    check(LimitForecast.forecast(samples: [UsageSample(at: now.addingTimeInterval(-3 * 3600), percent: 1), samples[1]], resetsAt: nil, now: now) == .notEnoughData,
          "forecast: old readings are ignored")
    check(LimitForecast.forecast(samples: [UsageSample(at: now, percent: 100)], resetsAt: nil, now: now) == .alreadyAtLimit, "forecast: at the limit")
    let flat = [UsageSample(at: now.addingTimeInterval(-1800), percent: 50), UsageSample(at: now, percent: 50)]
    check(LimitForecast.forecast(samples: flat, resetsAt: nil, now: now) == .notBeforeReset(resetsAt: nil), "forecast: flat pace")
    check(LimitForecast.text(.hitsLimit(at: now))?.hasPrefix("At this pace you'll hit it around ") == true, "forecast: text")
    // 1_800_000_000 is 08:00 UTC on Friday 15 January 2027.
    let utc = TimeZone(identifier: "UTC")!
    let evening = now.addingTimeInterval(14 * 3600 + 49 * 60)
    check(StatusLineText.clock(evening, timeZone: utc, twentyFourHour: true, now: now) == "22:49", "clock: 24-hour today")
    check(StatusLineText.clock(evening, timeZone: utc, twentyFourHour: false, now: now) == "10:49 PM", "clock: 12-hour today")
    let nextDay = now.addingTimeInterval(27 * 3600 + 56 * 60)
    check(StatusLineText.clock(nextDay, timeZone: utc, twentyFourHour: true, now: now) == "Sat 11:56", "clock: 24-hour on another day")
    check(StatusLineText.clock(nextDay, timeZone: utc, twentyFourHour: false, now: now) == "Sat 11:56 AM", "clock: 12-hour on another day")
    check(ClockStyle.timePattern(twentyFourHour: true) == "HH:mm" && ClockStyle.timePattern(twentyFourHour: false) == "h:mm a", "clock: the two patterns")
    let clocks = [true, false].map { LimitForecast.text(.hitsLimit(at: now), twentyFourHour: $0) ?? "" }
    check(!clocks[0].hasSuffix("M") && (clocks[1].hasSuffix(" AM") || clocks[1].hasSuffix(" PM")), "forecast: text in both clock styles (\(clocks))")
    check(LocalDay.string(Date(timeIntervalSince1970: 1_800_000_000), timeZone: TimeZone(identifier: "Asia/Kolkata")!) == "2027-01-15", "local day: in the local zone")
}

// MARK: Ledger and wrap-up

private func checkLedger() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("cn-ledger-\(getpid()).sqlite").path
    defer { try? FileManager.default.removeItem(atPath: path) }
    let log = try ActivityLog(path: path)
    let day = "2026-12-05"
    // Session s1 started yesterday at $2, so only today's rise counts.
    log.recordCost(day: "2026-12-04", session: "s1", agent: "claude", project: "api", cost: 2.0)
    log.recordCost(day: day, session: "s1", agent: "claude", project: "api", cost: 2.5)
    log.recordCost(day: day, session: "s1", agent: "claude", project: "api", cost: 3.25)
    // Session s2 is new today: counts from zero.
    log.recordCost(day: day, session: "s2", agent: "claude", project: "api", cost: 0.75)
    log.recordFinished(day: day, session: "s1", agent: "claude", project: "api", message: "Added pagination; 12 tests pass.")
    log.recordFinished(day: day, session: "s1", agent: "claude", project: "api", message: "Added pagination; 12 tests pass.")
    log.recordFinished(day: day, session: "c1", agent: "codex", project: "web", message: "Fixed the header.")
    log.recordPullRequest(day: day, session: "s1", project: "api", number: 1189, url: "https://github.com/acme/api/pull/1189")
    log.recordPullRequest(day: day, session: "s1", project: "api", number: 1189, url: "https://github.com/acme/api/pull/1189")
    let dayStart = Date(timeIntervalSince1970: 1_000)
    log.record(ActivityEntry(date: Date(timeIntervalSince1970: 1_500), agent: "claude", sessionId: "s1", project: "api", toolName: "Bash",
                             detail: "npm test", risk: .low, outcome: .allowed))
    log.record(ActivityEntry(date: Date(timeIntervalSince1970: 1_600), agent: "claude", sessionId: "s1", project: "api", toolName: "Bash",
                             detail: "rm -rf x", risk: .high, outcome: .denied))

    let report = log.dayReport(day: day, dayStart: dayStart, dayEnd: dayStart.addingTimeInterval(86400))
    let api = report.projects.first { $0.name == "api" }
    check(abs((api?.costUsd ?? 0) - 2.0) < 0.0001, "ledger: today's cost is the rise since this morning plus new sessions (got \(api?.costUsd ?? -1))")
    check(api?.sessions == 2, "ledger: two sessions in api")
    check(api?.finished == ["Added pagination; 12 tests pass."], "ledger: repeated finish shown once")
    check(api?.pullRequests == [PullRequestRef(number: 1189, url: "https://github.com/acme/api/pull/1189")], "ledger: pull request once")
    check(api?.allowed == 1 && api?.denied == 1, "ledger: approvals counted")
    check(report.projects.first?.name == "api", "ledger: costliest project first")
    check(report.projects.contains { $0.name == "web" && $0.agents == ["codex"] }, "ledger: Codex project without cost")

    let text = WrapUp.text(report, title: "Wrap-up for Friday")
    check(text.contains("Estimated cost: $2.00") && text.contains("api (2 sessions, Claude Code, about $2.00)"), "wrap-up: totals")
    check(text.contains("• Pull request #1189 https://github.com/acme/api/pull/1189"), "wrap-up: pull request line")
    check(text.contains("web (1 session, Codex)") && text.contains("• Fixed the header."), "wrap-up: Codex work")
    check(WrapUp.text(DayReport(day: day, projects: []), title: "T") == "T\nNo agent work recorded.", "wrap-up: empty day")
}

// MARK: Codex settings

private func checkCodexSettings() throws {
    let hook = "/Applications/Masthead.app/Contents/MacOS/notch-hook"
    let existing = try OrderedJSON.parse(#"{"hooks":{"PreToolUse":[{"matcher":"^Bash$","hooks":[{"type":"command","command":"python3 policy.py"}]}]}}"#)
    let installed = CodexSettings.install(existing, hookPath: hook)
    for spec in CodexSettings.hooks { check(installed["hooks"]?[spec.event] != nil, "codex hooks: \(spec.event) installed") }
    check(installed["hooks"]?["PreToolUse"] == existing["hooks"]?["PreToolUse"], "codex hooks: other hooks kept")
    check(installed["hooks"]?["PermissionRequest"]?.arrayValue?.first?["matcher"] == nil, "codex hooks: no regex matcher, so every tool")
    check(installed["hooks"]?["SessionEnd"]?.arrayValue?.first?["hooks"]?.arrayValue?.first?["timeout"] == .number("3"), "codex hooks: SessionEnd within 3 s")
    check(installed["statusLine"] == nil, "codex hooks: no status line")
    check(CodexSettings.install(installed, hookPath: hook) == installed, "codex hooks: installing twice changes nothing")
    check(CodexSettings.uninstall(installed) == existing, "codex hooks: removal gives back the original")
    check(CodexSettings.check(installed, hookPath: hook, isExecutable: { _ in true }).isEmpty, "codex hooks: check passes")
    check(CodexSettings.check(.emptyObject, hookPath: hook, isExecutable: { _ in true }).count == CodexSettings.hooks.count, "codex hooks: all missing")

    let toml = """
    model = "gpt-5-codex"

    [mcp_servers.context7]
    command = "npx"
    args = ["-y", "@upstash/context7-mcp"]

    [features]
    hooks = true
    """
    let withMCP = CodexSettings.installMCP(toml + "\n", hookPath: hook)
    check(CodexSettings.hasMCP(withMCP), "codex mcp: block added")
    check(withMCP.contains("command = \"\(hook)\"\nargs = [\"mcp\", \"--agent\", \"codex\"]\ntool_timeout_sec = 3700"), "codex mcp: command, args and long timeout")
    check(withMCP.hasPrefix(toml), "codex mcp: everything else untouched")
    check(CodexSettings.installMCP(withMCP, hookPath: hook) == withMCP, "codex mcp: installing twice changes nothing")
    check(CodexSettings.uninstallMCP(withMCP) == toml + "\n", "codex mcp: removal gives back the original")
    let moved = CodexSettings.installMCP(withMCP, hookPath: "/other/notch-hook")
    check(moved.components(separatedBy: "[mcp_servers.masthead]").count == 2 && moved.contains("/other/notch-hook"), "codex mcp: a new path replaces the old block")
    check(CodexSettings.installMCP("", hookPath: hook).hasPrefix("# Added by Masthead"), "codex mcp: works on a missing file")
    check(CodexSettings.quoted("a\"b\\c") == "\"a\\\"b\\\\c\"", "codex mcp: TOML string escaping")
    // A block in the middle of the file comes out cleanly, leaving the next table in place.
    let middle = CodexSettings.installMCP("a = 1\n", hookPath: hook) + "\n[profiles.fast]\nmodel = \"x\"\n"
    check(CodexSettings.uninstallMCP(middle) == "a = 1\n\n[profiles.fast]\nmodel = \"x\"\n", "codex mcp: removal from the middle")
}

private extension Result {
    var isFailure: Bool {
        if case .failure = self { return true }
        return false
    }
}

// MARK: Claude app chats (claude_desktop_config.json)

func checkClaudeAppSettings() throws {
    let hook = "/Applications/Masthead.app/Contents/MacOS/notch-hook"
    let existing = try OrderedJSON.parse(#"{"preferences":{"x":1},"mcpServers":{"other":{"command":"/bin/other"}}}"#)
    let installed = ClaudeAppSettings.install(existing, hookPath: hook)
    check(installed["preferences"] == existing["preferences"], "claude app: other keys kept")
    check(installed["mcpServers"]?["other"] == existing["mcpServers"]?["other"], "claude app: other servers kept")
    check(installed["mcpServers"]?["masthead"]?["command"]?.stringValue == hook, "claude app: our command added")
    check(installed["mcpServers"]?["masthead"]?["args"]?.arrayValue?.compactMap(\.stringValue) == ["mcp", "--agent", "claude-app"], "claude app: args name the agent")
    check(ClaudeAppSettings.check(installed, hookPath: hook, isExecutable: { _ in true }).isEmpty, "claude app: installed checks clean")
    check(ClaudeAppSettings.install(installed, hookPath: hook) == installed, "claude app: installing twice changes nothing")
    check(ClaudeAppSettings.check(existing, hookPath: hook, isExecutable: { _ in true }).count == 1, "claude app: missing entry is a problem")
    check(ClaudeAppSettings.check(installed, hookPath: "/elsewhere/notch-hook", isExecutable: { _ in true }).count == 1, "claude app: another copy is a problem")
    let removed = ClaudeAppSettings.uninstall(installed)
    check(removed == existing, "claude app: removal gives back the file as it was")
    let fresh = ClaudeAppSettings.install(.emptyObject, hookPath: hook)
    check(ClaudeAppSettings.uninstall(fresh) == .emptyObject, "claude app: an mcpServers we made empty goes too")
    check(ClaudeAppSettings.uninstall(existing) == existing, "claude app: removing when absent changes nothing")
    check(Agent(rawValue: "claude-app") == .claudeApp && Agent.claudeApp.displayName == "Claude app", "claude app: agent name")
    let initialize = #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#
    let chatReply = MCPProtocol.respond(to: initialize, instructions: MCPProtocol.instructions(for: .claudeApp)) { _, _ in .init(text: "", isError: false) } ?? ""
    let codeReply = MCPProtocol.respond(to: initialize, instructions: MCPProtocol.instructions(for: .claude)) { _, _ in .init(text: "", isError: false) } ?? ""
    check(chatReply.contains("call notch_notify as your last step") && !codeReply.contains("as your last step"), "claude app: chats get their own guidance, coding agents keep theirs")
}

// MARK: Calendar and media

func checkAgendaAndMedia() {
    let now = Date(timeIntervalSince1970: 3_000_000)
    func event(_ id: String, _ startMin: Double, _ endMin: Double, allDay: Bool = false) -> AgendaEvent {
        AgendaEvent(id: id, title: id, start: now.addingTimeInterval(startMin * 60), end: now.addingTimeInterval(endMin * 60), isAllDay: allDay)
    }
    let zoom = URL(string: "https://acme.zoom.us/j/123?pwd=x")!
    check(Agenda.joinLink(url: zoom, location: nil, notes: nil) == zoom, "agenda: event url that is a call")
    check(Agenda.joinLink(url: URL(string: "https://example.com/doc"), location: "Room 4", notes: "Join: https://meet.google.com/abc-defg-hij and https://zoom.us/j/1")?.host == "meet.google.com", "agenda: first call link in the notes")
    check(Agenda.joinLink(url: nil, location: "https://teams.microsoft.com/l/meetup-join/xyz", notes: nil)?.host == "teams.microsoft.com", "agenda: call link in the location")
    check(Agenda.joinLink(url: nil, location: nil, notes: "Agenda: https://docs.google.com/x and http://zoom.us/j/1") == nil, "agenda: no plain http, no docs links")
    check(Agenda.joinLink(url: nil, location: nil, notes: "https://evilzoom.us/j/1") == nil, "agenda: look-alike host ignored")
    check(Agenda.joinLink(url: nil, location: nil, notes: "https://app.slack.com/huddle/T1/C2") != nil, "agenda: slack huddle")
    let events = [event("allday", -600, 800, allDay: true), event("past", -90, -30), event("current", -10, 20), event("next", 30, 60), event("later", 120, 150)]
    check(Agenda.upNext(events, now: now)?.id == "current", "agenda: the meeting under way comes first")
    check(Agenda.upNext(events.filter { $0.id != "current" }, now: now)?.id == "next", "agenda: else the next to start")
    check(Agenda.upNext([event("allday", -600, 800, allDay: true)], now: now) == nil, "agenda: all-day never up next")
    check(Agenda.remaining(events, now: now).map(\.id) == ["allday", "current", "next", "later"], "agenda: remaining, all-day first, past gone")
    check(Agenda.countdown(event("x", 12, 30), now: now) == "in 12 min", "agenda: in 12 min")
    check(Agenda.countdown(event("x", 65, 90), now: now) == "in 1 h 5 min", "agenda: in 1 h 5 min")
    check(Agenda.countdown(event("x", 0.2, 30), now: now) == "in 1 min", "agenda: under a minute rounds up")
    check(Agenda.countdown(event("x", -10, 20), now: now) == "now · 20 min left", "agenda: under way")
    let soon = [event("soon", 0.5, 30), event("far", 5, 30), event("started", -1, 30)]
    check(Agenda.dueHeadsUp(soon, now: now, lead: 60, announced: []).map(\.id) == ["soon"], "agenda: heads-up a minute before only")
    check(Agenda.dueHeadsUp(soon, now: now, lead: 60, announced: [Agenda.key(soon[0])]).isEmpty, "agenda: heads-up once")

    let spotify: [String: Any] = ["Player State": "Playing", "Name": "Song", "Artist": "Band", "Album": "LP", "Duration": NSNumber(value: 187_000), "Playback Position": 42.5]
    let playing = NowPlaying.parse(spotify, player: .spotify)
    check(playing == NowPlaying(player: .spotify, state: .playing, title: "Song", artist: "Band", album: "LP", duration: 187, position: 42.5), "media: spotify info")
    check(NowPlaying.parse(["Player State": "Paused", "Name": "Tune", "Total Time": 61_000, "Artist": ""], player: .music)
          == NowPlaying(player: .music, state: .paused, title: "Tune", duration: 61), "media: music info, empty artist dropped")
    check(NowPlaying.parse(["Player State": "Stopped", "Name": "X"], player: .music) == nil, "media: stopped is nothing")
    check(NowPlaying.parse(["Player State": "Playing"], player: .spotify) == nil, "media: no name is nothing")
    check(NowPlaying.clock(187) == "3:07" && NowPlaying.clock(3723) == "1:02:03", "media: clock")
    check(NowPlaying.script(.next, player: .spotify) == "tell application id \"com.spotify.client\" to next track", "media: script")
}
