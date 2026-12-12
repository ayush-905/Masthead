import Foundation

public struct DiffLine: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case same
        case removed
        case added
        /// A run of unchanged lines folded away; the text says how many.
        case skipped
    }

    public let kind: Kind
    public let text: String

    public init(_ kind: Kind, _ text: String) {
        self.kind = kind
        self.text = text
    }
}

/// A plain line diff for the approval card and the setup preview.
public enum LineDiff {
    /// Above this many line pairs (after trimming the shared start and end) the middle is shown as all removed, all added.
    static let maxCells = 4_000_000

    public static func diff(old: String, new: String) -> [DiffLine] {
        diff(oldLines: lines(old), newLines: lines(new))
    }

    public static func diff(oldLines a: [String], newLines b: [String]) -> [DiffLine] {
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }

        let oldMiddle = Array(a[prefix..<(a.count - suffix)])
        let newMiddle = Array(b[prefix..<(b.count - suffix)])
        var result = a[0..<prefix].map { DiffLine(.same, $0) }
        result += middle(oldMiddle, newMiddle)
        result += a[(a.count - suffix)...].map { DiffLine(.same, $0) }
        return result
    }

    /// Longest-common-subsequence diff of the part that differs.
    private static func middle(_ a: [String], _ b: [String]) -> [DiffLine] {
        if a.isEmpty { return b.map { DiffLine(.added, $0) } }
        if b.isEmpty { return a.map { DiffLine(.removed, $0) } }
        guard a.count * b.count <= maxCells else {
            return a.map { DiffLine(.removed, $0) } + b.map { DiffLine(.added, $0) }
        }
        let width = b.count + 1
        var table = [Int32](repeating: 0, count: (a.count + 1) * width)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i * width + j] = a[i] == b[j]
                    ? table[(i + 1) * width + j + 1] + 1
                    : max(table[(i + 1) * width + j], table[i * width + j + 1])
            }
        }
        var result: [DiffLine] = []
        var i = 0
        var j = 0
        while i < a.count, j < b.count {
            if a[i] == b[j] {
                result.append(DiffLine(.same, a[i]))
                i += 1
                j += 1
            } else if table[(i + 1) * width + j] >= table[i * width + j + 1] {
                result.append(DiffLine(.removed, a[i]))
                i += 1
            } else {
                result.append(DiffLine(.added, b[j]))
                j += 1
            }
        }
        result += a[i...].map { DiffLine(.removed, $0) }
        result += b[j...].map { DiffLine(.added, $0) }
        return result
    }

    /// Folds long unchanged runs, keeping `context` lines around each change.
    public static func collapse(_ lines: [DiffLine], context: Int = 2) -> [DiffLine] {
        guard lines.contains(where: { $0.kind != .same }) else { return lines }
        var keep = [Bool](repeating: false, count: lines.count)
        for (index, line) in lines.enumerated() where line.kind != .same {
            for near in max(0, index - context)...min(lines.count - 1, index + context) { keep[near] = true }
        }
        var result: [DiffLine] = []
        var hidden = 0
        for (index, line) in lines.enumerated() {
            if keep[index] {
                if hidden > 0 {
                    result.append(DiffLine(.skipped, "\(hidden) unchanged line\(hidden == 1 ? "" : "s")"))
                    hidden = 0
                }
                result.append(line)
            } else {
                hidden += 1
            }
        }
        if hidden > 0 { result.append(DiffLine(.skipped, "\(hidden) unchanged line\(hidden == 1 ? "" : "s")")) }
        return result
    }

    /// The diff an approval card shows for a file tool, or nil for other tools.
    /// `readFile` returns a file's current text, or nil if it doesn't exist (or is too big to show).
    public static func forTool(name: String, input: JSONValue?, readFile: (String) -> String?) -> [DiffLine]? {
        guard let input else { return nil }
        switch name {
        case "Edit":
            return diff(old: input["old_string"]?.stringValue ?? "", new: input["new_string"]?.stringValue ?? "")
        case "MultiEdit":
            guard case .array(let edits)? = input["edits"] else { return nil }
            var result: [DiffLine] = []
            for (offset, edit) in edits.enumerated() {
                if edits.count > 1 { result.append(DiffLine(.skipped, "Change \(offset + 1) of \(edits.count)")) }
                result += diff(old: edit["old_string"]?.stringValue ?? "", new: edit["new_string"]?.stringValue ?? "")
            }
            return result
        case "Write":
            let content = input["content"]?.stringValue ?? ""
            let path = input["file_path"]?.stringValue ?? ""
            if let existing = readFile(path) { return diff(old: existing, new: content) }
            return lines(content).map { DiffLine(.added, $0) }
        case "NotebookEdit":
            return lines(input["new_source"]?.stringValue ?? "").map { DiffLine(.added, $0) }
        default:
            return nil
        }
    }

    static func lines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var parts = text.components(separatedBy: "\n")
        if parts.last == "" { parts.removeLast() }
        return parts
    }
}
