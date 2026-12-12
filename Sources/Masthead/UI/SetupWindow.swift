import AppKit
import MastheadCore
import SwiftUI

/// Installs, checks and removes the hooks in a Claude Code settings file. Every change is shown as a diff
/// first, and the file is copied to Backups before it is written.
@MainActor
final class SetupModel: ObservableObject {
    struct Preview {
        enum Action {
            case install
            case remove
            case restore(URL)
        }

        let title: String
        let action: Action
        let before: String?
        /// nil deletes the file (restoring to "there was no file").
        let after: String?
        let lines: [DiffLine]
    }

    /// Which file the window edits.
    enum Target: String, CaseIterable, Identifiable {
        case claude = "Claude Code"
        case codexHooks = "Codex hooks"
        case codexMCP = "Codex tools"
        case claudeApp = "Claude app chats"

        var id: String { rawValue }
    }

    /// Whether Masthead's MCP tools are registered with Claude Code (checked with `claude mcp get`).
    enum MCPState: Equatable {
        case checking
        case added
        case notAdded
        case noCLI
        case failed(String)
    }

    let hookPath: String
    @Published private(set) var target: Target = .claude
    @Published private(set) var claudeMCP: MCPState = .checking
    @Published private(set) var settingsPath: String
    @Published private(set) var problems: [ClaudeSettings.Problem] = []
    @Published private(set) var readError: String?
    @Published private(set) var latestBackup: URL?
    @Published var preview: Preview?
    @Published var notice: String?

    /// Called after every check, so the menu can flag problems.
    var onCheck: (([ClaudeSettings.Problem]) -> Void)?

    init(hookPath: String) {
        self.hookPath = hookPath
        settingsPath = ClaudeSettings.userSettingsPath
    }

    var isUserSettings: Bool { target == .claude && settingsPath == ClaudeSettings.userSettingsPath }

    func select(_ target: Target) {
        guard target != self.target else { return }
        self.target = target
        switch target {
        case .claude: settingsPath = ClaudeSettings.userSettingsPath
        case .codexHooks: settingsPath = CodexSettings.hooksPath
        case .codexMCP: settingsPath = CodexSettings.configPath
        case .claudeApp: settingsPath = ClaudeAppSettings.configPath
        }
        preview = nil
        notice = nil
        refresh()
    }
    var approvalsWork: Bool { readError == nil && !problems.contains { $0.breaksApprovals } }
    /// Every hook is missing: a fresh file rather than a broken install.
    var notSetUp: Bool {
        switch target {
        case .claude: return problems.filter { $0.message.hasSuffix("hook is missing.") }.count == ClaudeSettings.hooks.count
        case .codexHooks: return problems.filter { $0.message.hasSuffix("hook is missing.") }.count == CodexSettings.hooks.count
        case .codexMCP: return !problems.isEmpty
        case .claudeApp: return problems.contains { $0.message.hasSuffix("not in the Claude app's config.") }
        }
    }

    // MARK: Target

    func useUserSettings() {
        settingsPath = ClaudeSettings.userSettingsPath
        preview = nil
        refresh()
    }

