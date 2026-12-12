import Foundation

/// The JSON a Claude Code `PermissionRequest` hook prints on stdout.
public enum ClaudeHookOutput {
    /// Returns nil for `ask`: the hook then prints nothing and Claude Code shows its own prompt.
    /// `updatedPermissions` (allow only) are rules Claude Code saves so it stops asking: "Always allow".
    /// `updatedInput` (allow only) replaces the tool's input, e.g. AskUserQuestion with the person's answers filled in.
    public static func permissionRequest(decision: Decision, message: String?, updatedPermissions: [JSONValue]? = nil,
                                         updatedInput: JSONValue? = nil) -> String? {
        let behavior: String
        switch decision {
        case .allow: behavior = "allow"
        case .deny: behavior = "deny"
        case .ask: return nil
        }
        // Claude Code only reads a message on deny; it tells the model why it was stopped.
        let output = Output(hookSpecificOutput: .init(
            hookEventName: "PermissionRequest",
            decision: .init(
                behavior: behavior,
                message: decision == .deny ? message : nil,
                updatedPermissions: decision == .allow && updatedPermissions?.isEmpty == false ? updatedPermissions : nil,
                updatedInput: decision == .allow ? updatedInput : nil
            )
        ))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(output) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private struct Output: Encodable {
        let hookSpecificOutput: Specific
    }

    private struct Specific: Encodable {
        let hookEventName: String
        let decision: Behavior
    }

    private struct Behavior: Encodable {
        let behavior: String
        let message: String?
        let updatedPermissions: [JSONValue]?
        let updatedInput: JSONValue?
    }
}
