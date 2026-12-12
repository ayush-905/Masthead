import MastheadCore
import SwiftUI

/// The pages of the Settings window. Each one fits the window without scrolling.
private enum SettingsTab: String, CaseIterable {
    case general = "General"
    case pages = "Notch pages"
    case approvals = "Approvals"
    case alerts = "Alerts"
    case focus = "Focus"
    case clips = "Clipboard & screenshots"
    case pullRequests = "Pull requests"

    /// The SF Symbol beside the page's name in the sidebar.
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .pages: return "sidebar.left"
        case .approvals: return "checkmark.shield"
        case .alerts: return "bell.badge"
        case .focus: return "timer"
        case .clips: return "doc.on.clipboard"
        case .pullRequests: return "arrow.triangle.pull"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var preferences: Preferences
    @ObservedObject var model: AppModel
    @ObservedObject var clipboard: ClipboardModel
    let openSetup: () -> Void
    /// The tab to open on (its name), for pictures of a test copy.
    var startTab: String?
    @State private var tab = SettingsTab.general
    @State private var newPhrase = ""
    @State private var loginItem = LoginItem.Status.notRegistered
    @State private var loginItemError: String?

    /// The app's shortcuts. They are fixed; the list only shows them.
    private static let shortcuts: [(keys: String, action: String)] = [
        (HotKey.openNotch.label, "Open the notch"),
        (HotKey.focus.label, "Start or pause focus"),
        (HotKey.clipboard.label, "Clipboard history"),
        ("⌃⌥A", "Allow the request on show"),
        ("⌃⌥D", "Deny the request on show"),
    ]

