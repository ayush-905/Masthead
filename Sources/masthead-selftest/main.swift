import MastheadCore
import Darwin
import Foundation

// Checks for MastheadCore. Run with `swift run masthead-selftest`; exits 1 if any check fails.

var failures = 0
var passes = 0

func check(_ condition: @autoclosure () throws -> Bool, _ name: String) {
    do {
        if try condition() {
            passes += 1
        } else {
            failures += 1
            print("FAIL \(name)")
        }
    } catch {
        failures += 1
        print("FAIL \(name): \(error)")
    }
}

// MARK: Claude Code payloads

let bashPayload = """
{"session_id":"abc","transcript_path":"/tmp/t.jsonl","cwd":"/Users/me/code/api-service","permission_mode":"default",\
"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"git push origin main","description":"Push the branch"},\
"permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"git push:*"}],"behavior":"allow","destination":"localSettings"}]}
"""
let bash = try PermissionRequestPayload.decode(bashPayload)
check(bash.sessionId == "abc", "bash: session id")
check(bash.projectName == "api-service", "bash: project name from cwd")
check(bash.summary == ApprovalSummary(title: "Run a command", detail: "git push origin main", note: "Push the branch"), "bash: summary")

let edit = try PermissionRequestPayload.decode(#"{"session_id":"s","tool_name":"Edit","tool_input":{"file_path":"/a/b.swift","old_string":"x","new_string":"y"}}"#)
check(edit.summary.title == "Edit a file" && edit.summary.detail == "/a/b.swift", "edit: summary")
check(edit.projectName == "unknown project", "edit: no cwd")

let other = try PermissionRequestPayload.decode(#"{"session_id":"s","tool_name":"mcp__x__y","tool_input":{"b":1,"a":[true,null,"z"]}}"#)
check(other.summary.title == "x · y", "other tool: an MCP tool reads as server · tool")
check(other.summary.fields.map(\.name) == ["a", "b"] && other.summary.fields.map(\.value) == [#"[true,null,"z"]"#, "1"],
      "other tool: its input as readable lines, not raw JSON")

check((try? PermissionRequestPayload.decode(#"{"tool_name":"Bash"}"#)) == nil, "payload without session id is rejected")

// MARK: Hook output

check(ClaudeHookOutput.permissionRequest(decision: .allow, message: "ignored")
      == #"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#, "output: allow")
check(ClaudeHookOutput.permissionRequest(decision: .deny, message: "No pushes to main")
      == #"{"hookSpecificOutput":{"decision":{"behavior":"deny","message":"No pushes to main"},"hookEventName":"PermissionRequest"}}"#, "output: deny with message")
check(ClaudeHookOutput.permissionRequest(decision: .ask, message: nil) == nil, "output: ask prints nothing")

// MARK: Wire format

let message = ClientMessage(type: .permission, agent: .claude, payload: bashPayload + "\nline two",
                            context: TerminalContext(termProgram: "iTerm.app", itermSessionId: "w0t0p0", tmuxPane: nil, agentPid: 42))
let line = try WireCoding.encodeLine(message)
check(line.last == 0x0A && line.dropLast().firstIndex(of: 0x0A) == nil, "wire: exactly one line")
check(try WireCoding.decode(ClientMessage.self, from: line.dropLast()) == message, "wire: round trip")
check(try WireCoding.decode(ClientMessage.self, from: Data(#"{"type":"debug-answer","decision":"deny"}"#.utf8)).decision == .deny, "wire: debug-answer")

// MARK: Sockets

var pair: [Int32] = [0, 0]
check(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0, "socketpair")
try UnixSocket.writeLine(pair[0], Data("hello\n".utf8))
check(try UnixSocket.readLine(pair[1], timeoutMs: 1000) == Data("hello".utf8), "readLine: reads one line")
let started = Date()
check(try UnixSocket.readLine(pair[1], timeoutMs: 200) == nil, "readLine: nil on timeout")
check(Date().timeIntervalSince(started) < 1, "readLine: timeout is honoured")
close(pair[0])
check(try UnixSocket.readLine(pair[1], timeoutMs: 1000) == nil, "readLine: nil when the other side closes")
close(pair[1])

let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cn-\(getpid())")
let path = folder.appendingPathComponent("t.sock").path
let listener = try UnixSocket.listen(path: path)
var info = stat()
stat(path, &info)
check(info.st_mode & 0o777 == 0o600, "listen: socket is owner-only")
stat(folder.path, &info)
check(info.st_mode & 0o777 == 0o700, "listen: folder is owner-only")
let client = try UnixSocket.connect(path: path)
let server = accept(listener, nil, nil)
check(UnixSocket.peerUID(server) == getuid(), "peerUID: same user")
check((try? UnixSocket.listen(path: path)) == nil, "listen: refuses while another copy is listening")
close(client)
close(server)
close(listener)
check((try? UnixSocket.listen(path: path)).map { close($0); return true } == true, "listen: replaces a stale socket")
unlink(path)
check((try? UnixSocket.connect(path: path)) == nil, "connect: fails when nothing listens")
check((try? UnixSocket.connect(path: "/tmp/" + String(repeating: "x", count: 200))) == nil, "connect: path too long is an error")
try? FileManager.default.removeItem(at: folder)

do {
    try runPhaseOneChecks()
    try runPhaseTwoChecks()
    runSecurityChecks()
    try checkLegacyName()
    checkUpdateCheck()
} catch {
    failures += 1
    print("FAIL phase one checks threw: \(error)")
}

print("\(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
