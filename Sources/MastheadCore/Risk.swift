import Foundation

public enum RiskLevel: Int, Comparable, Codable, Sendable {
    case low
    case medium
    case high

    public static func < (lhs: RiskLevel, rhs: RiskLevel) -> Bool { lhs.rawValue < rhs.rawValue }

    public var label: String {
        switch self {
        case .low: return "Low risk"
        case .medium: return "Check this"
        case .high: return "Risky"
        }
    }
}

public struct RiskAssessment: Equatable, Sendable {
    public let level: RiskLevel
    public let reason: String

    public init(_ level: RiskLevel, _ reason: String) {
        self.level = level
        self.reason = reason
    }
}

/// A quick label for a permission request. It is a hint for the eye, not a security boundary: it reads the command
/// text, looks inside the usual wrappers (sh -c, eval, xargs, find -exec, inline code) and can still be fooled by
/// anything clever. A command with no label is not a safe command; read it.
public enum RiskAssessor {
    public static func assess(toolName: String, toolInput: JSONValue?, cwd: String?) -> RiskAssessment {
        switch toolName {
        case "Bash":
            // Claude Code sends text; Codex may send a list of words.
            return assessCommand(CommandText.from(toolInput) ?? "")
        case "Edit", "MultiEdit", "Write", "NotebookEdit":
            let path = toolInput?["file_path"]?.stringValue ?? toolInput?["notebook_path"]?.stringValue ?? ""
            return assessFile(path, cwd: cwd)
        case "WebFetch", "WebSearch":
            return RiskAssessment(.low, "Reads from the web")
        default:
            let base = toolName.hasPrefix("mcp__") ? RiskAssessment(.medium, "A tool from an MCP server") : RiskAssessment(.low, "")
            // A tool that carries a command of its own (a shell tool under another name, a shell MCP server) is
            // judged by that command too.
            guard let command = CommandText.from(toolInput) else { return base }
            let inner = assessCommand(command)
            return inner.level > base.level ? inner : base
        }
    }

    // MARK: Commands

    private struct Rule {
        let level: RiskLevel
        let reason: String
        let test: ([String], String) -> Bool
    }

