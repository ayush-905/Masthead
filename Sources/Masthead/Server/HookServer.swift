import MastheadCore
import Darwin
import Foundation

/// One connected hook helper. Replies at most once, then closes.
final class ClientConnection: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "masthead.connections")

    let fd: Int32
    private let lock = NSLock()
    private var finished = false
    private var hangupSource: DispatchSourceRead?

    init(fd: Int32) {
        self.fd = fd
    }

    var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }

    /// Calls `onHangup` on the main queue if the helper disconnects before it gets a reply:
    /// it timed out, was killed, or the person answered in the terminal instead.
    func watchForHangup(_ onHangup: @escaping @MainActor () -> Void) {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: Self.queue)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            var scratch = [UInt8](repeating: 0, count: 512)
            let count = scratch.withUnsafeMutableBytes { Darwin.read(self.fd, $0.baseAddress, $0.count) }
            let hungUp = count == 0 || (count < 0 && errno != EAGAIN && errno != EINTR)
            guard hungUp, self.markFinished() else { return }
            self.closeSocket()
            DispatchQueue.main.async { MainActor.assumeIsolated { onHangup() } }
        }
        source.setCancelHandler { [fd] in Darwin.close(fd) }
        lock.lock()
        hangupSource = source
        lock.unlock()
        source.resume()
    }

    func reply(_ reply: ServerReply) {
        Self.queue.async { [self] in
            guard markFinished() else { return }
            if let line = try? WireCoding.encodeLine(reply) {
                try? UnixSocket.writeLine(fd, line)
            }
            closeSocket()
        }
    }

    /// True the first time only, so the socket is answered and closed once.
    private func markFinished() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if finished { return false }
        finished = true
        return true
    }

    private func closeSocket() {
        lock.lock()
        let source = hangupSource
        hangupSource = nil
        lock.unlock()
        if let source {
            source.cancel()
        } else {
            Darwin.close(fd)
        }
    }
}

/// Listens on the owner-only Unix socket and hands hook messages to the model, in arrival order, on the main queue.
final class HookServer: @unchecked Sendable {
    private let path: String
    private let model: AppModel
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private let acceptQueue = DispatchQueue(label: "masthead.accept")

    /// Set by the app delegate for the test commands.
    var statusText: (@MainActor () -> String)?
    var setExpanded: (@MainActor (Bool) -> Void)?
    var snapshot: (@MainActor (String) -> String)?
    var windowSnapshot: (@MainActor (String, String, @escaping @MainActor (String) -> Void) -> Void)?
    /// Files to keep in Clips, as if dropped on the notch. For tests.
    var dropFiles: (@MainActor ([String]) -> Void)?
    /// The task list, for notch_task.
    var tasks: (@MainActor () -> TasksModel?)?
    /// Test commands for tasks and notes (verb, argument) → what happened.
    var debugTasks: (@MainActor (String, String) -> String)?
    /// Test commands for the focus timer (verb, argument) → what happened.
    var debugFocus: (@MainActor (String, String) -> String)?
    /// Test commands for the clipboard history (verb, argument) → what happened. A test copy only.
    var debugClipboard: (@MainActor (String, String) -> String)?

    /// Only a test copy of the app (MASTHEAD_TEST_MODE=1, in a build with test hooks) accepts the debug-* commands.
    /// In the real app debug-answer would let any program running as you approve a waiting request without a click,
    /// and the others would let it read your tasks and meetings, overwrite your notes, or save pictures of the
    /// app's windows wherever it likes.
    private let acceptsTestCommands: Bool

    init(path: String, model: AppModel, acceptsTestCommands: Bool) {
        self.path = path
        self.model = model
        self.acceptsTestCommands = acceptsTestCommands
    }

    func start() throws {
        listenFD = try UnixSocket.listen(path: path)
        let source = DispatchSource.makeReadSource(fileDescriptor: listenFD, queue: acceptQueue)
        source.setEventHandler { [weak self] in self?.acceptOne() }
        source.resume()
        acceptSource = source
    }

    func stop() {
        acceptSource?.cancel()
        if listenFD >= 0 { Darwin.close(listenFD) }
        unlink(path)
    }

    private func acceptOne() {
        let fd = accept(listenFD, nil, nil)
        guard fd >= 0 else { return }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        // The socket file is already owner-only; this also refuses any other user that gets a descriptor.
        guard UnixSocket.peerUID(fd) == getuid() else {
            Darwin.close(fd)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.serve(fd) }
    }

    private func onMain(_ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
    }

