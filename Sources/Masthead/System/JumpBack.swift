import AppKit
import MastheadCore

/// Brings the person back to the terminal tab (or editor window) a session runs in.
@MainActor
enum JumpBack {
    enum Target: Equatable {
        case terminal
        case iterm
        case editor(bundleId: String)
        case app(bundleId: String)
        /// A session the Claude desktop app runs: its link opens that exact session.
        case desktopSession(URL)
        case unknown
    }

    /// Bundle ids by TERM_PROGRAM, for when __CFBundleIdentifier is missing.
    static let termPrograms: [String: String] = [
        "Apple_Terminal": "com.apple.Terminal",
        "iTerm.app": "com.googlecode.iterm2",
        "ghostty": "com.mitchellh.ghostty",
        "WezTerm": "com.github.wez.wezterm",
        "WarpTerminal": "dev.warp.Warp-Stable",
        "vscode": "com.microsoft.VSCode",
    ]

    static let editors: Set<String> = [
        "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92", // Cursor
        "com.exafunction.windsurf", "dev.zed.Zed",
    ]

    /// The app a click on "jump back" goes to, for the button: "Claude app", "Terminal", "iTerm2", "Cursor"…
    static func appName(context: TerminalContext?) -> String? {
        switch target(for: context) {
        case .desktopSession: return "Claude app"
        case .terminal: return context?.tmuxPane != nil ? "tmux" : "Terminal"
        case .iterm: return "iTerm2"
        case .editor(let bundleId), .app(let bundleId):
            if bundleId == ClaudeDesktop.bundleIdentifier { return "Claude app" }
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return nil }
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        case .unknown: return nil
        }
    }

    static func target(for context: TerminalContext?) -> Target {
        if let link = ClaudeDesktop.link(hostSessionId: context?.hostSessionId) { return .desktopSession(link) }
        let bundle = context?.bundleIdentifier ?? context?.termProgram.flatMap { termPrograms[$0] }
        switch bundle {
        case "com.apple.Terminal": return .terminal
        case "com.googlecode.iterm2": return .iterm
        case let id? where editors.contains(id): return .editor(bundleId: id)
        case let id?: return .app(bundleId: id)
        case nil: return .unknown
        }
    }

    /// Returns a short note on what happened, for the log.
    @discardableResult
    static func focus(context: TerminalContext?, cwd: String?) -> String {
        if let pane = context?.tmuxPane { selectTmuxPane(pane, socket: context?.tmux) }
        switch target(for: context) {
        case .terminal:
            if let tty = context?.tty, runScript(terminalScript(tty: tty)) { return "Terminal tab \(tty)" }
            return activate("com.apple.Terminal") ? "Terminal" : fallback(context)
        case .iterm:
            if let tty = context?.tty, runScript(itermScript(tty: tty)) { return "iTerm2 session \(tty)" }
            return activate("com.googlecode.iterm2") ? "iTerm2" : fallback(context)
        case .editor(let bundleId):
            // Opening the folder with the editor brings that folder's window forward.
            if let cwd, let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
                NSWorkspace.shared.open([URL(fileURLWithPath: cwd)], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
                return "\(bundleId) window for \(cwd)"
            }
            return activate(bundleId) ? bundleId : fallback(context)
        case .app(let bundleId):
            return activate(bundleId) ? bundleId : fallback(context)
        case .desktopSession(let link):
            if NSWorkspace.shared.open(link) { return "Claude desktop session \(context?.hostSessionId ?? "")" }
            return activate(ClaudeDesktop.bundleIdentifier) ? "Claude desktop app" : fallback(context)
        case .unknown:
            return fallback(context)
        }
    }

    /// Walks up from the agent's process to the first one that is an app, and brings that app forward.
    private static func fallback(_ context: TerminalContext?) -> String {
        guard let pid = context?.agentPid else { return "no terminal known" }
        for ancestor in ProcessLookup.ancestry(of: pid) {
            if let app = NSRunningApplication(processIdentifier: ancestor), app.activationPolicy == .regular {
                app.activate()
                return app.localizedName ?? "app \(ancestor)"
            }
        }
        return "no app found for process \(pid)"
    }

    private static func activate(_ bundleId: String) -> Bool {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first else { return false }
        return app.activate()
    }

    private static func selectTmuxPane(_ pane: String, socket: String?) {
        guard let tmux = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"].first(where: FileManager.default.isExecutableFile) else { return }
        var base: [String] = []
        if let socketPath = socket?.split(separator: ",").first { base = ["-S", String(socketPath)] }
        for command in [["select-window", "-t", pane], ["select-pane", "-t", pane]] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tmux)
            process.arguments = base + command
            try? process.run()
            process.waitUntilExit()
        }
    }

    // MARK: Typing a reply

    /// Replies can be typed into tmux panes and Terminal or iTerm2 tabs, which take text without Accessibility access.
    static func canType(context: TerminalContext?) -> Bool {
        if context?.tmuxPane != nil, tmuxPath != nil { return true }
        guard context?.tty != nil else { return false }
        switch target(for: context) {
        case .terminal, .iterm: return true
        default: return false
        }
    }

    /// Types one line into the session and presses Return. True when it was delivered.
    @discardableResult
    static func type(_ text: String, context: TerminalContext?) -> Bool {
        let line = text.replacingOccurrences(of: "\n", with: " ")
        if let pane = context?.tmuxPane, let tmux = tmuxPath {
            var base: [String] = []
            if let socketPath = context?.tmux?.split(separator: ",").first { base = ["-S", String(socketPath)] }
            return run(tmux, base + ["send-keys", "-t", pane, "-l", line]) && run(tmux, base + ["send-keys", "-t", pane, "Enter"])
        }
        guard let tty = context?.tty else { return false }
        switch target(for: context) {
        case .terminal: return runScript(terminalTypeScript(tty: tty, text: line))
        case .iterm: return runScript(itermTypeScript(tty: tty, text: line))
        default: return false
        }
    }

    private static var tmuxPath: String? {
        ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"].first(where: FileManager.default.isExecutableFile)
    }

    private static func run(_ path: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    static func terminalTypeScript(tty: String, text: String) -> String {
        """
        tell application "Terminal"
            repeat with theWindow in windows
                repeat with theTab in tabs of theWindow
                    if tty of theTab is "\(escaped(tty))" then
                        do script "\(escaped(text))" in theTab
                        return true
                    end if
                end repeat
            end repeat
        end tell
        return false
        """
    }

    static func itermTypeScript(tty: String, text: String) -> String {
        """
        tell application "iTerm2"
            repeat with theWindow in windows
                repeat with theTab in tabs of theWindow
                    repeat with theSession in sessions of theTab
                        if tty of theSession is "\(escaped(tty))" then
                            tell theSession to write text "\(escaped(text))"
                            return true
                        end if
                    end repeat
                end repeat
            end repeat
        end tell
        return false
        """
    }

    // MARK: AppleScript (asks for Automation permission the first time)

    static func terminalScript(tty: String) -> String {
        """
        tell application "Terminal"
            repeat with theWindow in windows
                repeat with theTab in tabs of theWindow
                    if tty of theTab is "\(escaped(tty))" then
                        set selected of theTab to true
                        set index of theWindow to 1
                        activate
                        return true
                    end if
                end repeat
            end repeat
        end tell
        return false
        """
    }

    static func itermScript(tty: String) -> String {
        """
        tell application "iTerm2"
            repeat with theWindow in windows
                repeat with theTab in tabs of theWindow
                    repeat with theSession in sessions of theTab
                        if tty of theSession is "\(escaped(tty))" then
                            select theWindow
                            tell theTab to select
                            tell theSession to select
                            activate
                            return true
                        end if
                    end repeat
                end repeat
            end repeat
        end tell
        return false
        """
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// True when the script ran and found the tab.
    private static func runScript(_ source: String) -> Bool {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error { log("jump back script failed: \(error)") }
        return result?.booleanValue == true
    }
}
