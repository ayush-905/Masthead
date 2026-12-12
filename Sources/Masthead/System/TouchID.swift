import Foundation
import LocalAuthentication

/// Touch ID, or the Mac's password where there is no Touch ID or it fails.
@MainActor
enum TouchID {
    /// Calls `done` on the main actor with whether the person approved, and why not if they didn't.
    static func confirm(reason: String, done: @escaping @MainActor (Bool, String?) -> Void) {
        let context = LAContext()
        context.localizedCancelTitle = "Don't allow"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No Touch ID and no password set: nothing can confirm, so don't allow.
            done(false, error?.localizedDescription ?? "Touch ID and password are unavailable")
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, failure in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { done(success, failure?.localizedDescription) }
            }
        }
    }
}
