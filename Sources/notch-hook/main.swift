import MastheadCore
import Darwin
import Foundation

// notch-hook: the command Claude Code and Codex run as hooks, as a status line and as an MCP server. It tells the
// Masthead app and, for permission requests and questions, passes the person's answer back.
//
//   notch-hook claude-permission [--timeout SECONDS]   PermissionRequest hook: waits for an answer from the notch
//   notch-hook claude-event                             Every other hook: passes the event on, prints nothing
//   notch-hook codex-permission | codex-event           The same two hooks for Codex
//   notch-hook mcp [--agent claude|codex|claude-app]               MCP server with notch_progress, notch_ask and notch_notify
//   notch-hook statusline [--then-b64 COMMAND]          Status line: passes usage on, then prints the wrapped
//                                                       status line's output (or a short usage line)
//   notch-hook status | debug-answer allow|deny|always | debug-expand on|off | debug-snapshot FOLDER | debug-drop FILE...   (for tests)
//
// If anything goes wrong (app not running, no answer in time, bad reply), every hook command exits 0 and
// prints nothing, so Claude Code carries on as if Masthead weren't there.

/// Claude Code kills a hook after its configured timeout (600 s here). Give up a little earlier, cleanly.
let defaultTimeoutSeconds = 590

let arguments = Array(CommandLine.arguments.dropFirst())
let debug = ProcessInfo.processInfo.environment["MASTHEAD_DEBUG"] != nil

func note(_ text: String) {
    FileHandle.standardError.write(Data(("notch-hook: " + text + "\n").utf8))
}

func send(_ message: ClientMessage, timeoutMs: Int) throws -> ServerReply? {
    let fd = try UnixSocket.connect(path: MastheadPaths.socketPath)
    defer { close(fd) }
    try UnixSocket.writeLine(fd, WireCoding.encodeLine(message))
    guard let line = try UnixSocket.readLine(fd, timeoutMs: timeoutMs) else { return nil }
    return try WireCoding.decode(ServerReply.self, from: line)
}

func value(after flag: String) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

func readStdin() -> String {
    String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
}

func context() -> TerminalContext {
    .current(environment: ProcessInfo.processInfo.environment, hookParent: getppid())
}

// MARK: Hooks

/// Claude Code and Codex send the same request shape and read the same answer shape.
func runPermission(agent: Agent) -> Never {
    let message = ClientMessage(type: .permission, agent: agent, payload: readStdin(), context: context())
    let timeout = value(after: "--timeout").flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil } ?? defaultTimeoutSeconds
    do {
        guard let reply = try send(message, timeoutMs: timeout * 1000) else {
            if debug { note("no answer in time; leaving it to the terminal") }
            exit(0)
        }
        if let error = reply.error, debug { note("app said: \(error)") }
        guard let decision = reply.decision,
              let output = ClaudeHookOutput.permissionRequest(decision: decision, message: reply.message,
                                                                   updatedPermissions: reply.updatedPermissions, updatedInput: reply.updatedInput) else {
            exit(0)
        }
        print(output)
    } catch {
        if debug { note("\(error); leaving it to the terminal") }
    }
    exit(0)
}

/// Must print nothing: Claude Code adds a SessionStart or UserPromptSubmit hook's output to the conversation.
func runEvent(agent: Agent) -> Never {
    let message = ClientMessage(type: .event, agent: agent, payload: readStdin(), context: context())
    do {
        // Wait briefly for the app to queue it, so the next event can't overtake this one.
        _ = try send(message, timeoutMs: 1000)
    } catch {
        if debug { note("\(error)") }
    }
    exit(0)
}

func runStatusLine() -> Never {
    let input = readStdin()
    let message = ClientMessage(type: .statusLine, agent: .claude, payload: input, context: context())
    if let fd = try? UnixSocket.connect(path: MastheadPaths.socketPath) {
        try? UnixSocket.writeLine(fd, WireCoding.encodeLine(message))
        close(fd)
    }
    if let encoded = value(after: "--then-b64"), let data = Data(base64Encoded: encoded), let wrapped = String(data: data, encoding: .utf8) {
        exit(runWrapped(wrapped, input: input))
    }
    if let parsed = try? StatusLineInput.decode(input) {
        let text = StatusLineText.text(for: parsed)
        if !text.isEmpty { print(text) }
    }
    exit(0)
}

