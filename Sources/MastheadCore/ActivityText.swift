import Foundation

/// The Activity window's wording for a logged decision: the same plain names the notch cards use.
extension ActivityEntry {
    /// "Run a command · npm run test", "Plan · Add pagination", "masthead · notch notify · Build passed".
    public var requestText: String {
        let label = requestLabel
        let detail = requestDetail
        return detail.isEmpty ? label : "\(label) · \(detail)"
    }

    /// What was logged, untouched, for the row's tooltip.
    public var rawRequestText: String {
        detail.isEmpty ? toolName : "\(toolName): \(detail)"
    }

    /// "Allowed", "Sent back", "Answered"… in the words of the card's own buttons.
    public var decisionText: String {
        switch outcome {
        case .allowed: return isPlan ? "Approved" : isQuestion ? "Answered" : "Allowed"
        // A question card has no Deny: a denied question is one the person closed without answering.
        case .denied: return isPlan ? "Sent back" : isQuestion ? "Dismissed" : "Denied"
        case .alwaysAllowed: return "Always allowed"
        case .leftToTerminal: return "Not answered here"
        case .answeredElsewhere: return "Answered elsewhere"
        }
    }

    /// A line more for the tooltip, where the short word needs it.
    public var decisionNote: String? {
        switch outcome {
        case .alwaysAllowed: return rule.map { "Saved: \($0)" }
        case .allowed: return rule.map { "Allowed by \($0)" }
        case .leftToTerminal: return "The request went away before an answer in the notch: it timed out, or was answered in the terminal."
        case .answeredElsewhere: return "Answered in the Claude app or the terminal, or the session moved on."
        case .denied: return nil
        }
    }

    private var isPlan: Bool { toolName == "ExitPlanMode" }
    private var isQuestion: Bool { toolName == ClaudeQuestions.toolName }

    /// The card's title for the tool; a plan and a question get one word, since the detail says the rest.
    private var requestLabel: String {
        if isPlan { return "Plan" }
        if isQuestion { return "Question" }
        let payload = PermissionRequestPayload(sessionId: sessionId, transcriptPath: nil, cwd: nil, permissionMode: nil,
                                               hookEventName: nil, toolName: toolName, toolInput: nil, permissionSuggestions: nil)
        return payload.summary.title
    }

    /// One short line: a plan's first heading, a file's name, else the first line of what was logged.
    private var requestDetail: String {
        let lines = detail.split(whereSeparator: \.isNewline).map(String.init)
        if isPlan { return lines.lazy.map(Self.withoutMarkdown).first { !$0.isEmpty } ?? "" }
        let first = lines.lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        switch toolName {
        case "Edit", "MultiEdit", "Write", "NotebookEdit": return (first as NSString).lastPathComponent
        default: return first
        }
    }

    /// A line of markdown as plain words: no heading, list or quote marks in front, no bold or code marks inside.
    static func withoutMarkdown(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)
        text = text.replacingOccurrences(of: "^(#+|>+|[-*+]|\\d+[.)])\\s+", with: "", options: .regularExpression)
        for mark in ["**", "__", "`", "*"] { text = text.replacingOccurrences(of: mark, with: "") }
        // A rule ("---") or a bare heading mark is not a title.
        return text.trimmingCharacters(in: CharacterSet(charactersIn: "#-=_ "))
    }
}
