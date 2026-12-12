import Foundation

/// One of the questions in Claude Code's own AskUserQuestion tool (1 to 4 per call, each with a few options).
public struct ClaudeQuestion: Equatable, Sendable {
    public struct Option: Equatable, Sendable {
        public let label: String
        public let description: String?

        public init(label: String, description: String?) {
            self.label = label
            self.description = description
        }
    }

    public let question: String
    /// A short tag such as "Features", shown as a chip.
    public let header: String?
    public let multiSelect: Bool
    public let options: [Option]

    public init(question: String, header: String?, multiSelect: Bool, options: [Option]) {
        self.question = question
        self.header = header
        self.multiSelect = multiSelect
        self.options = options
    }
}

/// Answering Claude Code's AskUserQuestion from the notch. Claude Code asks permission for the tool; the answer goes
/// back as the tool's input with `answers` filled in (question text → chosen label), exactly as its own prompt does.
public enum ClaudeQuestions {
    public static let toolName = "AskUserQuestion"
    /// More than this many and the card sends the person to the app instead.
    public static let maxQuestions = 4

    /// The questions in the tool's input, or nil when it isn't that tool's shape.
    public static func parse(_ input: JSONValue?) -> [ClaudeQuestion]? {
        guard case .array(let items)? = input?["questions"], !items.isEmpty, items.count <= maxQuestions else { return nil }
        var questions: [ClaudeQuestion] = []
        for item in items {
            guard let text = item["question"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                  case .array(let rawOptions)? = item["options"], !rawOptions.isEmpty else { return nil }
            let options = rawOptions.compactMap { option -> ClaudeQuestion.Option? in
                guard let label = option["label"]?.stringValue, !label.isEmpty else { return nil }
                return ClaudeQuestion.Option(label: label, description: option["description"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 })
            }
            guard options.count == rawOptions.count else { return nil }
            var multi = false
            if case .bool(let value)? = item["multiSelect"] { multi = value }
            questions.append(ClaudeQuestion(question: text, header: item["header"]?.stringValue, multiSelect: multi, options: options))
        }
        // Answers are keyed by the question's text, so two identical questions can't both be answered.
        guard Set(questions.map(\.question)).count == questions.count else { return nil }
        return questions
    }

    /// One question's answer as Claude Code writes it: the label, or several labels joined with commas, then any
    /// words the person typed instead. Nil when nothing was picked or typed.
    public static func answerText(_ question: ClaudeQuestion, picks: [Int], other: String) -> String? {
        let typed = other.trimmingCharacters(in: .whitespacesAndNewlines)
        let labels = picks.sorted().filter { question.options.indices.contains($0) }.map { question.options[$0].label }
        if question.multiSelect {
            let parts = labels + (typed.isEmpty ? [] : [typed])
            return parts.isEmpty ? nil : parts.joined(separator: ",")
        }
        if !typed.isEmpty { return typed }
        return labels.first
    }

    /// The tool's input with the answers added, ready to send back with Allow.
    public static func answeredInput(_ input: JSONValue, answers: [String: String]) -> JSONValue {
        guard case .object(var object) = input else { return input }
        object["answers"] = .object(answers.mapValues { .string($0) })
        return .object(object)
    }
}

/// Reads a session's transcript (Claude Code's .jsonl file) to see whether a request the notch is showing was
/// answered somewhere else: in the terminal or in the Claude desktop app, which don't tell the hook.
public enum TranscriptProbe {
    /// The id of the newest call to this tool in these transcript lines, preferring one with exactly this input.
    public static func toolUseId(in data: Data, toolName: String, input: JSONValue?) -> String? {
        var newest: String?
        var newestMatching: String?
        for line in lines(of: data, containing: "\"\(toolName)\"") {
            guard let entry = try? JSONDecoder().decode(Entry.self, from: line), entry.type == "assistant" else { continue }
            for block in entry.message?.content ?? [] where block.type == "tool_use" && block.name == toolName {
                guard let id = block.id else { continue }
                newest = id
                if input == nil || block.input == input { newestMatching = id }
            }
        }
        return newestMatching ?? newest
    }

    /// True when these transcript lines hold that call's result: it was allowed, denied or answered elsewhere.
    public static func hasResult(in data: Data, toolUseId: String) -> Bool {
        for line in lines(of: data, containing: toolUseId) {
            guard let entry = try? JSONDecoder().decode(Entry.self, from: line), entry.type == "user" else { continue }
            if (entry.message?.content ?? []).contains(where: { $0.type == "tool_result" && $0.toolUseId == toolUseId }) { return true }
        }
        return false
    }

    /// Whole lines only, so a line still being written is left for the next look.
    public static func completeLength(of data: Data) -> Int {
        guard let last = data.lastIndex(of: 0x0A) else { return 0 }
        return data.distance(from: data.startIndex, to: last) + 1
    }

    private static func lines(of data: Data, containing needle: String) -> [Data] {
        let bytes = Data(needle.utf8)
        return data.split(separator: 0x0A).filter { $0.range(of: bytes) != nil }
    }

    private struct Entry: Decodable {
        let type: String?
        let message: Message?
    }

    private struct Message: Decodable {
        let content: [Block]?

        enum CodingKeys: String, CodingKey { case content }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // A plain text message has a string here; only block lists matter.
            content = try? container.decode([Block].self, forKey: .content)
        }
    }

    private struct Block: Decodable {
        let type: String?
        let id: String?
        let name: String?
        let input: JSONValue?
        let toolUseId: String?

        enum CodingKeys: String, CodingKey {
            case type, id, name, input
            case toolUseId = "tool_use_id"
        }
    }
}
