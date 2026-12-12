import MastheadCore
import Foundation

/// The recent-alerts log and the session list's moving window.
func checkAlertLogAndRowWindow() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var log = AlertLog<String>(seenAt: start)
    check(log.entries.isEmpty && log.unseenCount == 0, "alert log: starts empty")
    log.add("finished a", at: start.addingTimeInterval(10))
    log.add("failed b", at: start.addingTimeInterval(20))
    check(log.entries.map(\.alert) == ["failed b", "finished a"], "alert log: newest first")
    check(log.unseenCount == 2, "alert log: both unseen")
    check(log.markSeen(at: start.addingTimeInterval(30)), "alert log: marking seen reports it")
    check(log.unseenCount == 0 && log.entries.count == 2, "alert log: nothing unseen after")
    check(!log.markSeen(at: start.addingTimeInterval(40)) && log.seenAt == start.addingTimeInterval(30), "alert log: marking seen again changes nothing")
    log.add("waiting c", at: start.addingTimeInterval(50))
    check(log.unseenCount == 1 && log.isUnseen(log.entries[0]) && !log.isUnseen(log.entries[1]), "alert log: a later one is unseen")
    for index in 0..<30 { log.add("note \(index)", at: start.addingTimeInterval(60 + Double(index))) }
    check(log.entries.count == AlertLog<String>.maxEntries && log.entries[0].alert == "note 29", "alert log: keeps the latest \(AlertLog<String>.maxEntries)")
    let late = start.addingTimeInterval(AlertLog<String>.keepSeconds + 75)
    check(log.prune(now: late) && log.entries.allSatisfy { late.timeIntervalSince($0.at) <= AlertLog<String>.keepSeconds }, "alert log: old ones go")
    check(!log.prune(now: late), "alert log: pruning again changes nothing")
    log.clear()
    check(log.entries.isEmpty && log.unseenCount == 0, "alert log: clear empties it")

    check(RowWindow.clamp(first: 3, count: 4, size: 6) == 0, "row window: a short list starts at the top")
    check(RowWindow.clamp(first: 9, count: 10, size: 6) == 4, "row window: can't run past the end")
    check(RowWindow.clamp(first: -2, count: 10, size: 6) == 0, "row window: never negative")
    check(RowWindow.first(showing: 6, first: 0, count: 10, size: 6) == 1, "row window: follows the highlight down")
    check(RowWindow.first(showing: 2, first: 4, count: 10, size: 6) == 2, "row window: follows the highlight up")
    check(RowWindow.first(showing: 5, first: 2, count: 10, size: 6) == 2, "row window: stays when the row is in view")
}