    private func serve(_ fd: Int32) {
        let connection = ClientConnection(fd: fd)
        guard let line = try? UnixSocket.readLine(fd, timeoutMs: 5000),
              let message = try? WireCoding.decode(ClientMessage.self, from: line) else {
            connection.reply(ServerReply(error: "could not read the message"))
            return
        }
        if message.type.isTestCommand, !acceptsTestCommands {
            connection.reply(ServerReply(ok: false, error: "\(message.type.rawValue) works only in a test copy of the app (scripts/bundle.sh test, MASTHEAD_TEST_MODE=1); the real app refuses it"))
            return
        }
        switch message.type {
        case .permission: handlePermission(message, connection)
        case .event: handleEvent(message, connection)
        case .statusLine: handleStatusLine(message, connection)
        case .debugAnswer: handleDebugAnswer(message, connection)
        case .status: handleStatus(connection)
        case .debugExpand: handleExpand(message, connection)
        case .debugSnapshot: handleSnapshot(message, connection)
        case .debugWindow: handleWindow(message, connection)
        case .debugDrop: handleDrop(message, connection)
        case .debugTasks, .debugFocus, .debugClipboard:
            let parts = (message.payload ?? "").split(separator: " ", maxSplits: 1).map(String.init)
            let run = message.type == .debugTasks ? self.debugTasks : message.type == .debugFocus ? self.debugFocus : self.debugClipboard
            onMain { connection.reply(ServerReply(message: run?(parts.first ?? "", parts.count > 1 ? parts[1] : "") ?? "", ok: true)) }
        case .tool: handleTool(message, connection)
        }
    }

    private func handlePermission(_ message: ClientMessage, _ connection: ClientConnection) {
        guard let text = message.payload, let payload = try? PermissionRequestPayload.decode(text) else {
            // Unknown shape: let the terminal prompt handle it rather than guess.
            connection.reply(ServerReply(decision: .ask, error: "could not read the permission request"))
            return
        }
        // Built here, off the main thread: it may read the file being overwritten for the diff.
        let approval = PendingApproval(agent: message.agent ?? .claude, payload: payload, context: message.context, connection: connection)
        let id = approval.id
        let model = self.model
        connection.watchForHangup { model.drop(id) }
        onMain { model.add(approval) }
    }

    private func handleEvent(_ message: ClientMessage, _ connection: ClientConnection) {
        guard let text = message.payload, let event = try? ClaudeHookEvent.decode(text) else {
            connection.reply(ServerReply(ok: false, error: "could not read the event"))
            return
        }
        let model = self.model
        let agent = message.agent ?? .claude
        let context = message.context
        // Queue first, then acknowledge: the helper exits only after its event is in line.
        onMain { model.handle(event, agent: agent, context: context) }
        connection.reply(ServerReply(ok: true))
    }

    private func handleStatusLine(_ message: ClientMessage, _ connection: ClientConnection) {
        connection.reply(ServerReply(ok: true))
        guard let text = message.payload, let input = try? StatusLineInput.decode(text) else { return }
        let model = self.model
        let context = message.context
        onMain { model.handle(statusLine: input, context: context) }
    }

    /// MCP tool calls: progress and notes are shown and acknowledged at once; a question waits for the pick.
    private func handleTool(_ message: ClientMessage, _ connection: ClientConnection) {
        // Checked again here: the helper checks a tool call before sending it, but anything can write to the socket.
        guard let text = message.payload, let tool = (try? WireCoding.decode(NotchTool.self, from: Data(text.utf8)))?.sanitized else {
            connection.reply(ServerReply(ok: false, error: "Masthead could not read the tool call."))
            return
        }
        let model = self.model
        let agent = message.agent ?? .claude
        let context = message.context
        let cwd = message.cwd
        switch tool {
        case .progress(let text, let title, let percent, let done):
            onMain { model.showProgress(message: text, title: title, percent: percent, done: done, agent: agent, context: context, cwd: cwd) }
            connection.reply(ServerReply(message: done ? "Cleared the status in the notch." : "Shown in the notch.", ok: true))
        case .notify(let text, let title, let level):
            onMain { model.showNote(message: text, title: title, level: level, agent: agent, context: context, cwd: cwd) }
            connection.reply(ServerReply(message: "Shown in the notch.", ok: true))
        case .task(let title, let due, let notes):
            let tasks = self.tasks
            onMain {
                guard let list = tasks?(), list.access == .allowed else {
                    connection.reply(ServerReply(ok: false, error: "The user hasn't turned on tasks in Masthead (it needs Reminders access). Mention the follow-up in the chat instead."))
                    return
                }
                let from = agent == .claudeApp ? "From a Claude app chat" : "From \(agent.displayName) in \(projectName(cwd))"
                guard let added = list.add([title, due].compactMap { $0 }.joined(separator: " "), notes: notes.map { "\($0)\n\(from)" } ?? from) else {
                    connection.reply(ServerReply(ok: false, error: "Masthead could not add the task."))
                    return
                }
                let when = TaskSchedule.label(added, twentyFourHour: true).map { ", due \($0)" } ?? ""
                connection.reply(ServerReply(message: "Added to the user's tasks: \(added.title)\(when).", ok: true))
            }
        case .ask(let question, let options, let detail, _):
            onMain {
                guard let id = model.addQuestion(question: question, options: options, detail: detail, agent: agent, context: context,
                                                 cwd: cwd, connection: connection) else { return }
                connection.watchForHangup { model.dropQuestion(id) }
            }
        }
    }

