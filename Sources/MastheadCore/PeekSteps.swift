import Foundation

/// One thing the agent did or is doing right now: a file it read, an edit, a command.
public struct ToolStep: Equatable, Sendable, Identifiable {
    public enum State: String, Sendable {
        case running
        case done
        case failed
    }

    /// The tool use's id in the transcript.
    public var id: String
    /// What it did, in plain words: "Read handler.ts", "Edited retry.ts +18 −6".
    public var label: String
    public var state: State

    public init(id: String, label: String, state: State = .running) {
        self.id = id
        self.label = label
        self.state = state
    }
}

/// Collects the latest tool uses of a conversation while its transcript is read from top to bottom.
public struct ToolStepCollector {
    /// How many steps a peek keeps.
    public static let maxSteps = 6
    public static let maxCommandCharacters = 60

    /// The latest steps, oldest first.
    public private(set) var steps: [ToolStep] = []

    public init() {}

    /// A tool the agent started. The plan tools are not steps: the plan shows them.
    public mutating func use(id: String?, name: String, input: [String: Any]) {
        guard !Self.isPlanTool(name) else { return }
        steps.append(ToolStep(id: id ?? "step-\(steps.count)-\(name)", label: Self.label(tool: name, input: input)))
        if steps.count > Self.maxSteps { steps.removeFirst(steps.count - Self.maxSteps) }
    }

    /// The content blocks of a user entry: each tool result finishes the step with the same id.
    public mutating func results(_ blocks: [[String: Any]]) {
        for block in blocks where block["type"] as? String == "tool_result" {
            guard let id = block["tool_use_id"] as? String, let index = steps.firstIndex(where: { $0.id == id }) else { continue }
            steps[index].state = block["is_error"] as? Bool == true ? .failed : .done
        }
    }

    public static func isPlanTool(_ name: String) -> Bool {
        name == "TodoWrite" || name == "TaskCreate" || name == "TaskUpdate" || name.hasSuffix("update_plan")
    }

    /// A step's label in plain words, from the tool's name and input.
    public static func label(tool name: String, input: [String: Any]) -> String {
        let file = ((input["file_path"] as? String) ?? (input["notebook_path"] as? String)).map { ($0 as NSString).lastPathComponent }
        switch name {
        case "Read":
            return file.map { "Read \($0)" } ?? "Read a file"
        case "Edit", "MultiEdit", "NotebookEdit":
            let edits = (input["edits"] as? [[String: Any]]) ?? [input]
            let added = edits.reduce(0) { $0 + lineCount($1["new_string"] ?? $1["new_source"]) }
            let removed = edits.reduce(0) { $0 + lineCount($1["old_string"]) }
            return "Edited \(file ?? "a file") +\(added) −\(removed)"
        case "Write":
            return file.map { "Wrote \($0)" } ?? "Wrote a file"
        case "Bash":
            let description = oneLine(input["description"])
            let command = oneLine(input["command"])
            if !description.isEmpty { return "Ran \(description)" }
            return command.isEmpty ? "Ran a command" : "Ran \(command.count > maxCommandCharacters ? String(command.prefix(maxCommandCharacters)) + "…" : command)"
        case "Grep", "Glob":
            let pattern = oneLine(input["pattern"])
            return pattern.isEmpty ? "Searched" : "Searched for \(pattern)"
        case "Agent", "Task":
            let description = oneLine(input["description"])
            return description.isEmpty ? "Started a helper" : "Started a helper: \(description)"
        default:
            guard name.hasPrefix("mcp__") else { return name }
            let parts = name.dropFirst(5).components(separatedBy: "__")
            guard parts.count >= 2, !parts[0].isEmpty else { return name }
            return "\(parts[0]) · \(parts.dropFirst().joined(separator: "__"))"
        }
    }

    private static func lineCount(_ value: Any?) -> Int {
        guard let text = value as? String, !text.isEmpty else { return 0 }
        return text.components(separatedBy: "\n").count
    }

    private static func oneLine(_ value: Any?) -> String {
        ((value as? String) ?? "").replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }
}
