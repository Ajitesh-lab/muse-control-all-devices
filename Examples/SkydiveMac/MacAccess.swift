import AppKit
import ApplicationServices

/// Reads controls through macOS Accessibility.
@MainActor enum MacAccess {
    private static let system: AXUIElement = {
        let element = AXUIElementCreateSystemWide()
        // An app that hangs must not hold up Stop.
        AXUIElementSetMessagingTimeout(element, 0.4)
        return element
    }()
    private static let actionable: Set<String> = [
        "AXButton", "AXMenuItem", "AXMenuBarItem", "AXMenuButton", "AXPopUpButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXSwitch", "AXTab",
        "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXCell", "AXRow",
    ]

    static func app(_ pid: pid_t) -> AXUIElement {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 0.4)
        return element
    }

    static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
    }
    static func text(_ element: AXUIElement, _ name: String) -> String { value(element, name) as? String ?? "" }

    static func child(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let result = value(element, name), CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return (result as! AXUIElement)
    }

    /// The place on the screen, in points from the top left of the main display.
    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = value(element, kAXPositionAttribute), let size = value(element, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    /// What a control calls itself. Never the content of a text field.
    static func label(_ element: AXUIElement, role: String) -> String {
        var names = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute]
        if !MacFocus.textRoles.contains(role) { names += [kAXValueAttribute] }
        names.append(kAXHelpAttribute)
        for name in names {
            let text = text(element, name).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return String(text.prefix(200)) }
        }
        if let title = child(element, kAXTitleUIElementAttribute) { return String(text(title, kAXValueAttribute).prefix(200)) }
        return ""
    }

    struct Hit { let pid: pid_t; let role: String; let label: String; let frame: CGRect }

    /// The control at a point: the button around the words, if there is one.
    static func hit(_ point: CGPoint) -> Hit? {
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success, let found else { return nil }
        var pid: pid_t = 0
        AXUIElementGetPid(found, &pid)
        func describe(_ element: AXUIElement, _ role: String) -> Hit {
            Hit(pid: pid, role: role, label: label(element, role: role), frame: frame(element) ?? .zero)
        }
        let first = describe(found, text(found, kAXRoleAttribute))
        var element = found, words = first.label
        for _ in 0..<6 {
            let role = text(element, kAXRoleAttribute)
            if actionable.contains(role) {
                let result = describe(element, role)
                // A button often leaves its name to the words inside it.
                return result.label.isEmpty ? Hit(pid: pid, role: role, label: words, frame: result.frame) : result
            }
            if words.isEmpty { words = label(element, role: role) }
            guard let parent = child(element, kAXParentAttribute) else { break }
            element = parent
        }
        return first
    }

    /// The page a browser shows. The window often says so itself. Otherwise look for the page inside it.
    static func page(_ window: AXUIElement) -> String? {
        let address = text(window, kAXDocumentAttribute)
        if !address.isEmpty { return address }
        var queue = [window], next = 0, bar: String?
        while next < queue.count, next < 400 {
            let element = queue[next], role = text(element, kAXRoleAttribute)
            next += 1
            if role == "AXWebArea" { return (value(element, kAXURLAttribute) as? URL)?.absoluteString }
            if bar == nil, role == kAXTextFieldRole { bar = value(element, kAXValueAttribute) as? String }
            queue += value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        // An empty address bar and no page is an empty tab.
        return bar?.isEmpty == true && next == queue.count ? "about:blank" : nil
    }

    private static let named: Set<String> = actionable.subtracting(["AXCell", "AXRow", "AXMenuBarItem"]).union(["AXDisclosureTriangle", "AXSlider", "AXIncrementor"])

    /// Every button, link and field that shows in the window that is used, and in its open menus. A huge page is cut short rather than waited for.
    static func controls(_ pid: pid_t, within area: CGRect) -> [Hit] {
        let names = [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute, kAXTitleAttribute, kAXDescriptionAttribute] as CFArray
        let menu = child(app(pid), kAXMenuBarAttribute).flatMap { (value($0, kAXSelectedChildrenAttribute) as? [AXUIElement])?.first }
        var queue = [menu, child(app(pid), kAXFocusedWindowAttribute)].compactMap { $0 }, next = 0, found = [Hit]()
        let deadline = Date().addingTimeInterval(0.15)
        while next < queue.count, next < 4000, found.count < 300, Date() < deadline {
            let element = queue[next]
            next += 1
            var result: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, names, [], &result) == .success, let values = result as? [AnyObject], values.count == 6 else { continue }
            let role = values[0] as? String ?? ""
            var origin = CGPoint.zero, size = CGSize.zero
            if CFGetTypeID(values[1]) == AXValueGetTypeID() { AXValueGetValue(values[1] as! AXValue, .cgPoint, &origin) }
            if CFGetTypeID(values[2]) == AXValueGetTypeID() { AXValueGetValue(values[2] as! AXValue, .cgSize, &size) }
            let place = CGRect(origin: origin, size: size)
            // Whatever is scrolled out of sight is skipped with everything in it.
            if size.width > 1, size.height > 1, !place.intersects(area) { continue }
            queue += values[3] as? [AXUIElement] ?? []
            guard named.contains(role), size.width > 3, size.height > 3, area.contains(CGPoint(x: place.midX, y: place.midY)) else { continue }
            let short = [values[4], values[5]].compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
            let name = short ?? label(element, role: role)
            if !name.isEmpty { found.append(Hit(pid: pid, role: role, label: name, frame: place)) }
        }
        return found
    }

    /// Without the Apple menu, which is off limits.
    static func menus(_ pid: pid_t) -> [(title: String, frame: CGRect)] {
        guard let bar = child(app(pid), kAXMenuBarAttribute) else { return [] }
        return (value(bar, kAXChildrenAttribute) as? [AXUIElement] ?? []).dropFirst().compactMap { item in
            let title = text(item, kAXTitleAttribute)
            guard !title.isEmpty, let frame = frame(item), frame.width > 0 else { return nil }
            return (title, frame)
        }
    }

    static func isMenuBarOpen(_ pid: pid_t) -> Bool {
        guard let bar = child(app(pid), kAXMenuBarAttribute) else { return false }
        return (value(bar, kAXSelectedChildrenAttribute) as? [AXUIElement])?.isEmpty == false
    }

    /// A floating panel of another app can take the keys without coming to the front.
    static func isKeyboardElsewhere(_ pid: pid_t) -> Bool {
        guard let other = child(system, kAXFocusedApplicationAttribute) else { return false }
        var owner: pid_t = 0
        AXUIElementGetPid(other, &owner)
        return owner != pid
    }

    static func hasSheet(_ window: AXUIElement) -> Bool {
        text(window, kAXRoleAttribute) == kAXSheetRole
            || (value(window, kAXChildrenAttribute) as? [AXUIElement] ?? []).contains { text($0, kAXRoleAttribute) == kAXSheetRole }
    }

    /// The arrow keys can reach it from another menu.
    static func isAppleMenuOpen(_ pid: pid_t) -> Bool {
        guard let bar = child(app(pid), kAXMenuBarAttribute), let open = (value(bar, kAXSelectedChildrenAttribute) as? [AXUIElement])?.first,
              let first = (value(bar, kAXChildrenAttribute) as? [AXUIElement])?.first else { return false }
        return CFEqual(open, first)
    }

    static func focus(_ pid: pid_t, isBrowser: Bool) -> MacFocus? {
        guard !isKeyboardElsewhere(pid) else { return nil }
        guard let element = child(app(pid), kAXFocusedUIElementAttribute) else { return nil }
        let role = text(element, kAXRoleAttribute)
        var parent = child(element, kAXParentAttribute), inWeb = false
        for _ in 0..<60 {
            guard let next = parent else { break }
            if text(next, kAXRoleAttribute) == "AXWebArea" { inWeb = true; break }
            parent = child(next, kAXParentAttribute)
        }
        // Web editors such as Google Docs report their own kind of text field.
        return MacFocus(role: role, subrole: text(element, kAXSubroleAttribute), label: label(element, role: role), inWeb: inWeb,
                        address: isBrowser && !inWeb && MacFocus.textRoles.contains(role) ? value(element, kAXValueAttribute) as? String : nil)
    }

    static func defaultButton(_ pid: pid_t) -> String? {
        guard let window = child(app(pid), kAXFocusedWindowAttribute) else { return nil }
        let sheet = (value(window, kAXChildrenAttribute) as? [AXUIElement])?.first { text($0, kAXRoleAttribute) == kAXSheetRole }
        for place in [sheet, window].compactMap({ $0 }) {
            if let button = child(place, kAXDefaultButtonAttribute) { return label(button, role: kAXButtonRole) }
        }
        return nil
    }

    /// Web browsers and web-based apps describe their pages only once asked to.
    static func wake(_ pid: pid_t, isBrowser: Bool) -> [String] {
        let element = app(pid)
        // Leave alone what VoiceOver or another tool has already turned on.
        let names = (["AXManualAccessibility"] + (isBrowser ? ["AXEnhancedUserInterface"] : [])).filter { value(element, $0) as? Bool != true }
        names.forEach { AXUIElementSetAttributeValue(element, $0 as CFString, true as CFBoolean) }
        return names
    }
    static func restore(_ pid: pid_t, _ names: [String]) {
        names.forEach { AXUIElementSetAttributeValue(app(pid), $0 as CFString, false as CFBoolean) }
    }
}
