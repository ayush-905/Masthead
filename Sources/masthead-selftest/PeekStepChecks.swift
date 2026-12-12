import MastheadCore
import Foundation

// MARK: Live steps in the session peek

private func line(_ object: [String: Any]) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
}

private func use(_ id: String, _ name: String, _ input: [String: Any], sidechain: Bool = false) -> String {
    line(["type": "assistant", "isSidechain": sidechain, "message": ["role": "assistant", "content": [["type": "tool_use", "id": id, "name": name, "input": input]]]])
}

private func result(_ id: String, failed: Bool = false) -> String {
    line(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "is_error": failed, "content": "out"]]]])
}

func checkPeekSteps() {
    func label(_ name: String, _ input: [String: Any]) -> String { ToolStepCollector.label(tool: name, input: input) }
    check(label("Read", ["file_path": "/src/api/handler.ts"]) == "Read handler.ts", "steps: a read shows the file name only")
    check(label("Edit", ["file_path": "/src/retry.ts", "old_string": "a\nb", "new_string": "a\nb\nc"]) == "Edited retry.ts +3 −2", "steps: an edit counts its lines")
    check(label("MultiEdit", ["file_path": "/src/retry.ts", "edits": [["old_string": "a", "new_string": "a\nb"], ["old_string": "c\nd", "new_string": ""]]]) == "Edited retry.ts +2 −3", "steps: several edits add up")
    check(label("Write", ["file_path": "/src/test.ts", "content": "x"]) == "Wrote test.ts", "steps: a written file")
    check(label("Bash", ["command": "npm test", "description": "the unit tests"]) == "Ran the unit tests", "steps: a command shows its description")
    let long = String(repeating: "x", count: 80)
    check(label("Bash", ["command": long]) == "Ran " + String(repeating: "x", count: 60) + "…", "steps: a command without a description is cut at 60 characters")
    check(label("Grep", ["pattern": "retry"]) == "Searched for retry" && label("Glob", ["pattern": "**/*.ts"]) == "Searched for **/*.ts", "steps: searches")
    check(label("mcp__masthead__notch_ask", [:]) == "masthead · notch_ask", "steps: an MCP tool shows its server and tool")
    check(label("Agent", ["description": "find the bug"]) == "Started a helper: find the bug" && label("Task", ["description": "review"]) == "Started a helper: review", "steps: a helper agent")
    check(label("WebFetch", ["url": "https://example.com"]) == "WebFetch", "steps: any other tool shows its name")

    let lines = [
        "{\"cut off line",
        use("t1", "Read", ["file_path": "/a/one.ts"]),
        result("t1"),
        use("t2", "TodoWrite", ["todos": [["content": "Build", "status": "in_progress"]]]),
        use("t3", "mcp__ccd_turn__update_plan", ["advance": true]),
        use("t4", "TaskCreate", ["subject": "Test"]),
        use("t5", "TaskUpdate", ["taskId": "1", "status": "completed"]),
        use("side", "Read", ["file_path": "/a/side.ts"], sidechain: true),
        use("t6", "Bash", ["command": "swift build"]),
        result("t6", failed: true),
        use("t7", "Edit", ["file_path": "/a/two.ts", "old_string": "a", "new_string": "b"]),
        result("t7"),
        use("t8", "Grep", ["pattern": "peek"]),
    ]
    let peek = TranscriptPeek.read(Data(lines.joined(separator: "\n").utf8), fromStart: false)
    check(peek.recentSteps.map(\.id) == ["t1", "t6", "t7", "t8"], "steps: the plan tools and side agents are left out, oldest first")
    check(peek.recentSteps.map(\.state) == [.done, .failed, .done, .running], "steps: done, failed, and running until a result arrives")
    check(peek.recentSteps.last?.label == "Searched for peek" && !peek.isEmpty, "steps: the latest step, and a peek with only steps is not empty")
    check(peek.steps.map(\.title) == ["Build", "Test"] && peek.done == 2, "steps: the plan is still read next to them")

    let many = (1...9).flatMap { [use("m\($0)", "Read", ["file_path": "/a/f\($0).ts"]), result("m\($0)")] }
    let capped = TranscriptPeek.read(Data(many.joined(separator: "\n").utf8), fromStart: true)
    check(capped.recentSteps.count == ToolStepCollector.maxSteps && capped.recentSteps.first?.id == "m4" && capped.recentSteps.last?.id == "m9", "steps: only the last six are kept")
    check(TranscriptPeek.read(Data(), fromStart: true).recentSteps.isEmpty, "steps: none in an empty transcript")
}
