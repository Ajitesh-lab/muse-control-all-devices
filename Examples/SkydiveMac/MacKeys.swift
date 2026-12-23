import AppKit
import Carbon.HIToolbox

/// A shortcut that works whichever app is in front.
@MainActor final class MacHotKey {
    enum Kind: UInt32 {
        case stop = 1, talk = 2
        var label: String { self == .stop ? "Control-Option-Command-Period" : "Control-Space" }
        fileprivate var code: Int { self == .stop ? kVK_ANSI_Period : kVK_Space }
        fileprivate var modifiers: Int { self == .stop ? controlKey | optionKey | cmdKey : controlKey }
    }

    private static let signature: OSType = 0x534B_5944 // "SKYD"
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let kind: Kind
    private let action: @MainActor () -> Void

    init(_ kind: Kind, action: @escaping @MainActor () -> Void) {
        self.kind = kind
        self.action = action
    }

    /// False when macOS or another app already uses the shortcut.
    func start() -> Bool {
        guard key == nil else { return true }
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var id = EventHotKeyID()
            guard let context, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                                 MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<MacHotKey>.fromOpaque(context).takeUnretainedValue()
            let pressed = id.id
            return MainActor.assumeIsolated {
                // Every shortcut's handler hears about every shortcut.
                guard pressed == owner.kind.rawValue else { return OSStatus(eventNotHandledErr) }
                owner.action()
                return noErr
            }
        }, 1, &event, me, &handler)
        let id = EventHotKeyID(signature: Self.signature, id: kind.rawValue)
        guard RegisterEventHotKey(UInt32(kind.code), UInt32(kind.modifiers), id, GetApplicationEventTarget(), 0, &key) == noErr else {
            stop()
            return false
        }
        return true
    }

    func stop() {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
        key = nil; handler = nil
    }
}

/// Recognizes the two ways a user takes the Mac back by hand. No system calls, so it can be tested.
struct MacGestures {
    static let escapeGap = 0.6, pushTime = 0.5, pushDistance = 80.0
    private var lastEscape = -Double.infinity
    private var push = (start: -Double.infinity, distance: 0.0)

    /// True for the second of two quick presses.
    mutating func escape(at time: Double) -> Bool {
        let isSecond = time - lastEscape <= Self.escapeGap
        lastEscape = isSecond ? -Double.infinity : time
        return isSecond
    }
    mutating func otherKey() { lastEscape = -Double.infinity }

    /// True for a real movement. A nudge of the desk is not one.
    mutating func moved(_ distance: Double, at time: Double) -> Bool {
        if time - push.start > Self.pushTime { push = (time, 0) }
        push.distance += distance
        guard push.distance >= Self.pushDistance else { return false }
        push = (-Double.infinity, 0)
        return true
    }
}

/// Notices the user's own hands on the mouse and the Escape key. It keeps nothing and looks at no other key.
@MainActor final class MacUserWatch {
    private var monitors = [Any]()
    private var gestures = MacGestures()
    private let onEscapeTwice: () -> Void, onMove: () -> Void

    init(onEscapeTwice: @escaping () -> Void, onMove: @escaping () -> Void) {
        self.onEscapeTwice = onEscapeTwice
        self.onMove = onMove
    }

    func start() {
        guard monitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.keyDown, .mouseMoved, .leftMouseDragged]
        let local: (NSEvent) -> NSEvent? = { [weak self] event in self?.see(event); return event }
        monitors = [NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] in self?.see($0) },
                    NSEvent.addLocalMonitorForEvents(matching: mask, handler: local)].compactMap { $0 }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    private func see(_ event: NSEvent) {
        guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != MacInput.mark else { return }
        if event.type != .keyDown {
            if gestures.moved(hypot(event.deltaX, event.deltaY), at: event.timestamp) { onMove() }
        } else if event.keyCode == UInt16(kVK_Escape) {
            if !event.isARepeat, gestures.escape(at: event.timestamp) { onEscapeTwice() }
        } else { gestures.otherKey() }
    }
}