    /// One project instead of every project: its .claude/settings.local.json, which stays out of git.
    func chooseProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use This Folder"
        panel.message = "Masthead will edit .claude/settings.local.json in this folder."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        settingsPath = folder.appendingPathComponent(".claude/settings.local.json").path
        preview = nil
        refresh()
    }

    // MARK: Check

    func refresh() {
        readError = nil
        latestBackup = backups().first
        if target == .codexMCP {
            do {
                let text = try readText() ?? ""
                problems = CodexSettings.hasMCP(text) ? [] : [ClaudeSettings.Problem(message: "Masthead's tools are not in Codex's config.toml.", breaksApprovals: false)]
            } catch {
                readError = "Could not read config.toml: \(error.localizedDescription)"
                problems = []
            }
            return
        }
        do {
            let text = try readText()
            let settings = text.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? OrderedJSON.emptyObject : (try? OrderedJSON.parse($0)) } ?? .emptyObject
            guard let settings else {
                readError = "The settings file is not valid JSON, so Masthead won't change it. Fix it by hand first."
                problems = []
                onCheck?([])
                return
            }
            switch target {
            case .claude: problems = ClaudeSettings.check(settings, hookPath: hookPath, isExecutable: FileManager.default.isExecutableFile)
            case .claudeApp: problems = ClaudeAppSettings.check(settings, hookPath: hookPath, isExecutable: FileManager.default.isExecutableFile)
            case .codexHooks, .codexMCP: problems = CodexSettings.check(settings, hookPath: hookPath, isExecutable: FileManager.default.isExecutableFile)
            }
        } catch {
            readError = "Could not read the settings file: \(error.localizedDescription)"
            problems = []
        }
        if isUserSettings { onCheck?(problems) }
    }

    // MARK: Preview

    /// macOS runs a downloaded app that was never moved from a hidden temporary copy of it. Hooks written now
    /// would point into that copy, which is gone after a restart.
    var runsFromTemporaryCopy: Bool { hookPath.contains("/AppTranslocation/") }

    func previewInstall() {
        guard !runsFromTemporaryCopy else {
            preview = nil
            notice = "Move Masthead into your Applications folder and open it from there first. macOS is running this downloaded copy from a temporary place, so hooks added now would stop working after a restart."
            return
        }
        switch target {
        case .claude:
            makePreview(title: "Add Masthead's hooks and status line", action: .install) { ClaudeSettings.install($0, hookPath: self.hookPath) }
        case .codexHooks:
            makePreview(title: "Add Masthead's hooks to Codex", action: .install) { CodexSettings.install($0, hookPath: self.hookPath) }
        case .codexMCP:
            makeTextPreview(title: "Add Masthead's tools to Codex", action: .install) { CodexSettings.installMCP($0, hookPath: self.hookPath) }
        case .claudeApp:
            makePreview(title: "Add Masthead's tools to the Claude app's chats", action: .install) { ClaudeAppSettings.install($0, hookPath: self.hookPath) }
        }
    }

    func previewRemove() {
        switch target {
        case .claude: makePreview(title: "Remove Masthead's hooks and status line", action: .remove, ClaudeSettings.uninstall)
        case .codexHooks: makePreview(title: "Remove Masthead's hooks from Codex", action: .remove, CodexSettings.uninstall)
        case .codexMCP: makeTextPreview(title: "Remove Masthead's tools from Codex", action: .remove, CodexSettings.uninstallMCP)
        case .claudeApp: makePreview(title: "Remove Masthead's tools from the Claude app's chats", action: .remove, ClaudeAppSettings.uninstall)
        }
    }

    private func makeTextPreview(title: String, action: Preview.Action, _ transform: (String) -> String) {
        do {
            let before = try readText()
            let after = transform(before ?? "")
            guard after != (before ?? "") else {
                preview = nil
                notice = "Nothing to change."
                return
            }
            let lines = LineDiff.collapse(LineDiff.diff(old: before ?? "", new: after), context: 3)
            preview = Preview(title: title, action: action, before: before, after: after, lines: lines)
            notice = nil
        } catch {
            preview = nil
            notice = "Could not read the file: \(error.localizedDescription)"
        }
    }

    func previewRestore() {
        guard let backup = latestBackup else { return }
        do {
            let before = try readText()
            let after = backup.pathExtension == "absent" ? nil : try String(contentsOf: backup, encoding: .utf8)
            let lines = LineDiff.collapse(LineDiff.diff(old: before ?? "", new: after ?? ""), context: 3)
            preview = Preview(title: "Restore the copy from \(Self.backupDate(backup))", action: .restore(backup), before: before, after: after, lines: lines)
            notice = after == nil ? "There was no settings file before; restoring deletes it." : nil
        } catch {
            notice = "Could not read the backup: \(error.localizedDescription)"
        }
    }

    private func makePreview(title: String, action: Preview.Action, _ transform: (OrderedJSON) -> OrderedJSON) {
        do {
            let before = try readText()
            let edit = try ClaudeSettings.edit(fileText: before, transform)
            guard edit.changed else {
                preview = nil
                notice = "Nothing to change."
                return
            }
            preview = Preview(title: title, action: action, before: before, after: edit.after, lines: LineDiff.collapse(edit.diff, context: 3))
            notice = nil
        } catch {
            preview = nil
            notice = "The settings file is not valid JSON, so Masthead won't change it: \(error)"
        }
    }

    // MARK: Apply

    func apply() {
        guard let preview else { return }
        do {
            let current = try readText()
            // Someone (or Claude Code) changed the file since the preview: show the new picture instead.
            guard current == preview.before else {
                notice = "The file changed since this preview. Check the new preview, then apply again."
                switch preview.action {
                case .install: previewInstall()
                case .remove: previewRemove()
                case .restore: previewRestore()
                }
                return
            }
            let backup = try saveBackup(of: current)
            let url = URL(fileURLWithPath: settingsPath)
            if let after = preview.after {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try after.write(to: url, atomically: true, encoding: .utf8)
            } else if FileManager.default.fileExists(atPath: settingsPath) {
                try FileManager.default.removeItem(at: url)
            }
            self.preview = nil
            switch target {
            case .claude:
                notice = "Saved. A copy of the old file is in \(backup.lastPathComponent). New Claude Code sessions use the change; restart any that are running."
            case .codexHooks:
                notice = "Saved (copy: \(backup.lastPathComponent)). Now open Codex, run /hooks and trust Masthead's hooks: Codex skips new hooks until you do."
            case .codexMCP:
                notice = "Saved (copy: \(backup.lastPathComponent)). New Codex sessions get notch_progress, notch_ask and notch_notify."
            case .claudeApp:
                notice = "Saved (copy: \(backup.lastPathComponent)). Quit the Claude app (⌘Q) and open it again: it reads this file only when it starts. Then chats have the masthead tools; ask one to \u{201C}tell me in the notch when you're done\u{201D}."
            }
            log("setup: \(preview.title) in \(settingsPath)")
        } catch {
            notice = "Could not save: \(error.localizedDescription)"
        }
        refresh()
    }

    // MARK: Files

    private func readText() throws -> String? {
        guard FileManager.default.fileExists(atPath: settingsPath) else { return nil }
        return try String(contentsOfFile: settingsPath, encoding: .utf8)
    }

    /// Backups/<settings path, encoded>/<time>.json, or <time>.absent when there was no file.
    private var backupFolder: URL {
        let name = Data(settingsPath.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "=", with: "")
        return MastheadPaths.supportFolder.appendingPathComponent("Backups/\(name)", isDirectory: true)
    }

    private func saveBackup(of text: String?) throws -> URL {
        try FileManager.default.createDirectory(at: backupFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let url = backupFolder.appendingPathComponent(stamp + (text == nil ? ".absent" : ".bak"))
        try (text ?? "").write(to: url, atomically: true, encoding: .utf8)
        // A settings file can hold keys and tokens: the copy is for its owner alone, and only the latest few are
        // kept, so an old key doesn't sit here for years after it was replaced.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        for old in backups().dropFirst(Self.backupsKept) { try? FileManager.default.removeItem(at: old) }
        return url
    }

    /// Copies kept of each settings file.
    static let backupsKept = 10

    /// Newest first.
    private func backups() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: backupFolder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { ["json", "bak", "absent"].contains($0.pathExtension) }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    // MARK: MCP tools in Claude Code (through Claude Code's own `claude mcp` command)

    var claudeAddCommand: String { "claude mcp add -s user masthead -- \(ClaudeSettings.quoted(hookPath)) mcp" }

    func refreshClaudeMCP() {
        claudeMCP = .checking
        runClaude(["mcp", "get", "masthead"]) { [weak self] status, _ in
            self?.claudeMCP = status == nil ? .noCLI : status == 0 ? .added : .notAdded
        }
    }

    func addClaudeMCP() {
        guard !runsFromTemporaryCopy else {
            notice = "Move Masthead into your Applications folder and open it from there first."
            return
        }
        runClaude(["mcp", "add", "-s", "user", "masthead", "--", hookPath, "mcp"]) { [weak self] status, output in
            guard let self else { return }
            if status == 0 {
                self.notice = "Added. New Claude Code sessions get notch_progress, notch_ask and notch_notify."
                log("setup: added the MCP tools to Claude Code")
                self.removeOldClaudeMCP()
            } else {
                self.notice = "Claude Code didn't add the tools: \(output)"
            }
            self.refreshClaudeMCP()
        }
    }

    func removeClaudeMCP() {
        runClaude(["mcp", "remove", "masthead", "-s", "user"]) { [weak self] status, output in
            guard let self else { return }
            self.notice = status == 0 ? "Removed the MCP tools from Claude Code." : "Claude Code didn't remove the tools: \(output)"
            if status == 0 { log("setup: removed the MCP tools from Claude Code") }
            self.removeOldClaudeMCP()
            self.refreshClaudeMCP()
        }
    }

    /// Takes out the entry added while the app was called Crowsnest, so the tools aren't offered twice. Only when
    /// it starts notch-hook: another tool may use the same name.
    private func removeOldClaudeMCP() {
        runClaude(["mcp", "get", LegacyName.serverName]) { [weak self] status, output in
            guard status == 0, output.contains(ClaudeSettings.marker) else { return }
            self?.runClaude(["mcp", "remove", LegacyName.serverName, "-s", "user"]) { status, _ in
                if status == 0 { log("setup: removed the MCP tools added under the name \(LegacyName.appName)") }
            }
        }
    }

    /// Runs the claude command off the main thread; status is nil when the command can't be found.
    private func runClaude(_ arguments: [String], done: @escaping @MainActor (Int32?, String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let cli = Self.claudeCLI() else {
                DispatchQueue.main.async { MainActor.assumeIsolated { done(nil, "") } }
                return
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: cli)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            var status: Int32? = nil
            var output = ""
            if (try? process.run()) != nil {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                status = process.terminationStatus
                output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let finalStatus = status
            let finalOutput = String(output.suffix(300))
            DispatchQueue.main.async { MainActor.assumeIsolated { done(finalStatus, finalOutput) } }
        }
    }

    /// The claude command: the usual install places first, then the login shell's PATH.
    nonisolated static func claudeCLI() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        if let found = candidates.first(where: FileManager.default.isExecutableFile) { return found }
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-lc", "command -v claude"]
        let pipe = Pipe()
        shell.standardOutput = pipe
        guard (try? shell.run()) != nil else { return nil }
        let path = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        shell.waitUntilExit()
        return path.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    static func backupDate(_ url: URL) -> String {
        let parser = DateFormatter()
        parser.dateFormat = "yyyyMMdd-HHmmss"
        guard let date = parser.date(from: url.deletingPathExtension().lastPathComponent) else { return url.lastPathComponent }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}

struct SetupView: View {
    @ObservedObject var model: SetupModel

    var body: some View {
        ScrollView {
            content.padding(20)
        }
        .frame(width: 680, height: 640)
        .onAppear {
            model.refresh()
            model.refreshClaudeMCP()
        }
    }

    private var intro: String {
        switch model.target {
        case .claude:
            return "Masthead adds hooks so Claude Code asks the notch before running tools, and a status line so it can show your usage limits."
        case .codexHooks:
            return "The same hooks for Codex, in ~/.codex/hooks.json. Codex skips new hooks until you trust them once: after applying, open Codex and run /hooks."
        case .codexMCP:
            return "Lets Codex call notch_progress, notch_ask and notch_notify. Adds one [mcp_servers.masthead] block to ~/.codex/config.toml, with a long tool timeout so a question can wait for you."
        case .claudeApp:
            return "Lets ordinary chats in the Claude app (not only Claude Code) send notes, progress, questions and follow-up tasks to the notch. Adds one \"masthead\" entry under mcpServers in the app's config; your other settings and servers stay. Chats show up as one \"Claude app chats\" row. The app gives up on a tool after about a minute, so questions from chats wait 50 seconds."
        }
    }

    private var mcpRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("MCP tools in Claude Code").font(.headline)
                Spacer()
                switch model.claudeMCP {
                case .checking:
                    ProgressView().controlSize(.small)
                case .added:
                    Label("Added", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button("Remove") { model.removeClaudeMCP() }
                case .notAdded:
                    Button("Add to every session") { model.addClaudeMCP() }
                case .noCLI:
                    Text("The claude command wasn't found").foregroundStyle(.secondary)
                case .failed(let reason):
                    Text(reason).foregroundStyle(.red)
                }
            }
            Text("Agents can show progress, ask you multiple-choice questions and send notes to the notch. Uses Claude Code's own command:")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(model.claudeAddCommand)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(2)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Setup").font(.title2.weight(.semibold))
                Picker("Target", selection: Binding(get: { model.target }, set: { model.select($0) })) {
                    ForEach(SetupModel.Target.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.vertical, 4)
                Text(intro)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Text("File:").foregroundStyle(.secondary)
                Text(model.settingsPath.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~"))
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if model.target == .claude {
                    Menu("Change") {
                        Button("All projects (~/.claude/settings.json)") { model.useUserSettings() }
                        Button("One project folder…") { model.chooseProjectFolder() }
                    }
                    .fixedSize()
                }
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: model.settingsPath)])
                }
            }

            status

            if model.target == .claude {
                mcpRow
            }

            HStack {
                Button("Preview install") { model.previewInstall() }
                Button("Preview removal") { model.previewRemove() }
                Button("Preview restore…") { model.previewRestore() }
                    .disabled(model.latestBackup == nil)
                    .help(model.latestBackup.map { "Restore the copy saved \(SetupModel.backupDate($0))" } ?? "No backup yet")
                Spacer()
                Button("Check again") { model.refresh() }
            }

            if let preview = model.preview {
                VStack(alignment: .leading, spacing: 8) {
                    Text(preview.title).font(.headline)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(preview.lines.enumerated()), id: \.offset) { _, line in
                                SetupDiffRow(line: line)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 280)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
                    HStack {
                        Text("A copy of the file is saved before the change.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Cancel") { model.preview = nil }
                        Button("Apply") { model.apply() }.keyboardShortcut(.defaultAction)
                    }
                }
            }

            if let notice = model.notice {
                Text(notice).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var status: some View {
        if let error = model.readError {
            Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
        } else if model.notSetUp {
            Label(model.target == .codexMCP ? "Not set up yet: Codex doesn't have Masthead's tools."
                  : model.target == .claudeApp ? "Not set up yet: the Claude app's chats don't have Masthead's tools."
                  : "Not set up yet: this file has none of Masthead's hooks.",
                  systemImage: "circle.dashed")
                .foregroundStyle(.secondary)
        } else if model.problems.isEmpty {
            Label(model.target == .claude ? "Hooks and status line are installed and point at this copy of Masthead."
                  : model.target == .codexHooks ? "Codex hooks are installed. If Codex hasn't asked yet, trust them in Codex's /hooks screen."
                  : model.target == .claudeApp ? "The Claude app's chats have Masthead's tools (after the app's next start)."
                  : "Codex has Masthead's tools.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Label(model.target == .claudeApp ? "Needs another look:" : model.approvalsWork ? "Approvals work, with gaps:" : "Approvals from the notch won't work yet:",
                      systemImage: model.approvalsWork ? "exclamationmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(model.approvalsWork ? .orange : .red)
                ForEach(model.problems, id: \.message) { problem in
                    Text("• " + problem.message).font(.callout).foregroundStyle(.secondary).padding(.leading, 22)
                }
            }
        }
    }
}

struct SetupDiffRow: View {
    let line: DiffLine

    var body: some View {
        HStack(spacing: 6) {
            Text(line.kind == .added ? "+" : line.kind == .removed ? "−" : line.kind == .skipped ? "⋯" : " ")
                .frame(width: 10)
            Text(line.text.isEmpty ? " " : line.text)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(.system(size: 11.5, design: .monospaced))
        .foregroundStyle(line.kind == .skipped ? Color.secondary : Color.primary)
        .padding(.horizontal, 8)
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(line.kind == .added ? Color.green.opacity(0.15) : line.kind == .removed ? Color.red.opacity(0.15) : Color.clear)
    }
}
