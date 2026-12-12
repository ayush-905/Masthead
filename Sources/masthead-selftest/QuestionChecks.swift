import MastheadCore
import Foundation

// MARK: Claude's own questions, requests answered elsewhere, readable cards

func checkQuestionsAndCards() {
    checkClaudeQuestions()
    checkTranscriptProbe()
    checkReadableSummaries()
}

private func json(_ text: String) -> JSONValue? {
    try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

private let askInput = #"""
{"questions":[
 {"question":"Which features?","header":"Features","multiSelect":true,"options":[{"label":"Tasks","description":"A list"},{"label":"Focus timer","description":""},{"label":"Clipboard"}]},
 {"question":"When?","header":"Timing","multiSelect":false,"options":[{"label":"Today (Recommended)","description":"Now"},{"label":"Next week"}]}
]}
"""#

private func checkClaudeQuestions() {
    guard let input = json(askInput), let questions = ClaudeQuestions.parse(input) else {
        check(false, "questions: parse Claude's AskUserQuestion")
        return
    }
    check(questions.count == 2 && questions[0].multiSelect && !questions[1].multiSelect, "questions: two, one pick-any")
    check(questions[0].header == "Features" && questions[0].options.map(\.label) == ["Tasks", "Focus timer", "Clipboard"], "questions: header and labels")
    check(questions[0].options[1].description == nil && questions[0].options[0].description == "A list", "questions: an empty description is none")
    check(ClaudeQuestions.parse(json(#"{"questions":[]}"#)) == nil, "questions: none is not a question card")
    check(ClaudeQuestions.parse(json(#"{"questions":[{"question":"Q","options":[{"description":"no label"}]}]}"#)) == nil, "questions: an option without a label is refused")
    check(ClaudeQuestions.parse(json(#"{"questions":[{"question":"Q","options":[{"label":"A"}]},{"question":"Q","options":[{"label":"B"}]}]}"#)) == nil,
          "questions: two identical questions are refused (answers are keyed by the question)")
    check(ClaudeQuestions.parse(json(#"{"command":"ls"}"#)) == nil, "questions: another tool's input is not a question")

    check(ClaudeQuestions.answerText(questions[0], picks: [2, 0], other: "") == "Tasks,Clipboard", "answers: several picks in option order, joined with commas like Claude's prompt")
    check(ClaudeQuestions.answerText(questions[0], picks: [1], other: " Notes ") == "Focus timer,Notes", "answers: typed words join the picks")
    check(ClaudeQuestions.answerText(questions[1], picks: [0], other: "") == "Today (Recommended)", "answers: one pick is its label")
    check(ClaudeQuestions.answerText(questions[1], picks: [0], other: "Friday") == "Friday", "answers: typed words replace a single pick")
    check(ClaudeQuestions.answerText(questions[1], picks: [], other: "  ") == nil, "answers: nothing picked is no answer")
    check(ClaudeQuestions.answerText(questions[1], picks: [9], other: "") == nil, "answers: a pick out of range is ignored")

    let answered = ClaudeQuestions.answeredInput(input, answers: ["Which features?": "Tasks", "When?": "Next week"])
    check(answered["answers"] == .object(["Which features?": .string("Tasks"), "When?": .string("Next week")]), "answers: added to the tool input")
    check(answered["questions"] == input["questions"], "answers: the questions stay as they were")
    let output = ClaudeHookOutput.permissionRequest(decision: .allow, message: nil, updatedInput: answered) ?? ""
    check(output.contains(#""behavior":"allow""#) && output.contains(#""updatedInput":{"answers":{"When?":"Next week","Which features?":"Tasks"}"#),
          "answers: sent back with Allow as the updated input")
    check(!(ClaudeHookOutput.permissionRequest(decision: .deny, message: "no", updatedInput: answered) ?? "").contains("updatedInput"),
          "answers: never sent with Deny")
    check(ClaudeHookOutput.permissionRequest(decision: .ask, message: nil) == nil, "left to the app: the hook prints nothing")
}

private func checkTranscriptProbe() {
    let lines = [
        #"{"type":"user","message":{"role":"user","content":"run it"}}"#,
        #"{"type":"assistant","message":{"content":[{"type":"text","text":"ok"},{"type":"tool_use","id":"toolu_old","name":"Bash","input":{"command":"ls"}}]}}"#,
        #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_old","content":"a"}]}}"#,
        #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_a","name":"Bash","input":{"command":"rm -rf build"}},{"type":"tool_use","id":"toolu_b","name":"Bash","input":{"command":"echo hi"}}]}}"#,
    ]
    let data = Data((lines.joined(separator: "\n") + "\n").utf8)
    check(TranscriptProbe.toolUseId(in: data, toolName: "Bash", input: json(#"{"command":"rm -rf build"}"#)) == "toolu_a",
          "transcript: finds the call with the card's exact input")
    check(TranscriptProbe.toolUseId(in: data, toolName: "Bash", input: json(#"{"command":"other"}"#)) == "toolu_b",
          "transcript: else the newest call to that tool")
    check(TranscriptProbe.toolUseId(in: data, toolName: "Write", input: nil) == nil, "transcript: no call to that tool")
    let later = Data(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_a","is_error":true,"content":"denied"}]}}"#.utf8 + [0x0A])
    check(TranscriptProbe.hasResult(in: later, toolUseId: "toolu_a"), "transcript: a result means it was answered elsewhere")
    check(!TranscriptProbe.hasResult(in: later, toolUseId: "toolu_b"), "transcript: another call's result doesn't count")
    check(!TranscriptProbe.hasResult(in: data, toolUseId: "toolu_a"), "transcript: the call itself is not a result")
    let partial = Data("{\"type\":\"user\"}\n{\"type\":\"use".utf8)
    check(TranscriptProbe.completeLength(of: partial) == 16, "transcript: a line still being written waits")
    check(TranscriptProbe.toolUseId(in: Data("not json\n{}\n".utf8), toolName: "Bash", input: nil) == nil, "transcript: junk is ignored")
}

private func checkReadableSummaries() {
    let mcp = PermissionRequestPayload(toolName: "mcp__masthead__notch_notify", toolInput: json(#"{"message":"Build passed","level":"success","title":"CI"}"#))
    check(mcp.summary.title == "masthead · notch notify", "cards: an MCP tool reads as server · tool")
    check(mcp.summary.fields.map(\.name) == ["message", "title", "level"], "cards: its input as lines, the useful ones first")
    check(mcp.summary.detail == "Build passed", "cards: the first line stands for it in logs")
    let connector = PermissionRequestPayload(toolName: "mcp__1a59c906-04da-521d-bda7-7f71b9f9e01c__create", toolInput: json(#"{"name":"Doc"}"#))
    check(connector.summary.title == "Connector · create", "cards: a connector's id isn't shown")
    let ask = PermissionRequestPayload(toolName: "AskUserQuestion", toolInput: json(askInput))
    check(ask.summary.title == "Answer a question" && ask.summary.detail == "Which features?", "cards: Claude's question names itself")
    let agent = PermissionRequestPayload(toolName: "Task", toolInput: json(#"{"prompt":"Look at\nthe code","description":"Review","subagent_type":"Explore"}"#))
    check(agent.summary.title == "Start an agent" && agent.summary.fields.map(\.name) == ["description", "subagent type", "prompt"], "cards: an agent start")
    let many = PermissionRequestPayload(toolName: "Odd", toolInput: json(#"{"a":1,"b":true,"c":[1,2],"d":["x","y"],"e":null,"f":2.5,"g":"g","h":"h"}"#))
    check(many.summary.fields.count == ApprovalSummary.maxFields && many.summary.moreFields == 1, "cards: six lines at most, the rest counted")
    check(many.summary.fields.first?.value == "1" && many.summary.fields[1].value == "yes" && many.summary.fields[3].value == "x, y", "cards: numbers, yes/no and lists read plainly")
    check(PermissionRequestPayload(toolName: "Bash", toolInput: json(#"{"command":"ls"}"#)).summary.fields.isEmpty, "cards: commands stay as code")
}

extension PermissionRequestPayload {
    init(toolName: String, toolInput: JSONValue?) {
        var object: [String: JSONValue] = ["session_id": .string("s"), "tool_name": .string(toolName), "cwd": .string("/p")]
        if let toolInput { object["tool_input"] = toolInput }
        let data = (try? JSONEncoder().encode(JSONValue.object(object))) ?? Data()
        self = try! JSONDecoder().decode(PermissionRequestPayload.self, from: data)
    }
}