    var body: some View {
        HStack(spacing: 0) {
            List(SettingsTab.allCases, id: \.self, selection: $tab) { page in
                Label(page.rawValue, systemImage: page.symbol)
                    .padding(.vertical, 2)
            }
            .listStyle(.sidebar)
            .frame(width: 210)

            Divider()

            Form {
                switch tab {
                case .general: general
                case .pages: pages
                case .approvals: approvals
                case .alerts: alerts
                case .focus: focus
                case .clips: clips
                case .pullRequests: pullRequests
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity)
        }
        .frame(width: 770, height: 560)
        .onAppear {
            readLoginItem()
            if let start = startTab.flatMap(SettingsTab.init(rawValue:)) { tab = start }
        }
        // You may have just allowed or removed it in System Settings.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in readLoginItem() }
    }

    @ViewBuilder
    private var general: some View {
        Section {
            Toggle("Start Masthead at login", isOn: Binding(get: { loginItem.isOn }, set: setLoginItem))
                .disabled(!LoginItem.canChange)
            loginItemCaption
            Toggle("Keep this Mac awake while an agent is working", isOn: $preferences.keepAwake)
            LabeledContent("Offer the day's wrap-up at \(preferences.wrapUpHour):00") {
                Stepper("Hour", value: $preferences.wrapUpHour, in: 12...23)
                    .labelsHidden()
                    .disabled(!preferences.wrapUpEnabled)
                Toggle("Offer the day's wrap-up", isOn: $preferences.wrapUpEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            Toggle("Look for a newer Masthead once a day", isOn: $preferences.updateChecks)
            caption("This is Masthead \(UpdatesModel.currentVersion ?? "built from source"). It asks GitHub for the newest release and tells you; it never downloads or installs anything itself.")
        }

        Section("Shortcuts") {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                ForEach(Self.shortcuts, id: \.keys) { shortcut in
                    GridRow {
                        Text(shortcut.keys).font(.system(.body, design: .monospaced))
                        Text(shortcut.action)
                    }
                }
            }
            caption("They work in any app and can't be changed. Allow and Deny can be turned off in Approvals.")
        }

        Section {
            Button("Set Up Claude Code and Codex…", action: openSetup)
        }
    }

    @ViewBuilder
    private var pages: some View {
        Section("Pages in the open notch") {
            ForEach(NotchPage.allCases, id: \.self) { page in
                let shown = !preferences.hiddenPages.contains(page)
                Toggle(isOn: Binding(get: { shown }, set: { preferences.setPage(page, shown: $0) })) {
                    Label(page.title, systemImage: page.symbol)
                }
                // The last page on show can't be hidden.
                .disabled(shown && preferences.visiblePages.count == 1)
            }
            caption("Hidden pages leave the rail and ⌘1, ⌘2… count only the pages left. Hiding Sessions or Tasks also takes its card off Today.")
        }

        Section("What keeps working") {
            caption("Hiding a page only takes it out of sight. \(HotKey.clipboard.label) still opens clipboard history, and pull request alerts still come; turn those off in Clipboard & screenshots and Pull requests.")
        }
    }

    @ViewBuilder
    private var approvals: some View {
        Section {
            Toggle("Ask for Touch ID before allowing a risky request", isOn: $preferences.touchIDForRisky)
            caption("Risky means the red label, such as rm -rf, force pushes, sudo, secrets and live infrastructure. Macs without Touch ID ask for the password.")
            Toggle("Allow and Deny from any app with ⌃⌥A and ⌃⌥D", isOn: $preferences.globalAnswerKeys)
            caption("Works without opening the notch. Risky requests still ask for Touch ID.")
        }

        Section("Also ask for Touch ID when the command or path contains") {
            ForEach(preferences.touchIDPhrases, id: \.self) { phrase in
                HStack {
                    Text(phrase).font(.system(.body, design: .monospaced))
                    Spacer()
                    Button("Remove") { preferences.removePhrase(phrase) }
                }
            }
            HStack {
                TextField("Word or phrase", text: $newPhrase, prompt: Text("e.g. prod, deploy, migrate"))
                    .labelsHidden()
                    .onSubmit(addPhrase)
                Button("Add", action: addPhrase)
                    .disabled(newPhrase.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }

        Section("Codex requests you always allow") {
            ForEach(preferences.codexRules, id: \.self) { rule in
                HStack {
                    Text(rule.label).font(.system(.body, design: .monospaced))
                    Spacer()
                    Button("Remove") { preferences.removeCodexRule(rule) }
                }
            }
            caption((preferences.codexRules.isEmpty ? "None yet. " : "")
                + "\"Always\" on a Codex request adds it here. Masthead then answers matching requests for you, never risky ones.")
        }
    }

    @ViewBuilder
    private var alerts: some View {
        Section {
            Toggle("Alert when an agent fails at the same step three times", isOn: $preferences.stuckAlerts)
            Toggle("Play sounds", isOn: $model.soundsOn)
        }
    }

    @ViewBuilder
    private var focus: some View {
        Section {
            Picker("Background sound", selection: $preferences.focusSound) {
                ForEach(FocusNoise.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            caption("Start a focus timer from the notch or with \(HotKey.focus.label); \(HotKey.focus.label) again pauses it. Alerts that can wait are held and summed up at the end; permission requests, questions, reminders and screenshots still come.")
        }

        Section("Shortcuts app") {
            TextField("Shortcut to run when it starts", text: $preferences.focusStartShortcut, prompt: Text("e.g. Focus on"))
            TextField("Shortcut to run when it ends", text: $preferences.focusEndShortcut, prompt: Text("e.g. Focus off"))
            caption("Type the name of a shortcut you made in the Shortcuts app, such as one that turns Do Not Disturb on.")
        }
    }

    @ViewBuilder
    private var clips: some View {
        Section("Clipboard history") {
            Toggle("Keep the last \(ClipboardHistory.limit) things I copy", isOn: $preferences.clipboardEnabled)
            if preferences.clipboardEnabled, clipboard.access != .allowed {
                warning("macOS hasn't let Masthead read what you copy, so nothing is being kept. Allow it in System Settings › Privacy & Security › Paste from Other Apps › Masthead › Always Allow.")
            }
            Button("Clear history") { clipboard.clear() }
                .disabled(clipboard.entries.isEmpty)
            caption("Press \(HotKey.clipboard.label) to open it, then a number or ↩ to copy one again. It is kept in memory only, for up to 8 hours, and is gone when Masthead quits; passwords, keys, tokens and copies from your iPhone or iPad are never kept.")
        }

        Section("Screenshots") {
            Toggle("Show new screenshots and screen recordings in the notch", isOn: $preferences.clipsEnabled)
            if preferences.clipsEnabled, let folder = model.screenshotFolderProblem {
                warning("Masthead isn't allowed to look in \((folder as NSString).abbreviatingWithTildeInPath). Allow it in System Settings → Privacy & Security → Files & Folders → Masthead; it starts within a minute.")
            }
            caption("Drag one from the notch into any app, or click it to copy; files you drop on the notch wait there for a day. If the Screenshot app's floating thumbnail is on, a screenshot arrives once the thumbnail goes away.")
        }
    }

    @ViewBuilder
    private var pullRequests: some View {
        Section {
            Toggle("Watch my GitHub pull requests", isOn: $preferences.pullRequestsEnabled)
            caption("Every 2 minutes Masthead checks your open pull requests and the ones waiting for your review, and tells you about checks, reviews and new comments. It needs the gh command, signed in to GitHub; nothing else is sent anywhere.")
        }
    }

    /// One line under the toggle: what it does, or what stands in the way.
    @ViewBuilder
    private var loginItemCaption: some View {
        if !LoginItem.canChange {
            caption("This is a test copy, so it leaves your login items alone.")
        } else if let loginItemError {
            warning("That didn't work: \(loginItemError)")
        } else if loginItem == .requiresApproval {
            warning("macOS is waiting for you to allow it. Turn Masthead on in System Settings → General → Login Items.")
        } else {
            caption("The notch comes back by itself after you restart or log in.")
        }
    }

    /// The small grey explanation under a control.
    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The same, in orange, for something the person has to fix.
    private func warning(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }

    @MainActor
    private func readLoginItem() {
        loginItem = LoginItem.status
    }

    /// Changes the login item, then shows what macOS really did rather than what was asked.
    @MainActor
    private func setLoginItem(_ enabled: Bool) {
        guard LoginItem.canChange else { return }
        loginItemError = LoginItem.setEnabled(enabled)
        readLoginItem()
    }

    private func addPhrase() {
        preferences.addPhrase(newPhrase)
        newPhrase = ""
    }
}

/// What each agent finished today, what it cost and which pull requests came out of it.
struct WrapUpView: View {
    @ObservedObject var model: AppModel
    @State private var dayOffset = 0
    @State private var report: DayReport?
    @State private var copied = false

    private var date: Date { Calendar.current.date(byAdding: .day, value: dayOffset, to: Date()) ?? Date() }
    private var title: String { "Wrap-up for \(date.formatted(.dateTime.weekday(.wide).day().month(.wide)))" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text(title).font(.title2.weight(.semibold))
                Spacer()
                Picker("Day", selection: $dayOffset) {
                    Text("Today").tag(0)
                    Text("Yesterday").tag(-1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 180)
                Button(copied ? "Copied" : "Copy as text", action: copy)
                    .disabled(report?.isEmpty ?? true)
            }

            if let report {
                if report.isEmpty {
                    Text("No agent work recorded for this day. Finished turns, cost and pull requests are recorded once the hooks and status line are set up.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                } else {
                    if report.totalCost > 0 {
                        Text(String(format: "Estimated cost $%.2f", report.totalCost) + " · Claude Code's own estimate, at API prices")
                            .foregroundStyle(.secondary)
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(report.projects, id: \.name) { project in
                                projectBlock(project)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .padding(20)
        .frame(minWidth: 640, minHeight: 460)
        .onAppear(perform: load)
        .onChange(of: dayOffset) { _, _ in load() }
    }

    @ViewBuilder
    private func projectBlock(_ project: DayReport.Project) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(project.name).font(.headline)
                Text(facts(project)).foregroundStyle(.secondary)
            }
            ForEach(Array(project.finished.suffix(10).enumerated()), id: \.offset) { _, message in
                Text("• " + message).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(project.pullRequests, id: \.url) { pr in
                if let url = URL(string: pr.url) {
                    Link("Pull request " + (pr.number.map { "#\($0)" } ?? pr.url), destination: url)
                }
            }
            if project.allowed + project.denied > 0 {
                Text(WrapUp.approvalsLine(allowed: project.allowed, denied: project.denied))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func facts(_ project: DayReport.Project) -> String {
        var parts: [String] = []
        if project.sessions > 0 { parts.append("\(project.sessions) session\(project.sessions == 1 ? "" : "s")") }
        if !project.agents.isEmpty { parts.append(project.agents.map { Agent(rawValue: $0)?.displayName ?? $0 }.joined(separator: " and ")) }
        if project.costUsd > 0 { parts.append(String(format: "about $%.2f", project.costUsd)) }
        return parts.joined(separator: " · ")
    }

    private func load() {
        report = model.dayReport(for: date)
        copied = false
    }

    @MainActor
    private func copy() {
        guard let report else { return }
        let text = WrapUp.text(report, title: title)
        OwnPasteboard.write { $0.setString(text, forType: .string) }
        copied = true
    }
}