    /// Checked in order for each part of a command line; the riskiest part wins.
    private static let rules: [Rule] = [
        Rule(level: .high, reason: "Runs as root") { words, _ in words.first == "sudo" || words.first == "doas" },
        Rule(level: .high, reason: "Deletes files recursively") { words, _ in
            words.first == "rm" && words.dropFirst().contains {
                $0 == "--recursive" || ($0.hasPrefix("-") && !$0.hasPrefix("--") && ($0.contains("r") || $0.contains("R")))
            }
        },
        Rule(level: .high, reason: "Deletes files recursively") { words, _ in words.first == "find" && words.contains("-delete") },
        Rule(level: .high, reason: "Runs a program through git settings") { words, _ in
            // git -c alias.x='!cmd' x, -c core.sshCommand=…, -c core.pager=…: git runs what the setting names.
            guard words.first == "git" else { return false }
            let runs = ["alias.", "core.sshcommand", "core.pager", "core.editor", "core.fsmonitor", "core.hookspath", "core.gitproxy",
                        "diff.external", "credential.helper", "sequence.editor", "gpg.program", "filter.", "protocol.ext.", "uploadpack."]
            return words.contains { word in
                let lower = word.lowercased()
                return lower.contains("=") && runs.contains { lower.hasPrefix($0) || lower.hasPrefix("--config-env=" + $0) }
            }
        },
        Rule(level: .high, reason: "Inline code that deletes files or runs commands") { words, _ in
            guard let code = inlineCode(words)?.lowercased() else { return false }
            return dangerousInCode.contains { code.contains($0) }
        },
        Rule(level: .high, reason: "Changes Masthead's own settings") { words, line in
            // The Touch ID switch and the Codex rules live there: an agent must not turn them off quietly.
            // The settings saved under the old name count too: they are read once, when Masthead first starts.
            words.first == "defaults" && ["masthead", LegacyName.serverName].contains { line.lowercased().contains($0) }
                && words.contains { ["write", "delete", "import", "rename"].contains($0) }
        },
        Rule(level: .high, reason: "Rewrites history on the remote") { words, _ in
            isGit(words, "push") && words.contains { ["--force", "-f", "--force-with-lease", "--mirror", "--delete"].contains($0) || $0.hasPrefix("+") }
        },
        Rule(level: .high, reason: "Throws away local changes") { words, _ in
            (isGit(words, "reset") && words.contains("--hard")) || (isGit(words, "clean") && words.contains { $0.hasPrefix("-") && $0.contains("f") })
                || (isGit(words, "checkout") && words.contains(".")) || (isGit(words, "restore") && words.contains("."))
                || (isGit(words, "branch") && words.contains("-D")) || (isGit(words, "stash") && (words.contains("drop") || words.contains("clear")))
        },
        Rule(level: .high, reason: "Runs a downloaded script") { _, line in
            let lower = line.lowercased()
            let runners = ["sh", "bash", "zsh", "dash", "sudo", "python", "python3", "node", "perl", "ruby", "osascript"]
            return (lower.contains("curl") || lower.contains("wget")) && runners.contains { lower.contains("| " + $0) || lower.contains("|" + $0) }
        },
        Rule(level: .high, reason: "Publishes a package") { words, _ in
            ["npm", "yarn", "pnpm", "cargo", "twine", "gem"].contains(words.first ?? "") && words.contains { ["publish", "push", "upload"].contains($0) }
        },
        Rule(level: .high, reason: "Changes live infrastructure") { words, _ in
            (words.first == "terraform" && words.contains { ["apply", "destroy"].contains($0) })
                || (words.first == "kubectl" && words.contains { ["delete", "apply", "drain", "scale"].contains($0) })
                || (words.first == "helm" && words.contains { ["install", "upgrade", "uninstall", "delete"].contains($0) })
                || (words.first == "aws" && words.contains { $0.hasPrefix("delete") || $0 == "rm" || $0 == "terminate-instances" })
                || (words.first == "gh" && words.contains("delete"))
        },
        Rule(level: .high, reason: "Deletes database data") { _, line in
            let upper = line.uppercased()
            return ["DROP TABLE", "DROP DATABASE", "DROP SCHEMA", "TRUNCATE ", "FLUSHALL", "FLUSHDB"].contains { upper.contains($0) }
                || (upper.contains("DELETE FROM") && !upper.contains("WHERE"))
        },
        Rule(level: .high, reason: "Erases a disk or the system") { words, _ in
            ["dd", "mkfs", "diskutil", "shutdown", "reboot", "halt", "launchctl", "csrutil", "nvram"].contains(words.first ?? "")
                || (words.first == "chmod" && words.contains("777") && words.contains { $0.hasPrefix("-") && $0.contains("R") })
                || (words.first == "crontab" && words.contains("-r"))
        },
        Rule(level: .medium, reason: "Deletes or moves files") { words, _ in ["rm", "rmdir", "mv", "unlink", "shred"].contains(words.first ?? "") },
        Rule(level: .medium, reason: "Runs inline code") { words, _ in inlineCode(words) != nil },
        Rule(level: .medium, reason: "Changes an app's settings") { words, _ in
            words.first == "defaults" && words.contains { ["write", "delete", "import", "rename"].contains($0) }
        },
        Rule(level: .medium, reason: "Changes the git remote or history") { words, _ in
            ["push", "commit", "merge", "rebase", "reset", "checkout", "switch", "cherry-pick", "revert", "tag", "am", "pull"].contains { isGit(words, $0) }
        },
        Rule(level: .medium, reason: "Installs software") { words, _ in
            let tool = words.first ?? ""
            let installers = ["npm", "yarn", "pnpm", "bun", "pip", "pip3", "brew", "gem", "cargo", "go", "apt", "apt-get", "port", "uv", "poetry"]
            return installers.contains(tool) && words.contains { ["install", "i", "add", "upgrade", "update", "get", "uninstall", "remove"].contains($0) }
                || tool == "npx" || tool == "bunx" || tool == "pipx"
        },
        Rule(level: .medium, reason: "Talks to the network") { words, _ in
            ["curl", "wget", "ssh", "scp", "rsync", "sftp", "ftp", "nc", "telnet"].contains(words.first ?? "")
        },
        Rule(level: .medium, reason: "Changes a database or container") { words, _ in
            ["psql", "mysql", "mongosh", "mongo", "redis-cli", "sqlite3", "docker", "docker-compose", "podman"].contains(words.first ?? "")
        },
        Rule(level: .medium, reason: "Stops processes or changes permissions") { words, _ in
            ["kill", "killall", "pkill", "chmod", "chown", "chgrp", "xattr"].contains(words.first ?? "")
        },
        Rule(level: .medium, reason: "Edits files in place") { words, line in
            (words.first == "sed" && words.contains { $0.hasPrefix("-i") }) || line.contains(" > ") || line.contains(" >> ") || words.first == "tee"
        },
    ]

