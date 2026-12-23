import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision
#if canImport(PhoneProbeCore)
import PhoneProbeCore
#endif

struct MuseFrame: @unchecked Sendable { // CGImage is immutable.
    let image: CGImage
    let receivedAt: Date
    let portrait: Bool
}

/// Reading the screen happens on the phone. Only the results go to Muse.
actor MuseReader {
    private var last: (print: [UInt8], texts: [MuseText])?

    /// Reading takes far longer than comparing, so an unchanged screen is read once.
    /// A changed one is always read whole. From a thin strip alone, Vision can read "Send" upside down, and the safety rules need that word.
    func texts(in frame: MuseFrame) async throws -> [MuseText] {
        let print = MuseScreen.fingerprint(frame.image)
        if let last, let print, last.print == print { return last.texts }
        let texts = try await MuseScreen.texts(in: frame)
        last = print.map { ($0, texts) }
        return texts
    }
}

enum MuseScreen {
    /// The whole screen in gray, small enough to compare and large enough that changed text shows.
    static func fingerprint(_ image: CGImage) -> [UInt8]? {
        let width = 300, height = 652
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }

    /// Muse accepts control messages up to 256 KiB, including base64 and the texts.
    static let maximumImageBytes = 130_000

    static func texts(in frame: MuseFrame) async throws -> [MuseText] {
        try await Task.detached(priority: .userInitiated) {
            do { return try read(frame.image, .accurate) }
            catch {
                #if os(macOS)
                // macOS can clear the accurate model's files while the app runs. It then fails until the app is
                // reopened, but the fast reader needs none of them.
                return try read(frame.image, .fast)
                #else
                // iOS sometimes has to prepare its text model again, and the first read can fail meanwhile.
                try await Task.sleep(for: .seconds(1))
                return try read(frame.image, .accurate)
                #endif
            }
        }.value
    }

    static func read(_ image: CGImage, _ level: VNRequestTextRecognitionLevel) throws -> [MuseText] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { item -> MuseText? in
            guard let best = item.topCandidates(1).first, best.confidence >= 0.3 else { return nil }
            let box = item.boundingBox
            return MuseText(text: String(best.string.prefix(300)),
                            box: CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height))
        }.sorted { ($0.box.minY, $0.box.minX) < ($1.box.minY, $1.box.minX) }
    }

    static func jpeg(_ frame: MuseFrame, space: MuseSpace) async -> Data? {
        await Task.detached(priority: .userInitiated) { () -> Data? in
            let width = Int(space.width), height = Int(space.height)
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.interpolationQuality = .high
            context.draw(frame.image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let small = context.makeImage() else { return nil }
            for quality in [0.65, 0.45, 0.3, 0.15] {
                let data = NSMutableData()
                guard let output = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
                CGImageDestinationAddImage(output, small, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
                guard CGImageDestinationFinalize(output) else { return nil }
                if data.length <= maximumImageBytes { return data as Data }
            }
            return nil
        }.value
    }

    static func similar(_ first: ScreenMatch.Signature?, _ second: ScreenMatch.Signature?) -> Bool {
        guard let a = first, let b = second,
              a.pixels.count == b.pixels.count, !a.pixels.isEmpty else { return false }
        let total = zip(a.pixels, b.pixels).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        return Double(total) / Double(a.pixels.count) / 255 <= 0.004
    }
}
