import AppKit
import Observation
import SwiftUI

/// Which end of the window the glass sits at.
@MainActor @Observable final class MacPanelSide {
    var side = MacAnchor.Side.middle
    var alignment: Alignment { side == .left ? .topLeading : side == .right ? .topTrailing : .top }
}

/// Floats over other apps without taking the keyboard from them.
@MainActor final class MacPanel: NSPanel {
    private static let place = "panel.anchor", oldPlace = "panel.topCenter"
    private let side = MacPanelSide()

    init(session: MacSession) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 476, height: 200), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        title = MacCatalog.displayName
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        canHide = false
        isReleasedWhenClosed = false
        let host = NSHostingView(rootView: MacHome(session: session, side: side, close: { [weak self] in self?.orderOut(nil) }, resized: { [weak self] in self?.resize($0) }))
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

    // MARK: - Size and place

    private var settling: Task<Void, Never>?
    /// Springs take about this long to come to rest.
    private static let settleTime = 0.5
    private static let steps = (width: 120.0, height: 240.0)

    /// The glass changes shape on every frame of an animation. Resizing a window that often stutters, so the window
    /// takes a big step outwards when it has to, and fits snugly again once the glass is at rest.
    private func resize(_ size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        snug = size
        if size.width > frame.width || size.height > frame.height {
            fit(CGSize(width: size.width > frame.width ? size.width + Self.steps.width : frame.width,
                       height: size.height > frame.height ? size.height + (size.height > 100 ? Self.steps.height : 20) : frame.height))
        }
        settling?.cancel()
        settling = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Self.settleTime)) } catch { return }
            self?.fit(size)
        }
    }

    private var isFitting = false
    /// The glass itself. For a moment the window can be larger.
    private var snug = CGSize.zero
    /// The user dragged the panel.
    private func remember() {
        guard !isFitting, !isAside, let area = screen?.visibleFrame else { return }
        let glass = MacAnchor(side: side.side, x: side.side == .left ? frame.minX : side.side == .right ? frame.maxX : frame.midX, top: frame.maxY)
            .frame(snug.width > 1 ? snug : frame.size, in: CGRect.infinite)
        let next = MacAnchor(glass: glass, area: area)
        UserDefaults.standard.set(next.text, forKey: Self.place)
        // The window is only larger than the glass for a moment. Until then the glass must not change ends.
        if frame.width - snug.width < 1, side.side != next.side { side.side = next.side }
    }

    /// Where the user left it, or the middle of the top edge.
    private func anchor() -> MacAnchor {
        let main = NSScreen.screens.first?.visibleFrame ?? .zero
        if let aside { return MacAnchor(side: aside, x: aside == .left ? main.minX : main.maxX, top: main.maxY) }
        if let saved = UserDefaults.standard.string(forKey: Self.place).flatMap({ MacAnchor($0) }), Self.screen(at: saved) != nil { return saved }
        let old = UserDefaults.standard.string(forKey: Self.oldPlace).map(NSPointFromString) ?? NSPoint(x: main.midX, y: main.maxY)
        let area = NSScreen.screens.first { $0.frame.insetBy(dx: -1, dy: -1).contains(old) }?.visibleFrame ?? main
        let width = snug.width > 1 ? snug.width : 110
        return MacAnchor(glass: CGRect(x: min(max(old.x - width / 2, area.minX), area.maxX - width), y: old.y, width: width, height: 0), area: area)
    }

    private static func screen(at anchor: MacAnchor) -> NSScreen? {
        NSScreen.screens.first { $0.frame.insetBy(dx: -30, dy: -1).contains(NSPoint(x: anchor.x, y: anchor.top)) }
    }

    /// Grows and shrinks from its anchor, and always stays on a screen.
    private func fit(_ size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        let anchor = anchor()
        guard let area = (Self.screen(at: anchor) ?? NSScreen.screens.first)?.visibleFrame else { return }
        if side.side != anchor.side { side.side = anchor.side }
        isFitting = true
        setFrame(anchor.frame(size, in: area), display: true)
        isFitting = false
    }

    // MARK: - Out of Muse's way

    private var aside: MacAnchor.Side?
    private var isAside: Bool { aside != nil }
    /// Longer than Muse needs between two clicks, so the pill does not hop back and forth.
    private static let asideTime = 15.0
    private var wayBack: Task<Void, Never>?

    /// Hops to the other side when Muse needs the place it covers. The point counts from the top left of the main display.
    func stepAside(_ point: CGPoint) -> Bool {
        guard isVisible, let main = NSScreen.screens.first else { return false }
        let spot = NSPoint(x: point.x, y: main.frame.maxY - point.y)
        let inTheWay = frame.insetBy(dx: -6, dy: -6).contains(spot)
        if inTheWay || isAside {
            wayBack?.cancel()
            wayBack = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(Self.asideTime)) } catch { return }
                guard let self else { return }
                self.aside = nil
                self.fit(self.frame.size)
            }
        }
        guard inTheWay else { return false }
        // The far side of the point, so the panel cannot land on it again.
        aside = spot.x > main.visibleFrame.midX ? .left : .right
        fit(frame.size)
        return true
    }
}
