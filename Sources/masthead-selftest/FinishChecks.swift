import MastheadCore
import Foundation

/// The honest finish line read from a transcript, and the two-sessions-one-file warning.
func checkFinishAndCollisions() {
    func use(_ id: String, _ name: String, _ input: String, sidechain: Bool = false) -> String {
        #"{"type":"assistant","isSidechain":\#(sidechain),"message":{"content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]}}"#
    }
    func result(_ id: String, error: Bool = false) -> String {
        #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"\#(id)","is_error":\#(error),"content":"out"}]}}"#
    }
    func prompt(_ text: String) -> String { #"{"type":"user","message":{"content":"\#(text)"}}"# }
    func read(_ lines: [String], fromStart: Bool = true) -> FinishSummary {
        FinishSummary.read(Data(lines.joined(separator: "\n").utf8), fromStart: fromStart)
    }
    let edit = { (id: String, path: String) in [use(id, "Edit", #"{"file_path":"\#(path)"}"#), result(id)] }
    let test = { (id: String, failed: Bool) in [use(id, "Bash", #"{"command":"cd app && npm run test -- --ci"}"#), result(id, error: failed)] }

    let old = [prompt("first")] + edit("a", "/r/old.swift") + test("b", true)
    let passing = read(old + [prompt("second")] + edit("c", "/r/a.swift") + edit("d", "/r/a.swift") + edit("e", "/r/b.swift") + test("f", false))
    check(passing.filesChanged == 2 && passing.tests?.passed == true && !passing.editedAfterTests, "finish: counts distinct files after the last prompt")
    check(passing.line == "2 files changed · tests pass", "finish: files and passing tests")
    check(read([prompt("go")] + edit("a", "/r/a.swift") + test("b", true)).line == "1 file changed · tests failed", "finish: failed tests")
    check(read([prompt("go")] + edit("a", "/r/a.swift") + edit("b", "/r/b.swift") + edit("c", "/r/c.swift")).line == "3 files changed · tests not run", "finish: tests not run")
    let late = read([prompt("go")] + edit("a", "/r/a.swift") + test("b", false) + edit("c", "/r/b.swift"))
    check(late.editedAfterTests && late.line == "2 files changed · tests passed before the last edit", "finish: an edit after the tests is said")
    check(read([prompt("go")] + test("a", true) + edit("b", "/r/a.swift") + test("c", false)).line == "1 file changed · tests pass", "finish: the last test run counts")
    check(read([prompt("just a question")]).line == nil, "finish: nothing to say when nothing happened")
    check(read([prompt("go")] + test("a", false)).line == "no files changed · tests pass", "finish: tests alone")
    check(read([prompt("go"), use("a", "Edit", #"{"file_path":"/r/a.swift"}"#), result("a", error: true)]).line == nil, "finish: a failed edit changes nothing")
    check(read([prompt("go"), use("a", "Write", #"{"file_path":"/r/a.swift"}"#, sidechain: true)]).line == nil, "finish: sidechains are left out")
    check(read([#"{"type":"user","message":{"content":[{"type":"text","text":"go"}]}}"#] + edit("a", "/r/a.swift")).filesChanged == 1, "finish: a text block is a prompt")
    check(read(["cut-off line"] + edit("a", "/r/a.swift"), fromStart: false).filesChanged == 1, "finish: skips the cut-off first line of a tail")
    for command in ["npm test", "yarn test --watch=false", "npx jest src", "pytest -q", "go test ./...", "cargo test", "swift test", "swift run masthead-selftest", "bundle exec rspec", "./gradlew test", "pnpm test"] {
        check(FinishSummary.isTestRun(command), "finish: \(command) is a test run")
    }
    for command in ["cat jest.config.js", "npm install", "git status", "ls tests"] {
        check(!FinishSummary.isTestRun(command), "finish: \(command) is not a test run")
    }

    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var log = EditLog()
    log.record(sessionId: "one", filePath: "/r/a.swift", at: start)
    check(log.otherSession(whoChanged: "/r/a.swift", besides: "one", now: start.addingTimeInterval(60)) == nil, "collisions: your own change is no collision")
    check(log.otherSession(whoChanged: "/r/a.swift", besides: "two", now: start.addingTimeInterval(60)) == "one", "collisions: another session's change is found")
    check(log.otherSession(whoChanged: "/r/b.swift", besides: "two", now: start.addingTimeInterval(60)) == nil, "collisions: another file is no collision")
    check(log.otherSession(whoChanged: "/r/a.swift", besides: "two", now: start.addingTimeInterval(601)) == nil, "collisions: not after ten minutes")
    log.record(sessionId: "one", filePath: "/r/a.swift", at: start.addingTimeInterval(700))
    check(log.entries.count == 1 && log.otherChange(to: "/r/a.swift", besides: "two", now: start.addingTimeInterval(800))?.at == start.addingTimeInterval(700), "collisions: keeps the latest change of each file")
    log.record(sessionId: "two", filePath: "/r/b.swift", at: start.addingTimeInterval(700 + EditLog.keepSeconds + 1))
    check(log.entries.map(\.sessionId) == ["two"], "collisions: old changes are dropped")

    for command in ["git reset --hard HEAD~1", "git checkout -- src/a.ts", "git checkout .", "git restore src/a.ts", "git restore --staged --worktree a", "git clean -fd",
                    "git stash", "git stash push -m wip", "git stash -u", "git switch -f main", "git switch --discard-changes main", "git rebase main",
                    "git push --force", "git push --force-with-lease origin x", "cd repo && git -C . reset --hard", "git add . ; git stash save"] {
        check(EditLog.isDestructiveGit(command), "collisions: \(command) is destructive")
    }
    for command in ["git status", "git reset HEAD a", "git checkout main", "git restore --staged a", "git stash list", "git stash pop", "git stash show -p", "git switch main",
                    "git push origin main", "git commit -m \"git reset --hard\"", "git clean -n", "npm test", "git diff -- a.swift"] {
        check(!EditLog.isDestructiveGit(command), "collisions: \(command) is safe")
    }
}
