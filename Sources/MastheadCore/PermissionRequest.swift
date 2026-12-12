import Foundation

/// What Claude Code sends on stdin to a `PermissionRequest` hook.
public struct PermissionRequestPayload: Decodable, Equatable, Sendable {
    public let sessionId: String
    public let transcriptPath: String?
    public let cwd: String?
    public let permissionMode: String?
    public let hookEventName: String?
    public let toolName: String
    public let toolInput: JSONValue?
    /// Rules Claude Code offers to save ("don't ask again"); Masthead's "Always allow" sends them back.
    public let permissionSuggestions: [JSONValue]?

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case transcriptPath = "transcript_path"
        case cwd
        case permissionMode = "permission_mode"
        case hookEventName = "hook_event_name"
        case toolName = "tool_name"
        case toolInput = "tool_input"
        case permissionSuggestions = "permission_suggestions"
    }

    public static func decode(_ text: String) throws -> PermissionRequestPayload {
        try JSONDecoder().decode(PermissionRequestPayload.self, from: Data(text.utf8))
    }

    /// The folder name the session runs in, e.g. "api-service".
    public var projectName: String {
        guard let cwd, !cwd.isEmpty else { return "unknown project" }
        return URL(fileURLWithPath: cwd).lastPathComponent
    }

    /// A hint of how risky the request looks, for the card's label.
    public var risk: RiskAssessment {
        RiskAssessor.assess(toolName: toolName, toolInput: toolInput, cwd: cwd)
    }

    /// The short text the notch card shows for this request.
    public var summary: ApprovalSummary {
        let input = toolInput
        switch toolName {
        case "Bash":
            // Claude Code sends the command as text; Codex may send a list of words.
            return ApprovalSummary(title: "Run a command", detail: CommandText.from(input) ?? "", note: input?["description"]?.stringValue)
        case "Edit", "MultiEdit":
            return ApprovalSummary(title: "Edit a file", detail: displayPath(input?["file_path"]?.stringValue), note: nil)
        case "Write":
            return ApprovalSummary(title: "Write a file", detail: displayPath(input?["file_path"]?.stringValue), note: nil)
        case "NotebookEdit":
            return ApprovalSummary(title: "Edit a notebook", detail: displayPath(input?["notebook_path"]?.stringValue), note: nil)
        case "WebFetch":
            return ApprovalSummary(title: "Fetch a web page", detail: input?["url"]?.stringValue ?? "", note: nil)
        case "Glob":
            return ApprovalSummary(title: "Find files", detail: input?["pattern"]?.stringValue ?? "", note: input?["path"]?.stringValue.map { "In \(displayPath($0))" })
        case "Grep":
            return ApprovalSummary(title: "Search in files", detail: input?["pattern"]?.stringValue ?? "", note: input?["path"]?.stringValue.map { "In \(displayPath($0))" })
        case ClaudeQuestions.toolName:
            return ApprovalSummary(title: "Answer a question", detail: ClaudeQuestions.parse(input)?.first?.question ?? "", note: nil)
        case "Task", "Agent":
            return .fields(title: "Start an agent", input, first: ["description", "subagent_type", "prompt"])
        case "WebSearch":
            return .fields(title: "Search the web", input, first: ["query"])
        case "Skill":
            return .fields(title: "Use a skill", input, first: ["skill", "command", "args"])
        default:
            // A shell tool under another name (Codex has several): its command is the thing to read.
            if !toolName.hasPrefix("mcp__"), let command = CommandText.from(input) {
                return ApprovalSummary(title: "Run a command", detail: command, note: input?["description"]?.stringValue)
            }
            return .fields(title: Self.toolTitle(toolName), input, first: ["command", "cmd", "description", "message", "title", "query", "url", "path"])
        }
    }

    /// "Use X" for a tool without its own wording; an MCP tool ("mcp__server__tool") as "server · tool".
    static func toolTitle(_ toolName: String) -> String {
        let parts = toolName.components(separatedBy: "__")
        guard parts.count >= 3, parts[0] == "mcp" else { return "Use \(toolName)" }
        let tool = parts.dropFirst(2).joined(separator: "__").replacingOccurrences(of: "_", with: " ")
        // Connectors are named by an id like "1a59c906-04da-…"; that says nothing.
        let server = parts[1].range(of: "^[0-9a-f]{8}-", options: .regularExpression) != nil ? "Connector" : parts[1]
        return "\(server) · \(tool)"
    }
}

