import MastheadCore
import Foundation

// MARK: Focus timer

func checkFocus() {
    let start = Date(timeIntervalSince1970: 2_000_000)
    var session = FocusSession(minutes: 25, now: start)
    check(session.remaining(now: start) == 1500 && !session.isPaused, "focus: 25 minutes to go at the start")
    check(FocusText.clock(session.remaining(now: start)) == "25:00", "focus: reads 25:00")
    check(FocusText.clock(session.remaining(now: start.addingTimeInterval(0.4))) == "25:00", "focus: rounds up, so a part second still counts")
    check(session.remaining(now: start.addingTimeInterval(600)) == 900, "focus: counts down")

    session.pause(now: start.addingTimeInterval(600))
    check(session.isPaused && session.remaining(now: start.addingTimeInterval(9000)) == 900, "focus: a pause stops the clock")
    check(!session.isOver(now: start.addingTimeInterval(99_999)), "focus: a paused session never runs out")
    session.resume(now: start.addingTimeInterval(1200))
    check(session.remaining(now: start.addingTimeInterval(1200)) == 900, "focus: resumes where it stopped")
    session.add(minutes: 5)
    check(session.remaining(now: start.addingTimeInterval(1200)) == 1200 && session.plannedSeconds == 1800, "focus: +5 minutes")
    check(session.focusedSeconds(now: start.addingTimeInterval(1500)) == 900, "focus: time focused leaves out the pause")
    check(session.isOver(now: start.addingTimeInterval(2400)) && session.remaining(now: start.addingTimeInterval(9999)) == 0, "focus: over at the end, never below zero")

    var paused = FocusSession(minutes: 10, now: start)
    paused.pause(now: start)
    paused.add(minutes: 5)
    check(paused.remaining() == 900, "focus: +5 while paused")
    check(FocusSession(minutes: 0, now: start).plannedSeconds == 60, "focus: at least a minute")

    check(FocusText.clock(3899) == "1:04:59" && FocusText.clock(0.2) == "0:01" && FocusText.clock(-3) == "0:00", "focus: clock text")
    check(FocusText.length(1500) == "25 min" && FocusText.length(3600) == "1 h" && FocusText.length(3900) == "1 h 5 min", "focus: length text")
    check(FocusText.heldSummary(["note", "finished", "failed", "finished", "note"]) == "2 finished, 1 failed, 2 notes", "focus: what waited, counted")
    check(FocusText.heldSummary([]) == nil, "focus: nothing waited")
}