    public static func assessCommand(_ command: String) -> RiskAssessment {
        assessCommand(command, depth: 0)
    }

    /// How far to look inside wrappers that wrap wrappers: sh -c "sh -c '…'".
    private static let maxDepth = 4

    private static func assessCommand(_ command: String, depth: Int) -> RiskAssessment {
        var worst = RiskAssessment(.low, "")
        for part in splitCommand(command) {
            let found = assess(words: shellWords(part), line: part, depth: depth)
            if found.level > worst.level { worst = found }
        }
        return worst
    }

    /// One command, already split into words: the rules, then whatever command it hands on to.
    private static func assess(words raw: [String], line: String, depth: Int) -> RiskAssessment {
        let words = stripped(raw)
        var worst = RiskAssessment(.low, "")
        for rule in rules where rule.level > worst.level && rule.test(words, line) {
            worst = RiskAssessment(rule.level, rule.reason)
        }
        guard depth < maxDepth else { return worst }
        for nested in nestedCommands(words) {
            let found: RiskAssessment
            switch nested {
            case .line(let text): found = assessCommand(text, depth: depth + 1)
            case .words(let list): found = assess(words: list, line: list.joined(separator: " "), depth: depth + 1)
            }
            if found.level > worst.level { worst = found }
        }
        return worst
    }

