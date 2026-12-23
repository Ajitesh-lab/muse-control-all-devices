import AppKit
import SwiftUI

/// Floats over other apps without taking the keyboard from them.
@MainActor final class MacPanel: NSPanel {
    private static let place = "panel.topCenter"

    init(session: MacSession) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 476, height: 200), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        title = MacCatalog.displayName
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovableByWindowBackground = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        canHide = false
        isReleasedWhenClosed = false
        let host = NSHostingView(rootView: MacHome(session: session, close: { [weak self] in self?.orderOut(nil) }, resized: { [weak self] in self?.fit($0) }))
        host.sizingOptions = []
        contentView = host
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: self, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.remember() }
        }
    }

    override var canBecomeKey: Bool { true }

    func show() {
        fit(frame.size)
        orderFrontRegardless()
    }

    private var isFitting = false
    private func remember() {
        guard !isFitting, !isAside else { return }
        UserDefaults.standard.set(NSStringFromPoint(NSPoint(x: frame.midX, y: frame.maxY)), forKey: Self.place)
    }

    /// Grows and shrinks from the middle of its top edge, and always stays on a screen.
    private func fit(_ size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        let saved = UserDefaults.standard.string(forKey: Self.place).map(NSPointFromString)
        let screen = NSScreen.screens.first { screen in saved.map { screen.frame.insetBy(dx: -1, dy: -1).contains($0) } ?? false } ?? NSScreen.screens.first
        guard let area = screen?.visibleFrame else { return }
        let corner = isAside ? NSPoint(x: frame.midX, y: frame.maxY) : saved ?? NSPoint(x: area.midX, y: area.maxY)
        let x = min(max(corner.x - size.width / 2, area.minX), area.maxX - size.width), y = max(min(corner.y, area.maxY) - size.height, area.minY)
        isFitting = true
        setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
        isFitting = false
    }

    // MARK: - Out of Muse's way

    private var isAside = false
    private var wayBack: Task<Void, Never>?

    /// Hops to the other side when Muse needs the place it covers. The point counts from the top left of the main display.
    func stepAside(_ point: CGPoint) -> Bool {
        guard isVisible, let main = NSScreen.screens.first else { return false }
        let spot = NSPoint(x: point.x, y: main.frame.maxY - point.y)
        let inTheWay = frame.insetBy(dx: -6, dy: -6).contains(spot)
        if inTheWay || isAside {
            wayBack?.cancel()
            wayBack = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                guard let self else { return }
                self.isAside = false
                self.fit(self.frame.size)
            }
        }
        guard inTheWay else { return false }
        isAside = true
        let area = main.visibleFrame
        // The far side of the point, so the panel cannot land on it again.
        setFrameOrigin(NSPoint(x: spot.x > area.midX ? area.minX : area.maxX - frame.width, y: area.maxY - frame.height))
        return true
    }
}
