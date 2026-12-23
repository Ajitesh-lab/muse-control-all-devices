import CoreGraphics
import Foundation

/// Finds small, brightly colored buttons on the right, where apps put a send arrow without any words.
enum MuseIcon {
    struct Button: Equatable, Sendable { let box: CGRect; let hasGlyph: Bool }

    private static let width = 300
    private static let left = 0.72
    /// Smaller is a badge or dot. Larger is an app icon.
    private static let sizes = 0.04...0.125
    private static let shapes = 0.65...1.5

    static func buttons(in image: CGImage) async -> [Button] {
        await Task.detached(priority: .userInitiated) { find(in: image) }.value
    }

    static func button(at point: CGPoint, in buttons: [Button]) -> Button? {
        buttons.first { $0.box.insetBy(dx: -0.025, dy: -0.0125).contains(point) }
    }

    static func find(in image: CGImage) -> [Button] {
        let height = max(1, width * image.height / max(1, image.width))
        let start = Int(Double(width) * left), columns = width - start
        var bytes = [UInt8](repeating: 0, count: columns * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: columns, height: height, bitsPerComponent: 8,
                                          bytesPerRow: columns * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: -start, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return [] }
        var bright = [Bool](repeating: false, count: columns * height)
        for i in bright.indices {
            let r = bytes[i * 4], g = bytes[i * 4 + 1], b = bytes[i * 4 + 2]
            let high = max(r, g, b)
            bright[i] = high >= 110 && high - min(r, g, b) >= 90
        }
        var found = [Button]()
        for seed in bright.indices where bright[seed] {
            let area = fill(from: seed, in: &bright, columns: columns, height: height)
            let w = Double(area.maxX - area.minX + 1), h = Double(area.maxY - area.minY + 1)
            guard sizes.contains(w / Double(width)), shapes.contains(w / h), Double(area.count) >= w * h * 0.35 else { continue }
            let box = CGRect(x: Double(start + area.minX) / Double(width), y: Double(area.minY) / Double(height),
                             width: w / Double(width), height: h / Double(height))
            found.append(Button(box: box, hasGlyph: hasGlyph(area, bytes: bytes, columns: columns)))
        }
        return found
    }

    private struct Area { var minX: Int, maxX: Int, minY: Int, maxY: Int, count = 0 }

    private static func fill(from seed: Int, in bright: inout [Bool], columns: Int, height: Int) -> Area {
        var area = Area(minX: seed % columns, maxX: seed % columns, minY: seed / columns, maxY: seed / columns)
        var stack = [seed]
        bright[seed] = false
        while let i = stack.popLast() {
            let x = i % columns, y = i / columns
            area.minX = min(area.minX, x); area.maxX = max(area.maxX, x)
            area.minY = min(area.minY, y); area.maxY = max(area.maxY, y)
            area.count += 1
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                let nx = x + dx, ny = y + dy
                guard (0..<columns).contains(nx), (0..<height).contains(ny), bright[ny * columns + nx] else { continue }
                bright[ny * columns + nx] = false
                stack.append(ny * columns + nx)
            }
        }
        return area
    }

    /// White lines in the middle, such as an arrow.
    private static func hasGlyph(_ area: Area, bytes: [UInt8], columns: Int) -> Bool {
        let insetX = (area.maxX - area.minX) / 4, insetY = (area.maxY - area.minY) / 4
        var white = 0, total = 0
        for y in (area.minY + insetY)...(area.maxY - insetY) {
            for x in (area.minX + insetX)...(area.maxX - insetX) {
                let i = (y * columns + x) * 4
                total += 1
                if min(bytes[i], bytes[i + 1], bytes[i + 2]) >= 190 { white += 1 }
            }
        }
        return (0.05...0.8).contains(Double(white) / Double(max(1, total)))
    }
}
