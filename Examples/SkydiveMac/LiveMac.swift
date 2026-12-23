import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

/// This Mac, for the Muse commands.
@MainActor final class LiveMac: MacDevice {
    private struct Window {
        let id: UInt32, pid: pid_t, owner: String, layer: Int, frame: CGRect, title: String
    }

    /// Moves Skydive's own panel off a point Muse is about to use. True when it had to move.
    var stepAside: ((CGPoint) -> Bool)?
    /// Set to false the moment the user stops.
    var isActive = true
    /// The user is using the mouse themself.
    var isYours = false
    var isPaused: Bool { isActive && isYours }
    private lazy var marker = MacMarker()
    private var woken = [pid_t: [String]]()
    private var apps: (at: Date, list: [(app: MacApp, url: URL)])?
    private var display: CGRect { CGDisplayBounds(CGMainDisplayID()) }

    // MARK: - State

    var blocker: String? {
        guard isActive else { return "The session has ended." }
        if isYours { return "The user has the mouse right now. Do nothing until they speak. Then carry on with whatever was unfinished, unless they ask you to stop." }
        if MacPermissions.isLocked || CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return "The Mac is locked or its screen is off. The user has to unlock it." }
        guard MacPermissions.canControl, MacPermissions.canSee else { return "Skydive is missing a macOS permission. The user has to open Skydive on the Mac." }
        return nil
    }

    private func wake(_ app: NSRunningApplication, isBrowser: Bool) {
        let pid = app.processIdentifier
        guard woken[pid] == nil, pid != getpid(), !MacGuard.isBlockedApp(bundle: app.bundleIdentifier ?? "", name: app.localizedName ?? "") else { return }
        woken[pid] = MacAccess.wake(pid, isBrowser: isBrowser)
    }

    /// Asks open browsers now, so the first command does not have to wait for them.
    func prepare() {
        let browsers = Self.browsers()
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && browsers.contains((app.bundleIdentifier ?? "").lowercased()) {
            wake(app, isBrowser: true)
        }
        _ = installed()
    }

    private static func windows() -> [Window] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[CFString: Any]] ?? []
        return list.compactMap { item in
            guard let id = item[kCGWindowNumber] as? UInt32, let pid = item[kCGWindowOwnerPID] as? pid_t, let layer = item[kCGWindowLayer] as? Int, layer >= 0,
                  (item[kCGWindowAlpha] as? Double ?? 1) > 0, let bounds = item[kCGWindowBounds] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            // Skydive's own click marker lets every click through.
            if pid == getpid(), layer == MacMarker.level.rawValue { return nil }
            return Window(id: id, pid: pid, owner: item[kCGWindowOwnerName] as? String ?? "", layer: layer, frame: frame, title: item[kCGWindowName] as? String ?? "")
        }
    }

    private static func isMenuBar(_ window: Window) -> Bool {
        window.owner == "Window Server" && window.layer == Int(CGWindowLevelForKey(.mainMenuWindow))
    }

    func front() -> MacFront? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = app.processIdentifier, bundle = app.bundleIdentifier ?? ""
        let isBrowser = Self.browsers().contains(bundle.lowercased())
        wake(app, isBrowser: isBrowser)
        let own = Self.windows().filter { $0.pid == pid && $0.frame.intersects(display) }
        let focused = MacAccess.child(MacAccess.app(pid), kAXFocusedWindowAttribute)
        let frame = focused.flatMap(MacAccess.frame)
        // The window that is typed into, and everything of this app above it, such as menus. Windows behind it stay unseen.
        let index = frame.flatMap { frame in
            own.firstIndex { abs($0.frame.minX - frame.minX) < 2 && abs($0.frame.minY - frame.minY) < 2 && abs($0.frame.width - frame.width) < 2 && abs($0.frame.height - frame.height) < 2 }
        } ?? own.firstIndex { window in
            // Some apps report a slightly different size. Anything less alike is another window, perhaps on another display.
            guard window.layer == 0, window.frame.width >= 100, window.frame.height >= 60 else { return false }
            guard let frame else { return true }
            let shared = window.frame.intersection(frame), area = shared.isNull ? 0 : shared.width * shared.height
            return area > 0.7 * window.frame.width * window.frame.height && area > 0.7 * frame.width * frame.height
        }
        let visible = index.map { Array(own[...$0]) } ?? own.filter { $0.layer > 0 }
        let title = focused.map { MacAccess.text($0, kAXTitleAttribute) } ?? ""
        let address = isBrowser ? focused.flatMap(MacAccess.page) : nil
        let problem: String? = if focused != nil, index == nil { "The active window is not on the main display. The user has to move it there." }
            else if isBrowser, focused != nil || index != nil, address == nil { "The browser does not say which page it shows. Try again in a moment." }
            else if bundle == "com.apple.systempreferences", focused.map(MacAccess.hasSheet) ?? true { "Detailed settings are off limits. The user has to change those." } else { nil }
        return MacFront(pid: pid, bundle: bundle, name: app.localizedName ?? bundle, window: index.map { own[$0].id } ?? 0, windows: visible.map(\.id),
                        titles: [title] + visible.map(\.title).filter { !$0.isEmpty && $0 != title },
                        address: address, secureInput: IsSecureEventInputEnabled(), isBrowser: isBrowser, problem: problem)
    }

    /// What to photograph. Asking macOS for its list of windows is slow, and it stays the same while the same windows show.
    private var shot: (pid: pid_t, windows: [UInt32], display: CGRect, at: Date, filter: SCContentFilter)?
    private static let shotLife = 2.0

    /// Other apps' windows are never part of the picture, so nothing has to be painted over.
    func capture(_ front: MacFront) async throws -> CGImage {
        let filter: SCContentFilter
        if let shot, shot.pid == front.pid, shot.windows == front.windows, shot.display == display, -shot.at.timeIntervalSinceNow < Self.shotLife {
            filter = shot.filter
        } else {
            let (made, isWhole) = try await self.filter(front)
            filter = made
            // A window that has only just opened may be missing. It has to be in the next picture, so do not keep this one.
            shot = isWhole ? (front.pid, front.windows, display, Date(), made) : nil
        }
        let settings = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        settings.width = Int(display.width * scale)
        settings.height = Int(display.height * scale)
        settings.showsCursor = false
        settings.ignoreShadowsDisplay = true
        do { return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: settings) }
        catch { shot = nil; throw error }
    }

    private func filter(_ front: MacFront) async throws -> (SCContentFilter, isWhole: Bool) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let screen = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else { throw MuseFailure("The main display was not found.") }
        let menuLevel = Int(CGWindowLevelForKey(.mainMenuWindow))
        let windows = content.windows.filter {
            ($0.owningApplication?.processID == front.pid && front.windows.contains($0.windowID))
                || ($0.windowLayer == menuLevel && $0.title == "Menubar" && ($0.owningApplication?.bundleIdentifier ?? "").isEmpty)
        }
        guard !windows.isEmpty else { throw MuseFailure("The app in front has no window.") }
        let found = Set(windows.map(\.windowID))
        return (SCContentFilter(display: screen, including: windows), front.windows.allSatisfy(found.contains))
    }

    // MARK: - What is where

    private func place(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (display.minX + point.x * display.width).rounded(.down), y: (display.minY + point.y * display.height).rounded(.down))
    }

    func owns(_ point: CGPoint, _ front: MacFront) -> Bool {
        guard !MacAccess.isAppleMenuOpen(front.pid) else { return false }
        let spot = place(point)
        let windows = Self.windows().filter { $0.frame.contains(spot) }
        let hit = MacAccess.hit(spot)
        // The Dock covers the whole screen with a window that lets clicks through, except on its icons.
        if let hit, hit.pid != front.pid, Self.isOtherApp(hit.pid) { return false }
        guard let top = windows.first(where: { $0.owner != "Dock" }) else { return false }
        if Self.isMenuBar(top) { return hit?.pid == front.pid && hit?.role == kAXMenuBarItemRole }
        guard let own = windows.first(where: { $0.pid == front.pid }), front.windows.contains(own.id) else { return false }
        // A see-through window of another app may lie on top. Accessibility knows whether clicks pass through it.
        return top.id == own.id || hit?.pid == front.pid
    }

    /// Helpers that draw part of an app's window, such as web pages in Safari, are not other apps.
    private static func isOtherApp(_ pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        let id = app.bundleIdentifier ?? ""
        return !id.hasPrefix("com.apple.WebKit.") && id != "com.apple.appkit.xpc.openAndSavePanelService"
    }

    func makeRoom(at point: CGPoint) -> Bool {
        marker.hide()
        return stepAside?(place(point)) ?? false
    }

    /// Slides the pointer over, slowing down at the end, with a ring where it will click.
    func glide(to point: CGPoint, _ front: MacFront) async throws {
        let end = place(point)
        // Crossing other menu items on the way would open them instead.
        guard !isMenuOpen(front), !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let start = CGEvent(source: nil)?.location else {
            return try post(.move(point))
        }
        defer { marker.hide() }
        let distance = hypot(end.x - start.x, end.y - start.y), time = min(0.1 + distance / 12000, 0.2)
        if distance > 2 {
            marker.aim(end)
            let began = CACurrentMediaTime()
            while true {
                let part = (CACurrentMediaTime() - began) / time
                guard part < 1 else { break }
                if let blocker { throw MuseFailure(blocker) }
                let eased = 1 - pow(1 - part, 3)
                try MacInput.move(CGPoint(x: start.x + (end.x - start.x) * eased, y: start.y + (end.y - start.y) * eased))
                try await Task.sleep(for: .seconds(1.0 / 120))
            }
        }
        try post(.move(point))
    }

    func element(at point: CGPoint) -> MacElement? {
        MacAccess.hit(place(point)).map { hit in
            MacElement(role: hit.role, label: hit.label,
                       frame: CGRect(x: (hit.frame.minX - display.minX) / display.width, y: (hit.frame.minY - display.minY) / display.height,
                                     width: hit.frame.width / display.width, height: hit.frame.height / display.height))
        }
    }

    func focus() -> MacFocus? {
        NSWorkspace.shared.frontmostApplication.flatMap {
            MacAccess.focus($0.processIdentifier, isBrowser: Self.browsers().contains(($0.bundleIdentifier ?? "").lowercased()))
        }
    }
    func isKeyboardElsewhere(_ front: MacFront) -> Bool { MacAccess.isKeyboardElsewhere(front.pid) }
    func isMenuOpen(_ front: MacFront) -> Bool {
        if MacAccess.isMenuBarOpen(front.pid) { return true }
        // Lists of suggestions use the same kind of window, so ask what is in it.
        return Self.windows().contains {
            guard $0.pid == front.pid, $0.layer == Int(CGWindowLevelForKey(.popUpMenuWindow)), let hit = MacAccess.hit(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) else { return false }
            return hit.pid == front.pid && [kAXMenuItemRole, kAXMenuRole].contains(hit.role)
        }
    }
    func controls(_ front: MacFront) -> [MacElement] {
        MacAccess.controls(front.pid, within: display).map { hit in
            MacElement(role: hit.role, label: String(hit.label.prefix(200)),
                       frame: CGRect(x: (hit.frame.minX - display.minX) / display.width, y: (hit.frame.minY - display.minY) / display.height,
                                     width: hit.frame.width / display.width, height: hit.frame.height / display.height))
        }
    }
    func menus(_ front: MacFront) -> [MuseText] {
        // Hidden in full screen.
        guard let bar = Self.windows().first(where: Self.isMenuBar)?.frame, bar.intersects(display) else { return [] }
        return MacAccess.menus(front.pid).filter { bar.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }.map { item in
            MuseText(text: item.title, box: CGRect(x: (item.frame.minX - display.minX) / display.width, y: (item.frame.minY - display.minY) / display.height,
                                                   width: item.frame.width / display.width, height: item.frame.height / display.height))
        }
    }
    func defaultButton() -> String? { NSWorkspace.shared.frontmostApplication.flatMap { MacAccess.defaultButton($0.processIdentifier) } }

    func center(_ front: MacFront) -> CGPoint? {
        guard let frame = Self.windows().first(where: { $0.id == front.window })?.frame.intersection(display), !frame.isEmpty else { return nil }
        return CGPoint(x: (frame.midX - display.minX) / display.width, y: (frame.midY - display.minY) / display.height)
    }

    /// Password apps mark what they copy.
    var clipboardIsSecret: Bool {
        let marks: Set<String> = ["org.nspasteboard.ConcealedType", "com.agilebits.onepassword", "com.apple.is-sensitive"]
        return NSPasteboard.general.types?.contains { marks.contains($0.rawValue) } ?? false
    }

    // MARK: - Input

    func post(_ event: MacEvent) throws {
        if let blocker { throw MuseFailure(blocker) }
        switch event {
        case .move(let point): try MacInput.move(place(point))
        case let .click(point, button):
            try MacInput.click(place(point), button)
            marker.ripple(place(point))
        case .text(let text): try MacInput.text(text)
        case .key(let combo): try MacInput.key(combo)
        case let .scroll(point, direction, pages):
            let spot = place(point)
            let window = Self.windows().first { $0.frame.contains(spot) && $0.owner != "Dock" }?.frame ?? display
            let height = Int32(window.height * 0.8 * pages), width = Int32(window.width * 0.8 * pages)
            try MacInput.scroll(spot, vertical: direction == .down ? -height : direction == .up ? height : 0,
                                horizontal: direction == .right ? -width : direction == .left ? width : 0)
        }
    }

    // MARK: - Apps

    private static func browsers() -> Set<String> {
        Set(NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!).compactMap { Bundle(url: $0)?.bundleIdentifier?.lowercased() })
    }

    private func installed() -> [(app: MacApp, url: URL)] {
        if let apps, -apps.at.timeIntervalSinceNow < 60 { return apps.list }
        let files = FileManager.default, browsers = Self.browsers()
        let home = files.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities"].map { URL(fileURLWithPath: $0) } + [home]
        var urls = folders.flatMap { (try? files.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }.filter { $0.pathExtension == "app" }
        urls.append(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
        if let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") { urls.append(safari) }
        var known = Set<String>()
        let list = urls.compactMap { url -> (app: MacApp, url: URL)? in
            guard let bundle = Bundle(url: url)?.bundleIdentifier, known.insert(bundle).inserted else { return nil }
            let name = files.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            return (MacApp(bundle: bundle, name: name, isBrowser: browsers.contains(bundle.lowercased())), url)
        }
        apps = (Date(), list)
        return list
    }

    func find(_ name: String) -> MacApp? {
        let list = installed()
        let lines = list.map { "\($0.app.bundle)\t\($0.app.name)" }.joined(separator: "\n")
        return MuseApps.find(name, in: lines).flatMap { found in list.first { $0.app.bundle == found.bundle }?.app }
    }

    var defaultBrowser: MacApp? {
        guard let url = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!), let bundle = Bundle(url: url)?.bundleIdentifier else { return nil }
        return MacApp(bundle: bundle, name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""), isBrowser: true)
    }

    func open(_ app: MacApp, url: URL?) async throws {
        guard let place = installed().first(where: { $0.app.bundle == app.bundle })?.url ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundle) else {
            throw MuseFailure("\(app.name) was not found.")
        }
        let settings = NSWorkspace.OpenConfiguration()
        settings.activates = true
        settings.promptsUserIfNeeded = false
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            let finish: @Sendable (NSRunningApplication?, (any Error)?) -> Void = { _, error in
                if error != nil { done.resume(throwing: MuseFailure("\(app.name) could not be opened.")) } else { done.resume() }
            }
            if let url { NSWorkspace.shared.open([url], withApplicationAt: place, configuration: settings, completionHandler: finish) }
            else { NSWorkspace.shared.openApplication(at: place, configuration: settings, completionHandler: finish) }
        }
    }

    private func usable() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != getpid() && !MacGuard.isBlockedApp(bundle: $0.bundleIdentifier ?? "", name: $0.localizedName ?? "")
        }
    }

    func openApps() -> [String] { usable().compactMap(\.localizedName).sorted() }

    func bringForward(_ preferred: Int32?) -> Bool {
        // Windows are listed from front to back.
        let shown = Self.windows().filter { $0.layer == 0 && $0.frame.width >= 100 && $0.frame.height >= 60 && $0.frame.intersects(display) }.map(\.pid)
        let apps = usable().filter { shown.contains($0.processIdentifier) }
        let next = apps.first { $0.processIdentifier == preferred } ?? shown.lazy.compactMap { pid in apps.first { $0.processIdentifier == pid } }.first
        guard let next, let place = next.bundleURL else { return false }
        let settings = NSWorkspace.OpenConfiguration()
        settings.activates = true
        settings.promptsUserIfNeeded = false
        NSWorkspace.shared.openApplication(at: place, configuration: settings, completionHandler: nil)
        return true
    }

    /// Leaves other apps as they were.
    func finish() {
        isActive = false
        marker.hide()
        woken.forEach(MacAccess.restore)
        woken = [:]
    }
}

/// What the user has to allow in System Settings, and whether the screen is locked.
@MainActor enum MacPermissions {
    static var canSee: Bool { CGPreflightScreenCaptureAccess() }
    static var canControl: Bool { AXIsProcessTrusted() }

    static var isLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return session["CGSSessionScreenIsLocked"] as? Bool == true || session["kCGSSessionOnConsoleKey"] as? Bool != true
    }

    static func askToSee() {
        CGRequestScreenCaptureAccess()
        open("Privacy_ScreenCapture")
    }
    static func askToControl() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        open("Privacy_Accessibility")
    }
    static func askToHear() { open("Privacy_Microphone") }
    private static func open(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
    }
}