/// Runs the person's own status line command with the same input; its output and exit code pass straight through.
func runWrapped(_ command: String, input: String) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    let stdin = Pipe()
    process.standardInput = stdin
    process.standardOutput = FileHandle.standardOutput
    process.standardError = FileHandle.standardError
    do {
        try process.run()
    } catch {
        note("could not run the wrapped status line: \(error)")
        return 1
    }
    stdin.fileHandleForWriting.write(Data(input.utf8))
    try? stdin.fileHandleForWriting.close()
    process.waitUntilExit()
    return process.terminationStatus
}

// MARK: Test commands

func runStatus() -> Never {
    do {
        guard let reply = try send(ClientMessage(type: .status), timeoutMs: 3000) else {
            note("no reply")
            exit(1)
        }
        print(reply.message ?? reply.error ?? "")
        exit(reply.ok == true ? 0 : 1)
    } catch {
        note("\(error)")
        exit(1)
    }
}

/// Sends a test message and prints the reply's message; exits 1 if the app says no.
func runSimple(_ message: ClientMessage) -> Never {
    do {
        let reply = try send(message, timeoutMs: 5000)
        guard reply?.ok == true else {
            note(reply?.error ?? "no reply")
            exit(1)
        }
        if let text = reply?.message { print(text) }
        exit(0)
    } catch {
        note("\(error)")
        exit(1)
    }
}

/// Test sandboxes only: adds the hooks to a settings file with the same code the Setup window uses, without a backup.
func runDebugInstall() -> Never {
    guard arguments.count >= 2 else { usage() }
    let path = URL(fileURLWithPath: arguments[1]).standardizedFileURL.path
    let hookPath = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.resolvingSymlinksInPath().path
    let existing = try? String(contentsOfFile: path, encoding: .utf8)
    do {
        let edit = try ClaudeSettings.edit(fileText: existing) { ClaudeSettings.install($0, hookPath: hookPath) }
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if edit.changed { try edit.after.write(toFile: path, atomically: true, encoding: .utf8) }
        print(edit.changed ? "installed in \(path)" : "already installed in \(path)")
        exit(0)
    } catch {
        note("\(error)")
        exit(1)
    }
}

// MARK: MCP server

/// An MCP server on stdin and stdout for the agent that started it. Tool calls run on their own threads, so a
/// notch_ask waiting for the person doesn't hold up pings or other calls; replies are written one line at a time.
func runMCP(agent: Agent) -> Never {
    setvbuf(stdout, nil, _IOLBF, 0)
    let writeLock = NSLock()
    let calls = DispatchQueue(label: "masthead.mcp.calls", attributes: .concurrent)
    let group = DispatchGroup()
    var mcpContext = context()
    // The Claude app starts one server for all its chats, in no project folder; jumping back opens the app.
    if agent == .claudeApp { mcpContext.bundleIdentifier = ClaudeDesktop.bundleIdentifier }
    let cwd: String? = agent == .claudeApp ? nil : FileManager.default.currentDirectoryPath

    func write(_ line: String) {
        writeLock.lock()
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
        writeLock.unlock()
    }

    func callTool(_ name: String, _ arguments: JSONValue) -> MCPProtocol.ToolResult {
        var tool: NotchTool
        switch NotchTool.parse(name: name, arguments: arguments) {
        case .failure(let invalid): return MCPProtocol.ToolResult(text: invalid.message, isError: true)
        case .success(let parsed): tool = parsed
        }
        // The Claude app gives up on a tool call after about a minute, so its questions wait less than that.
        if agent == .claudeApp, case .ask(let question, let options, let detail, let timeout) = tool {
            tool = .ask(question: question, options: options, detail: detail, timeoutSeconds: min(timeout, ClaudeAppSettings.askLimitSeconds))
        }
        guard let payload = try? WireCoding.encodeLine(tool) else { return MCPProtocol.ToolResult(text: "Could not encode the call.", isError: true) }
        let message = ClientMessage(type: .tool, agent: agent, payload: String(decoding: payload.dropLast(), as: UTF8.self), context: mcpContext, cwd: cwd)
        var waitSeconds = 5
        if case .ask(_, _, _, let timeout) = tool { waitSeconds = timeout + 5 }
        do {
            guard let reply = try send(message, timeoutMs: waitSeconds * 1000) else {
                if case .ask(_, _, _, let timeout) = tool {
                    let wait = timeout < 120 ? "\(timeout) seconds" : "\(timeout / 60) minutes"
                    return MCPProtocol.ToolResult(text: "The user didn't answer in the notch within \(wait). Ask in the chat, or carry on with the safest option.", isError: false)
                }
                return MCPProtocol.ToolResult(text: "Masthead didn't reply; nothing was shown.", isError: false)
            }
            if let error = reply.error { return MCPProtocol.ToolResult(text: error, isError: true) }
            return MCPProtocol.ToolResult(text: reply.message ?? "Shown in the notch.", isError: false)
        } catch {
            if case .ask = tool {
                return MCPProtocol.ToolResult(text: "Masthead isn't running, so the user can't answer in the notch. Ask in the chat instead.", isError: true)
            }
            return MCPProtocol.ToolResult(text: "Masthead isn't running, so nothing was shown.", isError: false)
        }
    }

    while let line = readLine(strippingNewline: true) {
        guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
        group.enter()
        calls.async {
            if let reply = MCPProtocol.respond(to: line, instructions: MCPProtocol.instructions(for: agent), call: callTool) { write(reply) }
            group.leave()
        }
    }
    // Input closed: the agent is gone. Give quick calls a moment, then leave.
    _ = group.wait(timeout: .now() + 2)
    exit(0)
}

