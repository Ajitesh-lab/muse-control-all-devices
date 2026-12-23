import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Sends mouse and keyboard input. Every call is complete: nothing stays held down.
@MainActor enum MacInput {
    private static let named: [String: Int] = [
        "return": kVK_Return, "tab": kVK_Tab, "space": kVK_Space, "delete": kVK_Delete, "forwarddelete": kVK_ForwardDelete, "escape": kVK_Escape,
        "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow,
        "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
    ]
    private static let failed = MuseFailure("macOS did not accept the input.")
    /// Not combined with keys the user is holding.
    private static let source: CGEventSource? = {
        let source = CGEventSource(stateID: .privateState)
        source?.userData = mark
        return source
    }()
    /// Tells Muse's input from the user's own.
    nonisolated static let mark: Int64 = 0x534B_5944 // "SKYD"

    /// Where a character is on the user's keyboard, since Q and A swap places on some.
    private static func code(_ character: String) -> (code: Int, shift: Bool)? {
        guard let input = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(input, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            for shift in [false, true] {
                for code in 0..<128 where !named.values.contains(code) {
                    var dead: UInt32 = 0, length = 0, characters = [UniChar](repeating: 0, count: 4)
                    let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), shift ? UInt32(shiftKey >> 8) : 0, UInt32(LMGetKbdType()),
                                                OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &characters)
                    if status == noErr, length == 1, String(utf16CodeUnits: characters, count: 1) == character { return (code, shift) }
                }
            }
            return nil
        }
    }

    static func key(_ combo: MacCombo) throws {
        var flags = CGEventFlags()
        for modifier in combo.modifiers {
            switch modifier {
            case .command: flags.insert(.maskCommand)
            case .shift: flags.insert(.maskShift)
            case .option: flags.insert(.maskAlternate)
            case .control: flags.insert(.maskControl)
            }
        }
        let code: Int
        if let known = named[combo.key] { code = known } else {
            guard let found = Self.code(combo.key) else { throw MuseFailure("This Mac's keyboard has no \"\(combo.key)\" key.") }
            code = found.code
            if found.shift { flags.insert(.maskShift) }
        }
        // On some keyboards other characters sit on these keys, so look at the key itself.
        let screenshots = [kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6]
        guard !(flags.contains([.maskCommand, .maskShift]) && screenshots.contains(code)) else { throw MuseFailure("That shortcut is off limits.") }
        try stroke(code) { $0.flags = flags }
    }

    static func text(_ text: String) throws {
        let units = Array(text.utf16)
        try stroke(0) {
            $0.flags = []
            $0.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        }
    }

    private static func stroke(_ code: Int, _ prepare: (CGEvent) -> Void) throws {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: false) else { throw failed }
        prepare(down); prepare(up)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    static func move(_ point: CGPoint) throws {
        guard let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) else { throw failed }
        event.flags = []
        event.post(tap: .cghidEventTap)
    }

    static func click(_ point: CGPoint, _ button: MacButton) throws {
        let right = button == .right
        var events = [CGEvent]()
        for count in 1...(button == .double ? 2 : 1) {
            for type in right ? [CGEventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] {
                guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: right ? .right : .left) else { throw failed }
                event.flags = []
                event.setIntegerValueField(.mouseEventClickState, value: Int64(count))
                events.append(event)
            }
        }
        events.forEach { $0.post(tap: .cghidEventTap) }
    }

    static func scroll(_ point: CGPoint, vertical: Int32, horizontal: Int32) throws {
        // Apps ignore part of one very large scroll, so send it in pieces.
        let steps: Int32 = 6
        for _ in 0..<steps {
            guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: vertical / steps, wheel2: horizontal / steps, wheel3: 0) else { throw failed }
            event.flags = []
            event.location = point
            event.post(tap: .cghidEventTap)
        }
    }
}
