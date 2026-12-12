import Carbon
import Foundation

/// A system-wide keyboard shortcut. Carbon hot keys need no Accessibility permission. One event handler serves every
/// shortcut and calls the one whose id was pressed.
final class HotKey {
    /// ⌃⌥N, "N for notch". Chosen because macOS and common apps leave it free.
    static let openNotch = (keyCode: UInt32(kVK_ANSI_N), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥N")
    /// ⌃⌥F, "F for focus": starts a focus session, or pauses and resumes the one running.
    static let focus = (keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥F")

    /// ⌃⌥V opens the clipboard history ("V" as in paste; Option-V alone types a character).
    static let clipboard = (keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥V")

    /// ⌃⌥A allows and ⌃⌥D denies the request on show, from any app. Registered only while a request waits.
    static let allow = (keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥A")
    static let deny = (keyCode: UInt32(kVK_ANSI_D), modifiers: UInt32(controlKey | optionKey), label: "⌃⌥D")
    /// The two answer keys are registered right now; the card's hint line follows this.
    static var answerKeysOn = false

    private static var actions: [UInt32: () -> Void] = [:]
    private static var handlerRef: EventHandlerRef?
    private static var nextId: UInt32 = 1

    private let id: UInt32
    private var hotKeyRef: EventHotKeyRef?

    /// Returns nil if another app already owns the shortcut.
    init?(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        guard Self.installHandler() else { return nil }
        id = Self.nextId
        Self.nextId += 1
        let hotKeyId = EventHotKeyID(signature: OSType(0x4352_4E53), id: id) // "CRNS"
        guard RegisterEventHotKey(keyCode, modifiers, hotKeyId, GetApplicationEventTarget(), 0, &hotKeyRef) == noErr else { return nil }
        Self.actions[id] = action
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        Self.actions[id] = nil
    }

    private static func installHandler() -> Bool {
        if handlerRef != nil { return true }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var pressed = EventHotKeyID()
            let found = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                          MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            guard found == noErr, let action = HotKey.actions[pressed.id] else { return OSStatus(eventNotHandledErr) }
            action()
            return noErr
        }, 1, &eventType, nil, &handlerRef)
        return status == noErr
    }
}