func usage() -> Never {
    note("usage: notch-hook claude-permission [--timeout SECONDS] | claude-event | codex-permission | codex-event | mcp [--agent claude|codex|claude-app] | statusline [--then-b64 COMMAND] | status | debug-answer allow|deny|always|N | debug-expand on|off | debug-snapshot FOLDER | debug-window setup|activity|film|film-pill FOLDER | debug-drop FILE...")
    exit(2)
}

switch arguments.first {
case "claude-permission": runPermission(agent: .claude)
case "claude-event": runEvent(agent: .claude)
case "codex-permission": runPermission(agent: .codex)
case "codex-event": runEvent(agent: .codex)
case "mcp": runMCP(agent: value(after: "--agent").flatMap(Agent.init(rawValue:)) ?? .claude)
case "statusline": runStatusLine()
case "status": runStatus()
case "debug-answer":
    // "always" is sent as allow with the request's own suggestions; the app works that out.
    // allow | deny | always | deny-notes TEXT (a plan sent back with notes) | N (pick option N of a question)
    guard arguments.count >= 2 else { usage() }
    switch arguments[1] {
    case "allow", "deny", "always":
        runSimple(ClientMessage(type: .debugAnswer, payload: arguments[1] == "always" ? "always" : nil, decision: arguments[1] == "deny" ? .deny : .allow))
    case "questions":
        guard arguments.count >= 3 else { usage() }
        runSimple(ClientMessage(type: .debugAnswer, payload: "questions:" + arguments[2], decision: .allow))
    case "deny-notes":
        runSimple(ClientMessage(type: .debugAnswer, payload: "notes:" + arguments.dropFirst(2).joined(separator: " "), decision: .deny))
    default:
        guard Int(arguments[1]) != nil else { usage() }
        runSimple(ClientMessage(type: .debugAnswer, payload: arguments[1], decision: .allow))
    }
case "debug-expand":
    guard arguments.count >= 2, ["on", "off"].contains(arguments[1]) else { usage() }
    runSimple(ClientMessage(type: .debugExpand, payload: arguments[1]))
case "debug-install-settings": runDebugInstall()
case "debug-window":
    guard arguments.count >= 3, ["setup", "setup-codex-hooks", "setup-codex-tools", "setup-claude-app", "activity", "settings", "settings-pages", "wrapup", "film", "film-pill"].contains(arguments[1]) else { usage() }
    runSimple(ClientMessage(type: .debugWindow, payload: arguments[1] + "|" + URL(fileURLWithPath: arguments[2]).standardizedFileURL.path))
case "debug-tasks", "debug-focus", "debug-clipboard":
    guard arguments.count >= 2 else { usage() }
    let kind: ClientMessage.Kind = arguments[0] == "debug-tasks" ? .debugTasks : arguments[0] == "debug-focus" ? .debugFocus : .debugClipboard
    runSimple(ClientMessage(type: kind, payload: arguments.dropFirst().joined(separator: " ")))
case "debug-drop":
    guard arguments.count >= 2 else { usage() }
    runSimple(ClientMessage(type: .debugDrop, payload: arguments.dropFirst().map { URL(fileURLWithPath: $0).standardizedFileURL.path }.joined(separator: "\n")))
case "debug-snapshot":
    guard arguments.count >= 2 else { usage() }
    runSimple(ClientMessage(type: .debugSnapshot, payload: URL(fileURLWithPath: arguments[1]).standardizedFileURL.path))
default:
    usage()
}
