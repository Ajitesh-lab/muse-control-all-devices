// Draws the app icons: a Mac and an iPhone that share Muse's wave. Original artwork for this project.
// Run from the project's folder: swift Scripts/draw-icon.swift
import AppKit
import SwiftUI

private let night = Color(red: 0.10, green: 0.07, blue: 0.30), violet = Color(red: 0.42, green: 0.27, blue: 0.95), sky = Color(red: 0.20, green: 0.62, blue: 1)
private let green = Color(red: 0.10, green: 0.78, blue: 0.52), pink = Color(red: 0.93, green: 0.32, blue: 0.72)
private let ink = LinearGradient(colors: [green, sky, violet, pink], startPoint: .leading, endPoint: .trailing)
private let glass = LinearGradient(colors: [.white, Color(red: 0.88, green: 0.91, blue: 1)], startPoint: .top, endPoint: .bottom)
private let backdrop = LinearGradient(colors: [sky, violet, night], startPoint: .topLeading, endPoint: .bottomTrailing)

private struct Icon: View {
    static let mac = CGRect(x: 118, y: 212, width: 690, height: 470), phone = CGRect(x: 628, y: 392, width: 270, height: 470)

    private func plate(_ box: CGRect, _ corner: Double) -> some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous).fill(glass).frame(width: box.width, height: box.height).position(x: box.midX, y: box.midY)
    }
    /// The same colours run on from the Mac into the iPhone.
    private func wave(_ heights: [Double], x: Double, y: Double) -> some View {
        ink.mask {
            ZStack {
                ForEach(heights.indices, id: \.self) { index in
                    Capsule().frame(width: 46, height: heights[index]).position(x: x + (Double(index) - Double(heights.count - 1) / 2) * 80, y: y)
                }
            }
        }
    }

    var body: some View {
        ZStack {
            backdrop
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(glass).frame(width: 120, height: 130).position(x: 400, y: 735)
                Capsule().fill(glass).frame(width: 330, height: 52).position(x: 400, y: 806)
                plate(Self.mac, 74)
                // A gap keeps the two devices apart, also at a small size.
                plate(Self.phone.insetBy(dx: -30, dy: -30), 98).blendMode(.destinationOut)
            }
            .compositingGroup().shadow(color: night.opacity(0.35), radius: 26, y: 16)
            plate(Self.phone, 70).shadow(color: night.opacity(0.35), radius: 26, y: 16)
            wave([110, 210, 290, 190, 100], x: 358, y: 447)
            wave([110, 200, 110], x: Self.phone.midX, y: Self.phone.midY)
        }
        .frame(width: 1024, height: 1024)
    }
}

/// macOS does not round the corners itself.
private struct MacIcon: View {
    var body: some View {
        Icon().clipShape(.rect(cornerRadius: 230, style: .continuous)).scaleEffect(824 / 1024).shadow(color: .black.opacity(0.3), radius: 12, y: 10).frame(width: 1024, height: 1024)
    }
}

@MainActor private func save(_ view: some View, _ path: String, isOpaque: Bool) throws {
    let renderer = ImageRenderer(content: view)
    renderer.isOpaque = isOpaque
    guard let image = renderer.cgImage, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: URL(fileURLWithPath: path))
}

try MainActor.assumeIsolated {
    try save(Icon(), "Examples/CellUseDemo/App.xcassets/AppIcon.appiconset/Skydive.png", isOpaque: true)
    try save(MacIcon(), "Examples/SkydiveMac/Icon.png", isOpaque: false)
}
