import MastheadCore
import Foundation

// MARK: Session peek and pull requests

func checkPeekAndPullRequests() {
    checkTranscriptPeek()
    checkPullRequestFeed()
}

private func line(_ object: [String: Any]) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
}

private func assistant(_ blocks: [[String: Any]], at time: String = "2026-12-05T09:00:00.000Z", sidechain: Bool = false) -> String {
    line(["type": "assistant", "isSidechain": sidechain, "timestamp": time, "message": ["role": "assistant", "content": blocks]])
}

private func tool(_ name: String, _ input: [String: Any]) -> [String: Any] {
    ["type": "tool_use", "id": "toolu_\(name.count)", "name": name, "input": input]
}

private func checkTranscriptPeek() {
    let plan = "mcp__ccd_turn__update_plan"
    let lines = [
        "{\"cut off line",
        line(["type": "user", "message": ["role": "user", "content": "build it"]]),
        assistant([["type": "text", "text": "Starting."], tool(plan, ["items": [["content": "Read", "status": "in_progress"], ["content": "Build", "status": "pending"], ["content": "Test", "status": "pending"]], "scope": "continuation"])]),
        assistant([tool(plan, ["advance": true]), tool("Bash", ["command": "ls"])]),
        assistant([["type": "text", "text": "A side agent's reply"]], sidechain: true),
        assistant([["type": "text", "text": "Built the **parser**.\n\nAll checks pass."]], at: "2026-12-05T09:30:00.000Z"),
        line(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "x", "content": "assistant"]]]]),
    ]
    let peek = TranscriptPeek.read(Data(lines.joined(separator: "\n").utf8), fromStart: false)
    check(peek.steps.map(\.title) == ["Read", "Build", "Test"] && peek.done == 1 && peek.current?.title == "Build", "peek: the desktop app's plan, advanced a step")
    check(peek.lastReply == "Built the **parser**.\n\nAll checks pass.", "peek: the last reply, not a side agent's")
    check(peek.repliedAt == ISO8601DateFormatter().date(from: "2026-12-05T09:30:00Z"), "peek: when it replied")

    var steps: [PlanStep] = [PlanStep(title: "a", status: .inProgress), PlanStep(title: "b", status: .pending), PlanStep(title: "c", status: .pending)]
    TranscriptPeek.apply(tool: plan, input: ["done": [1, 2], "start": 3], to: &steps)
    check(steps.map(\.status) == [.completed, .completed, .inProgress], "peek: steps done and started out of order")
    TranscriptPeek.apply(tool: plan, input: ["advance": true], to: &steps)
    check(steps.allSatisfy { $0.status == .completed }, "peek: the last step finished")

    var todos: [PlanStep] = []
    TranscriptPeek.apply(tool: "TodoWrite", input: ["todos": [["content": "Fix", "status": "completed", "activeForm": "Fixing"], ["content": "Ship", "status": "in_progress"]]], to: &todos)
    check(todos.map(\.title) == ["Fix", "Ship"] && todos.map(\.status) == [.completed, .inProgress], "peek: Claude Code's to-do list")

    var tasks: [PlanStep] = []
    TranscriptPeek.apply(tool: "TaskCreate", input: ["subject": "One"], to: &tasks)
    TranscriptPeek.apply(tool: "TaskCreate", input: ["subject": "Two"], to: &tasks)
    TranscriptPeek.apply(tool: "TaskCreate", input: ["subject": "Three"], to: &tasks)
    TranscriptPeek.apply(tool: "TaskUpdate", input: ["taskId": "2", "status": "in_progress"], to: &tasks)
    TranscriptPeek.apply(tool: "TaskUpdate", input: ["taskId": "1", "status": "deleted"], to: &tasks)
    check(tasks.map(\.title) == ["Two", "Three"] && tasks.first?.status == .inProgress, "peek: Claude Code's tasks, made, started and deleted by id")

    check(peek.interruptedAt == nil, "peek: a turn that wasn't stopped")
    let stop = line(["type": "user", "timestamp": "2026-12-06T08:20:43.738Z", "message": ["role": "user", "content": [["type": "text", "text": "[Request interrupted by user]"]]]])
    let stopped = TranscriptPeek.read(Data((lines + [stop, line(["type": "mode", "mode": "x"])]).joined(separator: "\n").utf8), fromStart: false)
    check(stopped.interruptedAt != nil, "peek: the person stopped the turn")
    let resumed = TranscriptPeek.read(Data((lines + [stop, line(["type": "user", "message": ["role": "user", "content": "carry on"]])]).joined(separator: "\n").utf8), fromStart: false)
    check(resumed.interruptedAt == nil, "peek: a prompt after the stop clears it")

    check(peek.turnEndedAt == nil && stopped.turnEndedAt == nil, "peek: a turn still going, or stopped, hasn't ended")
    let closing = line(["type": "assistant", "timestamp": "2026-12-06T09:00:00.000Z", "message": ["role": "assistant", "stop_reason": "end_turn", "content": [["type": "text", "text": "Done."]]]])
    let ended = TranscriptPeek.read(Data((lines + [closing, line(["type": "mode", "mode": "x"])]).joined(separator: "\n").utf8), fromStart: false)
    check(ended.turnEndedAt != nil && ended.interruptedAt == nil, "peek: Claude ended its turn")

    let empty = TranscriptPeek.read(Data("not json\n{}\n".utf8), fromStart: true)
    check(empty.isEmpty, "peek: nothing readable is an empty peek")
    let long = TranscriptPeek.read(Data(assistant([["type": "text", "text": String(repeating: "x", count: 5000)]]).utf8), fromStart: true)
    check(long.lastReply?.count == TranscriptPeek.maxReplyCharacters + 1, "peek: a long reply is cut")
}