    private func handleDebugAnswer(_ message: ClientMessage, _ connection: ClientConnection) {
        guard let decision = message.decision, decision != .ask else {
            connection.reply(ServerReply(ok: false, error: "debug-answer needs allow, deny or always"))
            return
        }
        let choice: ApprovalChoice = message.payload == "always" ? .alwaysAllow : decision == .deny ? .deny : .allow
        let model = self.model
        // "debug-answer 2" picks option 2 of the waiting question.
        if let number = message.payload.flatMap(Int.init) {
            onMain {
                guard let question = model.currentQuestion, question.options.indices.contains(number - 1) else {
                    connection.reply(ServerReply(ok: false, error: "no question with an option \(number) is waiting"))
                    return
                }
                model.answerQuestion(question.id, option: number - 1)
                connection.reply(ServerReply(message: "picked \(question.options[number - 1])", ok: true))
            }
            return
        }
        // "debug-answer questions 2|1,3|=typed" answers Claude's questions: option numbers, or "=" and your own words.
        if let spec = message.payload, spec.hasPrefix("questions:") {
            let parts = spec.dropFirst("questions:".count).split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            let picks = parts.map { $0.hasPrefix("=") ? [] : $0.split(separator: ",").compactMap { Int($0).map { $0 - 1 } } }
            let other = parts.map { $0.hasPrefix("=") ? String($0.dropFirst()) : "" }
            onMain {
                guard let current = model.currentApproval, current.questions != nil,
                      model.answerQuestionsForTest(current.id, picks: picks, other: other) else {
                    connection.reply(ServerReply(ok: false, error: "no question card with that many questions is waiting"))
                    return
                }
                connection.reply(ServerReply(message: "answered", ok: true))
            }
            return
        }
        let notes = message.payload.flatMap { $0.hasPrefix("notes:") ? String($0.dropFirst(6)) : nil }
        onMain {
            guard let current = model.currentApproval else {
                connection.reply(ServerReply(ok: false, error: "nothing is waiting"))
                return
            }
            if choice == .alwaysAllow && current.alwaysAllowText == nil {
                connection.reply(ServerReply(ok: false, error: "this request offers no rule to save"))
                return
            }
            model.answer(current.id, choice, message: notes)
            connection.reply(ServerReply(message: "\(choice.rawValue): \(current.payload.toolName) in \(current.payload.projectName)", ok: true))
        }
    }

    private func handleStatus(_ connection: ClientConnection) {
        let statusText = self.statusText
        onMain { connection.reply(ServerReply(message: statusText?() ?? "", ok: true)) }
    }

    private func handleExpand(_ message: ClientMessage, _ connection: ClientConnection) {
        let setExpanded = self.setExpanded
        let on = message.payload == "on"
        onMain {
            setExpanded?(on)
            connection.reply(ServerReply(ok: true))
        }
    }

    private func handleWindow(_ message: ClientMessage, _ connection: ClientConnection) {
        let parts = (message.payload ?? "").split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2, let windowSnapshot else {
            connection.reply(ServerReply(ok: false, error: "debug-window needs setup|activity and a folder"))
            return
        }
        onMain { windowSnapshot(parts[0], parts[1]) { path in connection.reply(ServerReply(message: path, ok: !path.isEmpty)) } }
    }

    private func handleDrop(_ message: ClientMessage, _ connection: ClientConnection) {
        let paths = (message.payload ?? "").split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        let dropFiles = self.dropFiles
        onMain {
            dropFiles?(paths)
            connection.reply(ServerReply(ok: true))
        }
    }

    private func handleSnapshot(_ message: ClientMessage, _ connection: ClientConnection) {
        guard let folder = message.payload else {
            connection.reply(ServerReply(ok: false, error: "debug-snapshot needs a folder"))
            return
        }
        let snapshot = self.snapshot
        onMain { connection.reply(ServerReply(message: snapshot?(folder) ?? "", ok: true)) }
    }
}
