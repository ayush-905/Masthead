import MastheadCore
import Foundation

/// The Activity window's wording for requests and decisions.
func checkActivityText() {
    func entry(_ tool: String, _ detail: String, _ outcome: ActivityEntry.Outcome = .allowed, rule: String? = nil) -> ActivityEntry {
        ActivityEntry(date: Date(timeIntervalSince1970: 1_800_000_000), agent: "claude", sessionId: "s", project: "api-service",
                      toolName: tool, detail: detail, risk: .low, outcome: outcome, rule: rule)
    }
    check(entry("Bash", "npm run test -- --coverage\necho done").requestText == "Run a command · npm run test -- --coverage", "activity text: a command, its first line")
    check(entry("Edit", "src/modules/employees/employees.service.ts").requestText == "Edit a file · employees.service.ts", "activity text: an edit names the file")
    check(entry("Write", "~/notes/today.md").requestText == "Write a file · today.md", "activity text: a write names the file")
    check(entry("ExitPlanMode", "\n## Add pagination to the `employees` endpoint\n\n1. Read").requestText == "Plan · Add pagination to the employees endpoint", "activity text: a plan's heading without markdown marks")
    check(entry("ExitPlanMode", "---\n- **First** do this").requestText == "Plan · First do this", "activity text: a plan with no heading uses its first real line")
    check(entry("AskUserQuestion", "Which features should I add?").requestText == "Question · Which features should I add?", "activity text: a question")
    check(entry("mcp__masthead__notch_notify", "Build passed on main").requestText == "masthead · notch notify · Build passed on main", "activity text: an MCP tool as server and tool")
    check(entry("TodoWrite", "").requestText == "Use TodoWrite", "activity text: no detail, no dangling dot")
    check(entry("Bash", "ls").rawRequestText == "Bash: ls", "activity text: the tooltip keeps what was logged")

    check(entry("Bash", "ls", .allowed).decisionText == "Allowed" && entry("Bash", "ls", .denied).decisionText == "Denied", "activity text: allowed and denied")
    check(entry("Bash", "ls", .alwaysAllowed, rule: "Bash(ls:*)").decisionText == "Always allowed"
          && entry("Bash", "ls", .alwaysAllowed, rule: "Bash(ls:*)").decisionNote == "Saved: Bash(ls:*)", "activity text: always allowed, with the saved rule")
    check(entry("ExitPlanMode", "# P", .allowed).decisionText == "Approved" && entry("ExitPlanMode", "# P", .denied).decisionText == "Sent back", "activity text: a plan is approved or sent back")
    check(entry("AskUserQuestion", "Q?", .allowed).decisionText == "Answered" && entry("AskUserQuestion", "Q?", .denied).decisionText == "Dismissed", "activity text: a question is answered or dismissed")
    check(entry("AskUserQuestion", "Q?", .answeredElsewhere).decisionText == "Answered elsewhere" && entry("Bash", "ls", .leftToTerminal).decisionText == "Not answered here", "activity text: answered outside the notch")
    check(ActivityEntry.Outcome.allCases.allSatisfy { !entry("Bash", "ls", $0).decisionText.isEmpty }, "activity text: every stored outcome has words")
}