private func node(_ number: Int, checks: String?, review: String?, comments: Int = 0, draft: Bool = false) -> [String: Any] {
    var commit: [String: Any] = [:]
    if let checks { commit["statusCheckRollup"] = ["state": checks] }
    var node: [String: Any] = [
        "number": number, "title": "PR \(number)", "url": "https://github.com/acme/app/pull/\(number)", "isDraft": draft,
        "updatedAt": "2026-12-05T09:00:00Z", "repository": ["nameWithOwner": "acme/app"],
        "comments": ["totalCount": comments], "reviewThreads": ["totalCount": 1],
        "commits": ["nodes": [["commit": commit]]],
    ]
    if let review { node["reviewDecision"] = review }
    return node
}

private func answer(mine: [[String: Any]], review: [[String: Any]] = [], errors: [[String: Any]] = []) -> Data {
    var root: [String: Any] = ["data": ["mine": ["nodes": mine], "review": ["nodes": review], "o0": NSNull(), "o1": NSNull()]]
    if !errors.isEmpty { root["errors"] = errors }
    return try! JSONSerialization.data(withJSONObject: root)
}

private func checkPullRequestFeed() {
    let orgs = ["acme", "blocked-org"]
    let blockedError: [String: Any] = ["type": "FORBIDDEN", "path": ["o1"], "extensions": ["saml_failure": false, "ip_allow_list_failure": true], "message": "IP allow list"]
    guard let first = PullRequestFeed.parse(answer(mine: [node(1, checks: "PENDING", review: "REVIEW_REQUIRED"), node(2, checks: nil, review: nil, draft: true)],
                                                   review: [node(7, checks: "SUCCESS", review: nil)], errors: [blockedError]), orgs: orgs) else {
        check(false, "pull requests: GitHub's answer is read")
        return
    }
    check(first.mine.map(\.number) == [1, 2] && first.toReview.map(\.number) == [7], "pull requests: yours and those waiting for your review")
    check(first.mine[0].checks == .running && first.mine[0].review == .waiting && first.mine[0].comments == 1 && first.mine[1].checks == .none && first.mine[1].isDraft,
          "pull requests: checks, review, comments, draft")
    check(first.mine[0].shortName == "app#1", "pull requests: short name")
    check(first.blockedOrgs == ["blocked-org"] && first.ssoOrgs.isEmpty, "pull requests: an organisation that blocks this network is named")
    check(PullRequestFeed.parse(Data("gh: not logged in".utf8), orgs: []) == nil, "pull requests: an answer that isn't GitHub's is no snapshot")

    check(PullRequestFeed.changes(from: nil, to: first).isEmpty, "pull requests: the first look alerts nothing")
    guard let later = PullRequestFeed.parse(answer(mine: [node(1, checks: "FAILURE", review: "CHANGES_REQUESTED", comments: 2), node(2, checks: "SUCCESS", review: "APPROVED")],
                                                   review: [node(7, checks: "SUCCESS", review: nil), node(8, checks: nil, review: nil)]), orgs: orgs) else {
        check(false, "pull requests: the second answer is read")
        return
    }
    let changes = PullRequestFeed.changes(from: first, to: later)
    check(changes.map(\.title) == ["Checks failed · app#1", "Changes requested · app#1", "2 new comments · app#1", "Approved · app#2", "Review requested · app#8"],
          "pull requests: failed checks, requested changes, comments, approval and a new review request (\(changes.map(\.title)))")
    check(PullRequestFeed.changes(from: later, to: later).isEmpty, "pull requests: nothing new, no alert")
    guard let passed = PullRequestFeed.parse(answer(mine: [node(1, checks: "SUCCESS", review: "CHANGES_REQUESTED", comments: 2)]), orgs: []) else { return }
    check(PullRequestFeed.changes(from: first, to: passed).map(\.title).contains("Checks passed · app#1"), "pull requests: checks that were running and passed")
    check(PullRequestFeed.changes(from: later, to: passed).allSatisfy { $0.kind != .checksPassed }, "pull requests: failed then passed is not 'passed' (a rerun is noisy)")

    check(PullRequestFeed.owner(fromRemote: "git@github.com:acme/api-service.git") == "acme"
          && PullRequestFeed.owner(fromRemote: "https://github.com/acme/app") == "acme" && PullRequestFeed.owner(fromRemote: "https://gitlab.com/a/b") == nil,
          "pull requests: the owner from a git remote")
    check(PullRequestFeed.safeOrgs(["acme", "a\"b){ x }", "acme", ""]) == ["acme"], "pull requests: only real organisation names reach the query")
    check(PullRequestFeed.query(orgs: ["acme"]).contains("o0: organization(login: \"acme\")"), "pull requests: each organisation is asked about")
}
