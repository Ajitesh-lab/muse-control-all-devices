import AppKit

/// A ring that shows where Muse is about to click. Clicks pass through it.
@MainActor final class MacMarker {
    private static let size = 64.0
    private let panel: NSPanel
    private let ring = CAShapeLayer()

    /// Nothing else of Skydive's is this high up, so its window is easy to tell apart.
    static let level = NSWindow.Level.screenSaver

    init() {
        let frame = NSRect(x: 0, y: 0, width: Self.size, height: Self.size)
        panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = Self.level
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isReleasedWhenClosed = false
        panel.setAccessibilityElement(false)
        let view = NSView(frame: frame)
        view.wantsLayer = true
        ring.frame = frame
        ring.path = CGPath(ellipseIn: frame.insetBy(dx: 18, dy: 18), transform: nil)
        ring.fillColor = NSColor.systemBlue.withAlphaComponent(0.22).cgColor
        ring.strokeColor = NSColor.systemBlue.cgColor
        ring.lineWidth = 2.5
        ring.shadowColor = NSColor.white.cgColor
        ring.shadowOpacity = 0.9; ring.shadowRadius = 2; ring.shadowOffset = .zero
        view.layer?.addSublayer(ring)
        panel.contentView = view
    }

    /// The point counts from the top left of the main display.
    func aim(_ point: CGPoint) {
        place(point)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        animate("transform.scale", from: 1.9, to: 1, 0.22)
        animate("opacity", from: 0, to: 1, 0.12)
    }

    /// One soft wave where the click landed.
    func ripple(_ point: CGPoint) {
        place(point)
        let time = 0.34
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { animate("transform.scale", from: 0.7, to: 1.8, time) }
        animate("opacity", from: 1, to: 0, time)
        ring.opacity = 0
        hiding?.cancel()
        hiding = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(time)) } catch { return }
            self?.hide()
        }
    }
    private var hiding: Task<Void, Never>?

    func hide() {
        hiding?.cancel()
        panel.orderOut(nil)
    }

    private func place(_ point: CGPoint) {
        guard let main = NSScreen.screens.first else { return }
        hiding?.cancel()
        ring.removeAllAnimations()
        ring.opacity = 1
        panel.setFrameOrigin(NSPoint(x: point.x - Self.size / 2, y: main.frame.maxY - point.y - Self.size / 2))
        panel.orderFrontRegardless()
    }

    private func animate(_ key: String, from: Double, to: Double, _ duration: Double) {
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = from; animation.toValue = to; animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
        ring.add(animation, forKey: key)
    }
}
