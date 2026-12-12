import Foundation

/// Test copies of the app, the debug-* commands and the MASTHEAD_* overrides (another socket, another settings
/// file…) are for the test scripts only. They exist in debug builds and in builds made with
/// `-Xswiftc -DMASTHEAD_TEST_HOOKS` (`scripts/bundle.sh test`). The app that ships has none of them, so an
/// environment variable can never turn a real copy into one that answers requests without a click, or point its
/// helper at another socket.
public enum TestHooks {
    public static var compiledIn: Bool {
        #if DEBUG || MASTHEAD_TEST_HOOKS
        return true
        #else
        return false
        #endif
    }

    /// The process environment as the app and its helper may read it: without the MASTHEAD_* overrides unless
    /// test hooks are compiled in.
    public static let environment: [String: String] = filtered(ProcessInfo.processInfo.environment, compiledIn: compiledIn)

    /// MASTHEAD_DEBUG (the helper's notes on stderr) changes nothing the app does, so it always passes.
    public static func filtered(_ environment: [String: String], compiledIn: Bool) -> [String: String] {
        guard !compiledIn else { return environment }
        return environment.filter { !$0.key.hasPrefix("MASTHEAD_") || $0.key == "MASTHEAD_DEBUG" }
    }
}

extension Double {
    /// The nearest whole number, for display and keys. Never traps: a number from outside (a hook payload, a tool
    /// call) can be far beyond what an Int holds, and a plain Int(…) of it stops the program.
    public var wholeNumber: Int {
        guard isFinite else { return 0 }
        return Int(Swift.max(-9.0e15, Swift.min(9.0e15, rounded())))
    }
}
