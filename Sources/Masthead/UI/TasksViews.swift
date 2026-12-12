import AppKit
import MastheadCore
import SwiftUI

// MARK: - Tasks page

/// Tasks in the notch: add one in plain words, tick it off, hover (or right-click) for snooze and delete.
struct TasksPage: View {
    @ObservedObject var tasks: TasksModel
    @State private var text = ""
    static let maxRows = 7

    var body: some View {
        switch tasks.access {
        case .allowed: list
        case .notAsked:
            VStack(alignment: .leading, spacing: 8) {
                Text("Tasks live in a Reminders list called “Masthead”, so they reach your iPhone too. macOS asks once whether Masthead may use Reminders.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
                Button("Use Reminders") { tasks.requestAccess() }
                    .buttonStyle(NotchButtonStyle(kind: .primary))
            }
        case .denied:
            VStack(alignment: .leading, spacing: 8) {
                Text("Masthead isn't allowed to use Reminders. Allow it in System Settings → Privacy & Security → Reminders, then come back here.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open System Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders") { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(NotchButtonStyle(kind: .secondary))
            }
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.orange)
                TextField("Add a task, e.g. “review PR tomorrow 5pm”", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .onSubmit(add)
                if let when = preview {
                    Label(when, systemImage: "calendar")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.orange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.orange.opacity(0.15)))
                        .fixedSize()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.08)))

            if tasks.items.isEmpty {
                Text("Nothing to do. Add one above, or ask Claude to add a follow-up.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.62))
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 2) {
                    ForEach(tasks.items.prefix(Self.maxRows)) { task in
                        TaskRow(task: task, tasks: tasks)
                    }
                }
                if tasks.items.count > Self.maxRows {
                    Button("+\(tasks.items.count - Self.maxRows) more in Reminders") { tasks.openReminders() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.62))
                        .padding(.leading, 8)
                }
            }
        }
    }

    /// When the typed words say, e.g. "Tomorrow 17:00", as they are read.
    private var preview: String? {
        let parsed = TaskParser.parse(text)
        guard let due = parsed.due, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return TaskSchedule.label(TaskItem(title: parsed.title, due: due, hasTime: parsed.hasTime))
    }

    private func add() {
        guard tasks.add(text) != nil else { return }
        text = ""
    }
}

struct TaskRow: View {
    let task: TaskItem
    @ObservedObject var tasks: TasksModel
    @State private var hovering = false
    @State private var ticked = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let group = TaskSchedule.group(task, now: context.date)
            HStack(spacing: 9) {
                Button(action: tick) {
                    Image(systemName: ticked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14))
                        .foregroundStyle(ticked ? SessionStatus.done.color : group == .overdue ? SessionStatus.failed("").color : .white.opacity(0.45))
                }
                .buttonStyle(.plain)
                .help("Done")
                .accessibilityLabel("Done")
                VStack(alignment: .leading, spacing: 1) {
                    Text(task.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .strikethrough(ticked)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let notes = task.notes.map(firstLine), !notes.isEmpty {
                        Text(notes)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if hovering {
                    HStack(spacing: 2) {
                        action("moon.zzz", "Snooze 1 hour") { tasks.snooze(task.id, minutes: 60) }
                        action("sunrise", "Tomorrow at 9:00") { tasks.moveToTomorrowMorning(task.id) }
                        action("trash", "Delete") { tasks.delete(task.id) }
                    }
                }
                if let label = TaskSchedule.label(task, now: context.date) {
                    Text(label)
                        .font(.system(size: 11, weight: group == .overdue ? .semibold : .regular))
                        .monospacedDigit()
                        .foregroundStyle(group == .overdue ? SessionStatus.failed("").color : group == .today ? Color.orange : .white.opacity(0.45))
                        .fixedSize()
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(hovering ? 0.08 : 0.04)))
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Done", action: tick)
            Button("Snooze 1 Hour") { tasks.snooze(task.id, minutes: 60) }
            Button("Tomorrow at 9:00") { tasks.moveToTomorrowMorning(task.id) }
            Divider()
            Button("Delete") { tasks.delete(task.id) }
            Button("Open Reminders") { tasks.openReminders() }
        }
    }

    /// One of the small buttons a row shows under the pointer. It is shorter than the title's line, so
    /// showing it never changes the row's height (the notch sizes itself from a copy that is never hovered).
    private func action(_ symbol: String, _ label: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.7))
                .frame(width: 20, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    /// A tick shows for a moment before the task leaves the list.
    private func tick() {
        ticked = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { tasks.complete(task.id) }
    }
}

// MARK: - Notes page

/// A scratch pad that saves as you type. ⌘↩ makes the caret's line a task.
struct NotesPage: View {
    @ObservedObject var tasks: TasksModel
    @State private var added: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                NotesEditor(text: $tasks.notes) { location in
                    guard tasks.access == .allowed, let task = tasks.noteLineToTask(at: location) else { return }
                    added = task.title
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if added == task.title { added = nil } }
                }
                if tasks.notes.isEmpty {
                    Text("Jot anything: links, commands, what to tell the team…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.5))
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 190)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.06)))
            if let added {
                Label("Added “\(added)” to Tasks", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(SessionStatus.done.color)
            }
        }
    }
}

/// A plain-text editor for the dark notch, with ⌘↩ handed to `onCommandReturn` (with the caret's place).
struct NotesEditor: NSViewRepresentable {
    @Binding var text: String
    let onCommandReturn: (Int) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let textView = NotesTextView()
        textView.delegate = context.coordinator
        textView.onCommandReturn = { [weak textView] in
            guard let textView else { return }
            onCommandReturn(textView.selectedRange().location)
        }
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = .systemFont(ofSize: 12.5)
        textView.textColor = .white
        textView.insertionPointColor = .white
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.string = text
        scroll.documentView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scroll.documentView as? NSTextView, textView.string != text else { return }
        let selection = textView.selectedRange()
        textView.string = text
        textView.setSelectedRange(NSRange(location: min(selection.location, (text as NSString).length), length: 0))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NotesEditor

        init(_ parent: NotesEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
        }
    }
}

final class NotesTextView: NSTextView {
    var onCommandReturn: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let returnKey: UInt16 = 36, enter: UInt16 = 76
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command, event.keyCode == returnKey || event.keyCode == enter {
            onCommandReturn?()
            return
        }
        super.keyDown(with: event)
    }
}

// MARK: - Reminder alert

enum ReminderAction {
    case done
    case snooze
}

/// The pop-up when a task's time comes: its title, any notes, Snooze 10 minutes and Done.
struct ReminderToast: View {
    let toast: Toast
    let act: (ReminderAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "bell.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.orange)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Reminder")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                    Text(toast.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail = toast.detail, !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Snooze 10 min") { act(.snooze) }
                    .buttonStyle(NotchButtonStyle(kind: .secondary))
                Button("Done") { act(.done) }
                    .buttonStyle(NotchButtonStyle(kind: .primary))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