extension PermissionRequestPayload {
    /// A path as the card shows it: relative inside the project, with ~ for the home folder elsewhere.
    func displayPath(_ path: String?, home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> String {
        guard let path, !path.isEmpty else { return "" }
        if let cwd, !cwd.isEmpty {
            let folder = cwd.hasSuffix("/") ? cwd : cwd + "/"
            if path.hasPrefix(folder) { return String(path.dropFirst(folder.count)) }
        }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}

public struct ApprovalSummary: Equatable, Sendable {
    /// One line of a tool's input, e.g. "query: swift concurrency".
    public struct Field: Equatable, Sendable {
        public let name: String
        public let value: String

        public init(name: String, value: String) {
            self.name = name
            self.value = value
        }
    }

    public static let maxFields = 6

    /// Every line of the input, for the unfolded card. `fields` is the first few of these.
    public let allFields: [Field]

    public let title: String
    /// A command, path or URL, shown as code. Also the one-line text for logs and the session row.
    public let detail: String
    public let note: String?
    /// For tools without their own wording: the input as readable lines instead of raw JSON.
    public let fields: [Field]
    /// Fields left out after `maxFields`.
    public let moreFields: Int

    public init(title: String, detail: String, note: String?, fields: [Field] = [], moreFields: Int = 0, allFields: [Field]? = nil) {
        self.title = title
        self.detail = detail
        self.note = note
        self.fields = fields
        self.moreFields = moreFields
        self.allFields = allFields ?? fields
    }

    /// The input's top-level values as lines, the names in `first` leading, the rest alphabetical.
    public static func fields(title: String, _ input: JSONValue?, first: [String] = []) -> ApprovalSummary {
        guard case .object(let object)? = input else {
            return ApprovalSummary(title: title, detail: input.map(\.compactText) ?? "", note: nil)
        }
        let order = first.filter { object[$0] != nil } + object.keys.filter { !first.contains($0) }.sorted()
        let all = order.compactMap { key -> Field? in
            guard let value = object[key], let text = readable(value), !text.isEmpty else { return nil }
            return Field(name: key.replacingOccurrences(of: "_", with: " "), value: text)
        }
        let shown = Array(all.prefix(maxFields))
        let detail = shown.first.map { String($0.value.split(whereSeparator: \.isNewline).first ?? "") } ?? ""
        return ApprovalSummary(title: title, detail: detail, note: nil, fields: shown, moreFields: all.count - shown.count, allFields: all)
    }

    static func readable(_ value: JSONValue) -> String? {
        switch value {
        case .string(let text): return text.trimmingCharacters(in: .whitespacesAndNewlines)
        case .number(let number): return number == number.rounded() && abs(number) < 1e15 ? String(number.wholeNumber) : String(number)
        case .bool(let flag): return flag ? "yes" : "no"
        case .null: return nil
        case .array(let items):
            let texts = items.compactMap { item -> String? in if case .string(let text) = item { return text } else { return nil } }
            return texts.count == items.count ? texts.joined(separator: ", ") : value.compactText
        case .object: return value.compactText
        }
    }
}

/// How much of a request the folded card shows. The card cuts long text to a few rows; these say, from the text
/// alone, whether something would be cut, so the card can say so and Allow can wait until all of it was shown.
/// The widths are a little under what really fits, so a request is never called complete when it isn't.
public enum CardText {
    /// Rows of a command (12 pt monospaced) and how many characters fit on one.
    public static let commandRows = 6
    public static let commandWidth = 54
    /// Rows of one line of a tool's input, and of one line of a diff (11 pt monospaced).
    public static let fieldRows = 3
    public static let fieldWidth = 42
    public static let diffLines = 14
    public static let diffRows = 4
    public static let diffWidth = 56
    /// Lines of a plan, and of the "Always" rule under the request.
    public static let planLines = 16
    public static let planWidth = 60
    public static let ruleRows = 2
    public static let ruleWidth = 62

    /// The rows the text takes when each line wraps at `width` characters. An empty line is still a row.
    public static func rows(_ text: String, width: Int) -> Int {
        guard width > 0 else { return 0 }
        return text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).reduce(0) { $0 + max(1, ($1.count + width - 1) / width) }
    }

    public static func isCut(_ text: String, rows limit: Int, width: Int) -> Bool {
        rows(text, width: width) > limit
    }

    /// Characters that draw nothing or turn the text around; a command can hide in them.
    public static func hasHiddenCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x00...0x08, 0x0B...0x1F, 0x7F, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2069, 0xFEFF: return true
            default: return false
            }
        }
    }

    /// The same text with those characters drawn as ␣-style marks, so they can be seen and nothing runs backwards.
    public static func visible(_ text: String) -> String {
        guard hasHiddenCharacters(text) else { return text }
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x00...0x08, 0x0B...0x1F, 0x7F, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2069, 0xFEFF:
                result.append(contentsOf: "⟨U+\(String(scalar.value, radix: 16, uppercase: true))⟩".unicodeScalars)
            default:
                result.append(scalar)
            }
        }
        return String(result)
    }
}

extension PermissionRequestPayload {
    /// True when the folded card would leave part of this request out: a long command, long or many input lines,
    /// a long diff or plan, or a rule too long for its line.
    public func isCutOnCard(summary: ApprovalSummary, diff: [DiffLine]?, plan: String?, alwaysText: String?) -> Bool {
        if let alwaysText, CardText.isCut(alwaysText, rows: CardText.ruleRows, width: CardText.ruleWidth) { return true }
        if let diff, diff.count > CardText.diffLines || diff.contains(where: { CardText.isCut($0.text, rows: CardText.diffRows, width: CardText.diffWidth) }) {
            return true
        }
        if let plan {
            let lines = plan.components(separatedBy: "\n")
            return lines.count > CardText.planLines || CardText.isCut(plan, rows: CardText.planLines, width: CardText.planWidth)
        }
        if !summary.fields.isEmpty {
            return summary.moreFields > 0 || summary.fields.contains { CardText.isCut($0.value, rows: CardText.fieldRows, width: CardText.fieldWidth) }
        }
        return CardText.isCut(summary.detail, rows: CardText.commandRows, width: CardText.commandWidth)
    }
}
