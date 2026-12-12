import Foundation
import IOKit.pwr_mgt

/// Holds off idle sleep while agents work. The display may still sleep; no admin rights are needed.
@MainActor
final class KeepAwake {
    private var assertion: IOPMAssertionID = 0
    private(set) var isHeld = false

    func update(hold: Bool) {
        if hold && !isHeld {
            let reason = "Masthead: coding agents are working" as CFString
            if IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                           IOPMAssertionLevel(kIOPMAssertionLevelOn), reason, &assertion) == kIOReturnSuccess {
                isHeld = true
                log("keeping the Mac awake while agents work")
            }
        } else if !hold && isHeld {
            IOPMAssertionRelease(assertion)
            isHeld = false
            log("letting the Mac sleep again")
        }
    }
}
