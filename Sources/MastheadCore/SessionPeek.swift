import Foundation

/// One step of the plan an agent keeps while it works: the Claude desktop app's task list, Claude Code's to-dos.
public struct PlanStep: Equatable, Sendable {
    public enum Status: String, Sendable {
        case pending
        case inProgress = "in_progress"
        case completed
    }

    public var title: String
    public var status: Status
    /// Claude Code's task id (TaskCreate / TaskUpdate), when the step has one.
    public var taskId: String?

    public init(title: String, status: Status, taskId: String? = nil) {
        self.title = title
        self.status = status
        self.taskId = taskId
    }
}

/// What a peek at a session shows: Claude's last reply and its plan, read from the session's transcript.
public struct SessionPeek: Equatable, Sendable {
    public var lastReply: String?
    public var repliedAt: Date?
    public var steps: [PlanStep] = []
    /// What the agent did last and is doing now: its latest tool uses, oldest first.
    public var recentSteps: [ToolStep] = []
    /// When the person stopped the turn, if that is the last thing in the transcript. Claude Code sends no Stop event for it.
    public var interruptedAt: Date?
    /// When Claude ended its turn, if its closing reply is the last thing in the transcript.
    public var turnEndedAt: Date?

    public init(lastReply: String? = nil, repliedAt: Date? = nil, steps: [PlanStep] = []) {
        self.lastReply = lastReply
        self.repliedAt = repliedAt
        self.steps = steps
    }

    public var done: Int { steps.filter { $0.status == .completed }.count }
    /// The step being worked on.
    public var current: PlanStep? { steps.first { $0.status == .inProgress } }
    public var isFinished: Bool { !steps.isEmpty && done == steps.count }
    public var isEmpty: Bool { lastReply == nil && steps.isEmpty && recentSteps.isEmpty }
}

/// Reads the end of a Claude Code transcript (the session's .jsonl file) for a peek.
public enum TranscriptPeek {
    /// How much of the end of the file is read: enough for the last reply and, nearly always, the plan.
    public static let tailBytes = 1_500_000
    public static let maxReplyCharacters = 1500

    /// `fromStart` is false when `data` is the end of a longer file: its first, cut-off line is then skipped.
    public static func read(_ data: Data, fromStart: Bool) -> SessionPeek {
        var peek = SessionPeek()
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        if !fromStart, !lines.isEmpty { lines.removeFirst() }
        let marker = Data("\"assistant\"".utf8)
        let resultMarker = Data("\"tool_result\"".utf8)
        var collector = ToolStepCollector()
        for line in lines where line.range(of: marker) != nil || line.range(of: resultMarker) != nil {
            guard let entry = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], entry["isSidechain"] as? Bool != true,
                  let message = entry["message"] as? [String: Any], let blocks = message["content"] as? [[String: Any]] else { continue }
            // A user entry carries the results of the tools: they finish the steps.
            if entry["type"] as? String == "user" { collector.results(blocks); continue }
            guard entry["type"] as? String == "assistant" else { continue }
            var texts: [String] = []
            for block in blocks {
                switch block["type"] as? String {
                case "text":
                    if let text = block["text"] as? String { texts.append(text) }
                case "tool_use":
                    if let name = block["name"] as? String, let input = block["input"] as? [String: Any] {
                        apply(tool: name, input: input, to: &peek.steps)
                        collector.use(id: block["id"] as? String, name: name, input: input)
                    }
                default:
                    break
                }
            }
            let reply = texts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !reply.isEmpty {
                peek.lastReply = reply.count > maxReplyCharacters ? String(reply.prefix(maxReplyCharacters)) + "…" : reply
                peek.repliedAt = (entry["timestamp"] as? String).flatMap(date)
            }
        }
        peek.recentSteps = collector.steps
        peek.interruptedAt = interruptedAt(lines)
        peek.turnEndedAt = turnEndedAt(lines)
        return peek
    }

    /// What Claude Code writes as the person's message when they stop a turn (also "… for tool use]").
    public static let interruptMarker = "[Request interrupted by user"

    /// The time of the stop when the last message in the transcript is the person stopping the turn.
    static func interruptedAt(_ lines: [Data.SubSequence]) -> Date? {
        for line in lines.reversed() {
            guard let entry = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], entry["isSidechain"] as? Bool != true,
                  let type = entry["type"] as? String, type == "user" || type == "assistant" else { continue }
            guard type == "user", let message = entry["message"] as? [String: Any] else { return nil }
            let text = (message["content"] as? String) ?? (message["content"] as? [[String: Any]])?.first?["text"] as? String
            guard text?.hasPrefix(interruptMarker) == true else { return nil }
            return (entry["timestamp"] as? String).flatMap(date)
        }
        return nil
    }

    /// The time of Claude's closing reply when that is the last message in the transcript.
    static func turnEndedAt(_ lines: [Data.SubSequence]) -> Date? {
        for line in lines.reversed() {
            guard let entry = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], entry["isSidechain"] as? Bool != true,
                  let type = entry["type"] as? String, type == "user" || type == "assistant" else { continue }
            guard type == "assistant", let message = entry["message"] as? [String: Any], message["stop_reason"] as? String == "end_turn" else { return nil }
            return (entry["timestamp"] as? String).flatMap(date)
        }
        return nil
    }

    /// The plan tools: the Claude desktop app's update_plan, Claude Code's TodoWrite and its TaskCreate/TaskUpdate.
    public static func apply(tool: String, input: [String: Any], to steps: inout [PlanStep]) {
        if tool == "TodoWrite", let todos = input["todos"] as? [[String: Any]] {
            steps = todos.compactMap(step)
        } else if tool.hasSuffix("update_plan") {
            if let items = input["items"] as? [[String: Any]] {
                steps = items.compactMap(step)
                return
            }
            if input["advance"] as? Bool == true {
                if let current = steps.firstIndex(where: { $0.status == .inProgress }) {
                    steps[current].status = .completed
                    if let next = steps[(current + 1)...].firstIndex(where: { $0.status == .pending }) { steps[next].status = .inProgress }
                } else if let next = steps.firstIndex(where: { $0.status == .pending }) {
                    steps[next].status = .inProgress
                }
            }
            for number in (input["done"] as? [Int]) ?? [] where steps.indices.contains(number - 1) { steps[number - 1].status = .completed }
            if let start = input["start"] as? Int, steps.indices.contains(start - 1) { steps[start - 1].status = .inProgress }
        } else if tool == "TaskCreate", let subject = input["subject"] as? String {
            // Claude Code numbers tasks 1, 2, 3… in the order they are made.
            let id = String((steps.compactMap { $0.taskId.flatMap(Int.init) }.max() ?? 0) + 1)
            steps.append(PlanStep(title: subject, status: .pending, taskId: id))
        } else if tool == "TaskUpdate", let id = (input["taskId"] as? String) ?? (input["taskId"] as? Int).map(String.init),
                  let index = steps.firstIndex(where: { $0.taskId == id }) {
            if let subject = input["subject"] as? String { steps[index].title = subject }
            if let raw = input["status"] as? String {
                if raw == "deleted" { steps.remove(at: index) } else if let status = PlanStep.Status(rawValue: raw) { steps[index].status = status }
            }
        }
    }

    private static func step(_ item: [String: Any]) -> PlanStep? {
        guard let title = (item["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        return PlanStep(title: title, status: (item["status"] as? String).flatMap(PlanStep.Status.init(rawValue:)) ?? .pending)
    }

    private static func date(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}
