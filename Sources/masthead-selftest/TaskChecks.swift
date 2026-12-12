import MastheadCore
import Foundation

// MARK: Tasks and quick notes

func checkTasks() {
    checkTaskParser()
    checkTaskSchedule()
    checkNotesLines()
}

private let calendar = Calendar.current

/// Today at 10:30 local time. macOS's date reader works out "tomorrow" and weekdays from the real date, so the
/// checks use the real day too; a fixed date would pass only on that day.
private let now = calendar.date(bySettingHour: 10, minute: 30, second: 0, of: Date())!

private func at(dayOffset: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    calendar.date(byAdding: .day, value: dayOffset, to: calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now)!)!
}

private func checkTaskParser() {
    let plain = TaskParser.parse("  buy milk ", now: now)
    check(plain.title == "buy milk" && plain.due == nil && !plain.hasTime, "tasks: no date, just a title")

    let tomorrow5 = TaskParser.parse("review PR tomorrow 5pm", now: now)
    check(tomorrow5.title == "review PR", "tasks: the date words leave the title (\(tomorrow5.title))")
    check(tomorrow5.due == at(dayOffset: 1, 17) && tomorrow5.hasTime, "tasks: tomorrow 5pm (\(String(describing: tomorrow5.due)))")

    let atTime = TaskParser.parse("call mom at 6pm", now: now)
    check(atTime.title == "call mom" && atTime.due == at(dayOffset: 0, 18), "tasks: \"at 6pm\" today, and the \"at\" goes too (\(atTime.title), \(String(describing: atTime.due)))")

    let passed = TaskParser.parse("standup 9:00", now: now)
    check(passed.due == at(dayOffset: 1, 9) && passed.hasTime, "tasks: a time already past today means tomorrow (\(String(describing: passed.due)))")

    let dayOnly = TaskParser.parse("send invoice tomorrow", now: now)
    check(dayOnly.title == "send invoice" && dayOnly.due == calendar.startOfDay(for: at(dayOffset: 1, 0)) && !dayOnly.hasTime,
          "tasks: a day without a time (\(String(describing: dayOnly.due)))")

    let weekday = TaskParser.parse("demo on Monday 10am", now: now)
    check(weekday.title == "demo" && weekday.hasTime && weekday.due.map { calendar.component(.weekday, from: $0) == 2 && calendar.component(.hour, from: $0) == 10
                && $0 >= calendar.startOfDay(for: now) } == true, "tasks: a weekday with a time (\(weekday.title), \(String(describing: weekday.due)))")
    let bare = TaskParser.parse("lunch 13:15", now: now)
    check(bare.title == "lunch" && bare.due == at(dayOffset: 0, 13, 15), "tasks: a bare time is read on the 24-hour clock, today if still ahead (\(String(describing: bare.due)))")
    let dayAndBare = TaskParser.parse("review tomorrow 9:00", now: now)
    check(dayAndBare.due == at(dayOffset: 1, 9), "tasks: a day with a bare time (\(String(describing: dayAndBare.due)))")
    let evening = TaskParser.parse("deploy at 9pm", now: now)
    check(evening.due == at(dayOffset: 0, 21), "tasks: pm is the evening (\(String(describing: evening.due)))")

    let onlyDate = TaskParser.parse("tomorrow 9am", now: now)
    check(onlyDate.title == "tomorrow 9am" && onlyDate.due != nil, "tasks: a date alone keeps it as the title")
}

private func checkTaskSchedule() {
    let tasks = [
        TaskItem(id: "later", title: "Later", due: at(dayOffset: 3, 9), hasTime: true),
        TaskItem(id: "inbox", title: "Inbox", due: nil),
        TaskItem(id: "today", title: "Today", due: at(dayOffset: 0, 15), hasTime: true),
        TaskItem(id: "late", title: "Late", due: at(dayOffset: 0, 9), hasTime: true),
        TaskItem(id: "done", title: "Done", due: at(dayOffset: 0, 11), hasTime: true, done: true),
        TaskItem(id: "allday", title: "All day", due: calendar.startOfDay(for: now), hasTime: false),
    ]
    check(TaskSchedule.ordered(tasks, now: now).map(\.id) == ["late", "allday", "today", "inbox", "later"],
          "tasks: overdue, today, no date, later; done ones hidden (\(TaskSchedule.ordered(tasks, now: now).map(\.id)))")
    check(TaskSchedule.group(tasks[5], now: now) == .today, "tasks: a day-only task is today all day, never overdue that day")
    check(TaskSchedule.dueBetween(tasks, since: at(dayOffset: 0, 8, 59), now: at(dayOffset: 0, 9, 0)).map(\.id) == ["late"], "tasks: pops up once its time comes")
    check(TaskSchedule.dueBetween(tasks, since: at(dayOffset: 0, 9, 0), now: at(dayOffset: 0, 9, 1)).isEmpty, "tasks: not again after that")
    check(TaskSchedule.dueBetween(tasks, since: at(dayOffset: -1, 0), now: at(dayOffset: 1, 0)).allSatisfy { $0.hasTime && !$0.done },
          "tasks: day-only and done tasks never pop up")
    check(TaskSchedule.label(tasks[2], now: now, twentyFourHour: true) == "15:00", "tasks: today shows the time")
    check(TaskSchedule.label(tasks[2], now: now, twentyFourHour: false) == "3:00 PM", "tasks: on a 12-hour Mac the time reads 3:00 PM")
    check(TaskSchedule.label(tasks[3], now: now) == "1h overdue", "tasks: overdue says by how much")
    let tomorrow5 = TaskItem(title: "t", due: at(dayOffset: 1, 17), hasTime: true)
    check(TaskSchedule.label(tomorrow5, now: now, twentyFourHour: true) == "Tomorrow 17:00", "tasks: tomorrow with a time")
    check(TaskSchedule.label(tomorrow5, now: now, twentyFourHour: false) == "Tomorrow 5:00 PM", "tasks: tomorrow with a 12-hour time")
    check(TaskSchedule.label(TaskItem(title: "t", due: at(dayOffset: 1, 0, 5), hasTime: true), now: now, twentyFourHour: false) == "Tomorrow 12:05 AM", "tasks: just past midnight is 12:05 AM")
    check(TaskSchedule.label(TaskItem(title: "t", due: at(dayOffset: 1, 0), hasTime: false), now: now, twentyFourHour: false) == "Tomorrow", "tasks: a day-only task has no time either way")
    check(TaskSchedule.label(tasks[1], now: now) == nil, "tasks: no date, no label")
}

private func checkNotesLines() {
    let text = "first line\n- [ ] review code tomorrow 9am\n\nlast"
    let second = NotesText.takeLine(text, at: 15)
    check(second?.line == "review code tomorrow 9am" && second?.rest == "first line\n\nlast", "notes: ⌘↩ takes the caret's line, without its list mark")
    check(NotesText.takeLine(text, at: 0)?.line == "first line", "notes: the first line")
    check(NotesText.takeLine(text, at: (text as NSString).length)?.line == "last" && NotesText.takeLine(text, at: (text as NSString).length)?.rest == "first line\n- [ ] review code tomorrow 9am\n\n",
          "notes: the caret at the very end is on the last line")
    check(NotesText.takeLine(text, at: 42) == nil, "notes: a blank line makes no task")
    check(NotesText.takeLine("a\n", at: 2) == nil, "notes: after a final newline is an empty line")
    check(NotesText.takeLine("", at: 0) == nil, "notes: empty notes")
}