    /// Splits "a && b | c; d" into its parts, so "cd x && rm -rf y" is judged by its worst part.
    /// The whole line comes last as well, for rules that span a pipe such as "curl … | sh".
    static func splitCommand(_ command: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var quote: Character?
        for character in command {
            if let open = quote {
                if character == open { quote = nil }
                current.append(character)
            } else if character == "'" || character == "\"" {
                quote = character
                current.append(character)
            } else if character == ";" || character == "\n" || character == "\r" || character == "&" || character == "|" || character == "(" || character == ")" {
                parts.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        parts.append(current)
        let trimmed = parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let whole = command.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == [whole] ? trimmed : trimmed + [command]
    }

    /// The words of a command line the way a shell reads them: quotes and backslashes are taken off, so `\rm`,
    /// 'rm' and "rm" are all rm, and a quoted argument stays one word.
    public static func shellWords(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        var started = false
        var quote: Character?
        var escaped = false
        for character in text {
            if escaped {
                current.append(character)
                escaped = false
            } else if let open = quote {
                if character == open {
                    quote = nil
                } else if character == "\\" && open == "\"" {
                    escaped = true
                } else {
                    current.append(character)
                }
            } else if character == "\\" {
                escaped = true
                started = true
            } else if character == "'" || character == "\"" {
                quote = character
                started = true
            } else if character == " " || character == "\t" || character == "\n" || character == "\r" {
                if started { words.append(current) }
                current = ""
                started = false
            } else {
                current.append(character)
                started = true
            }
        }
        if started { words.append(current) }
        return words
    }

    /// Words that only change how the next command runs; the command after them is the one that counts.
    static let wrappers: Set<String> = ["env", "time", "nohup", "command", "exec", "nice", "builtin", "timeout", "caffeinate", "stdbuf", "noglob", "nocorrect"]

    /// The words of one command part, without leading `env X=1`, `time` or `nohup` (and their own options), and
    /// without the path on the program.
    public static func strippedWords(_ part: String) -> [String] {
        stripped(shellWords(part))
    }

    static func stripped(_ raw: [String]) -> [String] {
        var words = raw
        while let first = words.first {
            if wrappers.contains((first as NSString).lastPathComponent) {
                words.removeFirst()
                // The wrapper's own options and numbers: nice -n 10, timeout 30s, env -i.
                while let next = words.first, next.hasPrefix("-") || Double(next) != nil || (next.count > 1 && "smhd".contains(next.last!) && Double(next.dropLast()) != nil) {
                    words.removeFirst()
                }
            } else if first.contains("="), !first.hasPrefix("-"), first.first.map({ $0.isLetter || $0 == "_" }) == true {
                words.removeFirst()
            } else {
                break
            }
        }
        if let first = words.first, first.contains("/") {
            words[0] = (first as NSString).lastPathComponent
        }
        return words
    }

    // MARK: Commands inside commands

    private enum Nested {
        /// Command text still to be split and read: sh -c "a && b".
        case line(String)
        /// A command already in words: what xargs or find -exec runs.
        case words([String])
    }

    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "fish", "csh", "tcsh"]
    /// Programs that run code given on the command line, and the options that carry it.
    static let interpreters: Set<String> = ["python", "python2", "python3", "pypy", "pypy3", "node", "nodejs", "deno", "bun", "ruby", "perl", "php",
                                            "lua", "osascript", "swift", "awk", "gawk", "tclsh"]
    /// In inline code these mean files go or another command runs. A hint, like everything here.
    static let dangerousInCode = ["rm -", "rmtree", "unlink", "os.remove", "removeitem", "fs.rm", "rmsync", "fileutils.rm", "sudo", "do shell script",
                                  "os.system", "subprocess", "child_process", "execsync", "system(", "popen", "exec(", "spawn"]

    /// What the command hands on to run: the text after sh -c or eval, the command xargs, find -exec, sudo or
    /// watch is given.
    private static func nestedCommands(_ words: [String]) -> [Nested] {
        guard let program = words.first else { return [] }
        let rest = Array(words.dropFirst())
        if shells.contains(program) {
            // -c, -lc, -ic…: the next word is a whole command line.
            guard let flag = rest.firstIndex(where: { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("c") }), flag + 1 < rest.count else { return [] }
            return [.line(rest[flag + 1])]
        }
        switch program {
        case "eval":
            return rest.isEmpty ? [] : [.line(rest.joined(separator: " "))]
        case "xargs":
            var arguments = rest[...]
            let takesValue: Set<String> = ["-n", "-I", "-P", "-L", "-s", "-E", "-d", "-a", "-J", "-R", "-S"]
            while let first = arguments.first, first.hasPrefix("-") {
                arguments = arguments.dropFirst()
                if takesValue.contains(first), !arguments.isEmpty { arguments = arguments.dropFirst() }
            }
            return arguments.isEmpty ? [] : [.words(Array(arguments))]
        case "find":
            var found: [Nested] = []
            var index = 0
            while index < rest.count {
                if ["-exec", "-execdir", "-ok", "-okdir"].contains(rest[index]) {
                    var end = index + 1
                    while end < rest.count, rest[end] != ";", rest[end] != "+" { end += 1 }
                    if end > index + 1 { found.append(.words(Array(rest[(index + 1)..<end]))) }
                    index = end
                }
                index += 1
            }
            return found
        case "sudo", "doas", "watch":
            let command = Array(rest.drop { $0.hasPrefix("-") })
            return command.isEmpty ? [] : [.words(command)]
        default:
            return []
        }
    }

    /// The code an interpreter is given on its command line (python -c, node -e, osascript -e, deno eval…), or nil.
    static func inlineCode(_ words: [String]) -> String? {
        guard let program = words.first, interpreters.contains(program) else { return nil }
        let rest = Array(words.dropFirst())
        if program == "awk" || program == "gawk" {
            // awk's program is its first plain argument; only one that runs commands matters here.
            let code = rest.first { !$0.hasPrefix("-") } ?? ""
            return code.contains("system(") || code.contains("| \"") || code.contains("|\"") ? code : nil
        }
        let exact: Set<String> = ["-c", "-e", "-E", "-r", "-p", "--eval", "--print", "--execute", "eval"]
        for (index, word) in rest.enumerated() {
            // perl -ne, ruby -pe: a bundle of single-letter options ending in e.
            let bundle = (program == "perl" || program == "ruby") && word.hasPrefix("-") && !word.hasPrefix("--") && word.hasSuffix("e")
            guard exact.contains(word) || bundle else { continue }
            return index + 1 < rest.count ? rest[index + 1] : ""
        }
        return nil
    }

    static func isGit(_ words: [String], _ subcommand: String) -> Bool {
        guard words.first == "git" else { return false }
        // Skip global options such as -C path or -c key=value.
        var index = 1
        while index < words.count, words[index].hasPrefix("-") {
            index += (words[index] == "-C" || words[index] == "-c") ? 2 : 1
        }
        return index < words.count && words[index] == subcommand
    }

    // MARK: Files

    private static let sensitiveNames: Set<String> = [
        ".env", ".envrc", ".npmrc", ".pypirc", ".netrc", ".zshrc", ".zshenv", ".zlogin", ".zlogout", ".bashrc", ".bash_profile", ".bash_login",
        ".bash_logout", ".profile", ".zprofile", "id_rsa", "id_ed25519", "credentials", "known_hosts", "authorized_keys", ".gitconfig",
    ]
    private static let sensitiveFolders = ["/.ssh/", "/.aws/", "/.gnupg/", "/.kube/", "/.git/", "/.claude/", "/.codex/", "/.config/fish/", "/.config/git/",
                                           "/Library/LaunchAgents/", "/Library/LaunchDaemons/", "/Library/Preferences/"]

    /// The path as the file system will read it: `~` opened up, a relative path placed in the session's folder,
    /// and every `..` taken out, so "project/../../.ssh/config" is judged as what it really is. Nothing is read
    /// from disk for this.
    static func normalizedPath(_ path: String, cwd: String?, home: String = NSHomeDirectory()) -> String {
        guard !path.isEmpty else { return path }
        var full = path
        if full == "~" || full.hasPrefix("~/") {
            full = home + full.dropFirst()
        } else if !full.hasPrefix("/"), let cwd, !cwd.isEmpty {
            full = (cwd as NSString).appendingPathComponent(full)
        }
        // By hand rather than with Foundation's standardizing, which asks the disk about links.
        var parts: [Substring] = []
        for part in full.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                if !parts.isEmpty { parts.removeLast() }
            } else {
                parts.append(part)
            }
        }
        return (full.hasPrefix("/") ? "/" : "") + parts.joined(separator: "/")
    }

    public static func assessFile(_ rawPath: String, cwd rawCwd: String?) -> RiskAssessment {
        let path = normalizedPath(rawPath, cwd: rawCwd)
        let cwd = rawCwd.map { $0.isEmpty ? $0 : normalizedPath($0, cwd: nil) }
        let name = (path as NSString).lastPathComponent
        if sensitiveNames.contains(name) || name.hasPrefix(".env.") || sensitiveFolders.contains(where: { path.contains($0) })
            || ["/etc/", "/private/etc/", "/usr/", "/System/", "/Library/"].contains(where: { path.hasPrefix($0) }) {
            return RiskAssessment(.high, "A secrets, settings or system file")
        }
        if let cwd, !cwd.isEmpty, !path.isEmpty {
            let folder = cwd.hasSuffix("/") ? cwd : cwd + "/"
            if !path.hasPrefix(folder) && path != cwd {
                return RiskAssessment(.medium, "Outside this project")
            }
        }
        return RiskAssessment(.low, "")
    }
}
