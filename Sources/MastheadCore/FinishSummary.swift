import Foundation

/// What a session really did in its last turn, read from its transcript: files changed and whether tests ran and passed.
public struct FinishSummary: Equatable, Sendable {
    /// The last test run of the turn.
    public struct TestRun: Equatable, Sendable {
        public var command: String
        public var passed: Bool
    }

    /// How many different files were edited or written since the last prompt.
    public var filesChanged = 0
    public var tests: TestRun?
    /// A file was changed after the last test run, so the tests did not see the final code.
    public var editedAfterTests = false

    public init(filesChanged: Int = 0, tests: TestRun? = nil, editedAfterTests: Bool = false) {
        self.filesChanged = filesChanged
        self.tests = tests
        self.editedAfterTests = editedAfterTests
    }

    /// "6 files changed · tests pass". Nil when nothing was changed and no tests ran.
    public var line: String? {
        guard filesChanged > 0 || tests != nil else { return nil }
        let files = filesChanged == 0 ? "no files changed" : "\(filesChanged) file\(filesChanged == 1 ? "" : "s") changed"
        guard let tests else { return files + " · tests not run" }
        if editedAfterTests { return files + " · tests \(tests.passed ? "passed" : "failed") before the last edit" }
        return files + " · tests \(tests.passed ? "pass" : "failed")"
    }

    public static let editTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]

    /// The file an edit tool changes.
    public static func editedPath(tool: String, input: [String: Any]) -> String? {
        guard editTools.contains(tool) else { return nil }
        return (input["file_path"] as? String) ?? (input["notebook_path"] as? String)
    }

    /// True for a shell command that runs a test suite: npm test, pytest, go test, swift test, a self-test…
    public static func isTestRun(_ command: String) -> Bool {
        if command.contains("selftest") { return true }
        let pattern = #"(^|[^A-Za-z0-9_.-])(npm (run )?test|yarn test|pnpm test|jest|vitest|pytest|go test|cargo test|swift test|rspec|mvn test|gradlew? test)($|[^A-Za-z0-9_.-])"#
        return command.range(of: pattern, options: .regularExpression) != nil
    }

    /// Reads the end of a Claude Code transcript and sums up what came after the last real prompt of the main conversation.
    /// `fromStart` is false when `data` is the end of a longer file: its first, cut-off line is then skipped.
    public static func read(_ data: Data, fromStart: Bool) -> FinishSummary {
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        if !fromStart, !lines.isEmpty { lines.removeFirst() }
        var summary = FinishSummary()
        var files: Set<String> = []
        var edits: [String: String] = [:]
        var testId: String?
        for line in lines {
            guard let entry = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  entry["isSidechain"] as? Bool != true, entry["isMeta"] as? Bool != true,
                  let type = entry["type"] as? String, type == "user" || type == "assistant",
                  let message = entry["message"] as? [String: Any] else { continue }
            let blocks = message["content"] as? [[String: Any]] ?? []
            if type == "user" {
                let isPrompt = message["content"] is String || blocks.contains { $0["type"] as? String == "text" }
                if isPrompt {
                    summary = FinishSummary()
                    files = []
                    edits = [:]
                    testId = nil
                    continue
                }
                for block in blocks where block["type"] as? String == "tool_result" {
                    guard let id = block["tool_use_id"] as? String else { continue }
                    let failed = block["is_error"] as? Bool == true
                    if id == testId {
                        summary.tests?.passed = !failed
                    } else if let path = edits.removeValue(forKey: id), !failed {
                        files.insert(path)
                        if summary.tests != nil { summary.editedAfterTests = true }
                    }
                }
            } else {
                for block in blocks where block["type"] as? String == "tool_use" {
                    guard let id = block["id"] as? String, let name = block["name"] as? String, let input = block["input"] as? [String: Any] else { continue }
                    if let path = editedPath(tool: name, input: input) {
                        edits[id] = path
                    } else if name == "Bash", let command = input["command"] as? String, isTestRun(command) {
                        testId = id
                        summary.tests = TestRun(command: command, passed: false)
                        summary.editedAfterTests = false
                    }
                }
            }
        }
        summary.filesChanged = files.count
        return summary
    }
}
