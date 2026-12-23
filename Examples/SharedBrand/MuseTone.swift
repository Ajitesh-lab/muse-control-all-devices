import SwiftUI

/// What Muse is doing, as a colour and a movement. The same on every device.
enum MuseTone {
    case rest, wait, listen, speak, work, yours

    var colour: Color {
        switch self {
        case .rest, .wait: .primary.opacity(0.7)
        case .listen: .green
        case .speak: .indigo
        case .work: .blue
        case .yours: .orange
        }
    }
    var isMoving: Bool { self != .rest && self != .yours }
}

/// The five bars that stand for Muse. Sizes are for a height of 24 and scale from there.
struct MuseBars: Shape {
    static let shape: [Double] = [0.45, 0.8, 1, 0.75, 0.4]
    static let resting = shape.map { 4 + 8 * $0 }
    static let raised = shape.map { 6 + 16 * $0 }
    var heights = resting

    func path(in rect: CGRect) -> Path {
        let unit = rect.height / 24, bar = 3.5 * unit, gap = 3 * unit, count = Double(heights.count)
        let left = rect.midX - (count * bar + (count - 1) * gap) / 2
        var path = Path()
        for (index, height) in heights.enumerated() {
            let box = CGRect(x: left + Double(index) * (bar + gap), y: rect.midY - height * unit / 2, width: bar, height: height * unit)
            path.addPath(Path(roundedRect: box, cornerRadius: bar / 2))
        }
        return path
    }
}
