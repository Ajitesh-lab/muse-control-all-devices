import CoreGraphics

/// The part of the pill that stays where it is while the pill grows and shrinks. Near the side of the screen that is
/// the outer end, so the pill opens towards the middle and never has to be pushed back onto the screen.
struct MacAnchor: Equatable {
    enum Side: String { case left, middle, right }
    let side: Side
    /// The outer end, or the middle, of the glass.
    let x: Double
    let top: Double

    /// Half of the widest the glass gets, with some room to spare.
    private static let reach = 200.0

    init(side: Side, x: Double, top: Double) { self.side = side; self.x = x; self.top = top }

    init(glass: CGRect, area: CGRect) {
        side = glass.midX - Self.reach < area.minX ? .left : glass.midX + Self.reach > area.maxX ? .right : .middle
        x = side == .left ? glass.minX : side == .right ? glass.maxX : glass.midX
        top = glass.maxY
    }

    /// Saved as text, such as "left 0 1055".
    init?(_ text: String) {
        let parts = text.split(separator: " ")
        guard parts.count == 3, let side = Side(rawValue: String(parts[0])), let x = Double(parts[1]), let top = Double(parts[2]), x.isFinite, top.isFinite else { return nil }
        self.init(side: side, x: x, top: top)
    }
    var text: String { "\(side.rawValue) \(x) \(top)" }

    /// Where something of this size goes. Holds for the glass and for the larger window around it.
    func frame(_ size: CGSize, in area: CGRect) -> CGRect {
        let left = switch side {
        case .left: max(x, area.minX)
        case .middle: x - size.width / 2
        case .right: min(x, area.maxX) - size.width
        }
        return CGRect(x: left, y: max(min(top, area.maxY) - size.height, area.minY), width: size.width, height: size.height)
    }
}
