import AppKit
import AVFoundation
import SwiftUI

@MainActor func face(_ talk: MuseTalk.State, working: Bool = false, caption: String = "") -> MacFace {
    var face = MacFace(step: .running, connected: true)
    face.talk = talk; face.isWorking = working; face.caption = caption
    return face
}

@MainActor private final class Box: ObservableObject { @Published var face = MacFace() }
private struct Host: View {
    @ObservedObject var box: Box
    let resized: (CGSize) -> Void
    var body: some View {
        MacCard(face: box.face, act: MacActions()).onGeometryChange(for: CGSize.self) { $0.size } action: { resized($0) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

@MainActor func run() async {
    // One steady "working", however many actions Muse takes
    let busy = MuseBusy(linger: 0.15)
    var seen = [Bool]()
    for _ in 0..<5 {
        busy.begin(); seen.append(busy.isOn)
        try? await Task.sleep(for: .seconds(0.02))
        busy.end(); seen.append(busy.isOn)
        try? await Task.sleep(for: .seconds(0.05)); seen.append(busy.isOn)
    }
    expect(!seen.contains(false), "the pill does not blink between two actions")
    busy.jobs(true)
    try? await Task.sleep(for: .seconds(0.4))
    expect(busy.isOn, "a longer task counts as work the whole time")
    busy.jobs(false)
    try? await Task.sleep(for: .seconds(0.4))
    expect(!busy.isOn, "and then it rests")

    // Words
    let said = MacMood(face(.speaking, working: true, caption: "Not quite"))
    expect(said.words == "Not quite" && said.tone == .speak, "Muse's words show while it works and talks")
    let after = MacMood(face(.listening, working: true, caption: "Not quite"))
    expect(after.words == "Not quite" && after.tone == .work, "the last words may stay a moment without a jump")
    expect(MacMood(face(.listening, working: true)).words.isEmpty, "no words while only working")
    var paused = face(.listening, working: true, caption: "Hi"); paused.yours = true
    expect(MacMood(paused).words == "Paused" && !MacMood(paused).isCaption, "the user having the mouse comes first")

    expect(MacMood(face(.off)).click.contains("to talk") && MacMood(face(.listening)).click.contains("end the call"), "the wave says what a click does")

    // Mute
    var muted = face(.listening); muted.isMuted = true
    expect(MacMood(muted).words == "Muted" && MacMood(muted).tone == .rest, "the pill says when Muse cannot hear the user")
    muted.talk = .speaking
    expect(MacMood(muted).tone == .speak, "Muse can still talk while muted")
    let sound = MuseSound(), voice = Data(repeating: 0x33, count: MuseCallRules.frameBytes)
    var heard = [Data]()
    sound.onFrame = { heard.append($0) }
    sound.isMuted = true
    sound.hear(voice)
    expect(heard == [Data(count: voice.count)], "muted, Muse gets silence and the call stays open")
    let talk = MuseTalk()
    talk.toggleMute()
    expect(!talk.isMuted, "there is nothing to mute without a call")
    talk.setMuted(true)
    expect(!talk.isMuted && !talk.sound.isMuted, "a late press in the Dynamic Island cannot mute the next call")

    // Sounds of a call
    for chime in MuseChime.allCases {
        let player = try? AVAudioPlayer(data: chime.file)
        expect((0.3...1.1).contains(player?.duration ?? 0), "\(chime) is a short sound that can be played")
        expect(chime.every.map { $0 > player?.duration ?? 9 } ?? true, "\(chime) leaves room to talk between two rings")
    }
    expect(Set(MuseChime.allCases.map(\.file)).count == MuseChime.allCases.count, "every sound is different")

    // Place, as on a screen of 1920 by 1080
    let area = CGRect(x: 0, y: 0, width: 1920, height: 1050)
    let small = CGSize(width: 110, height: 80), large = CGSize(width: 390, height: 90), window2 = CGSize(width: 510, height: 110)
    let left = MacAnchor(glass: CGRect(x: 0, y: 700, width: 110, height: 80), area: area)
    expect([small, large, window2].allSatisfy { left.frame($0, in: area).minX == 0 && left.frame($0, in: area).maxY == 780 }, "at the left side it opens to the right and stays put")
    let right = MacAnchor(glass: CGRect(x: 1790, y: 700, width: 110, height: 80), area: area)
    expect([small, large, window2].allSatisfy { right.frame($0, in: area).maxX == 1900 }, "at the right side it opens to the left")
    let middle = MacAnchor(glass: CGRect(x: 905, y: 970, width: 110, height: 80), area: area)
    expect([small, large, window2].allSatisfy { middle.frame($0, in: area).midX == 960 }, "in the middle it grows both ways")
    expect(MacAnchor(left.text) == left && MacAnchor("banana") == nil && MacAnchor("left x 3") == nil, "its place is remembered")

    // Size
    let box = Box(); box.face = face(.speaking)
    var widths = [Int]()
    let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 700, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = NSHostingView(rootView: Host(box: box) { widths.append(Int($0.width)) })
    window.orderBack(nil)
    var words = "Okay"
    box.face = face(.speaking, caption: words)
    try? await Task.sleep(for: .seconds(0.8))
    let settled = widths.last
    widths = []
    for word in "I am drawing it now and you can guess what it is".split(separator: " ") {
        words += " " + word
        box.face = face(.speaking, caption: words)
        try? await Task.sleep(for: .seconds(0.1))
    }
    expect((settled ?? 0) > 200 && widths.allSatisfy { $0 == settled }, "the pill keeps its width while Muse talks: \(settled ?? 0) \(widths)")
    finish("Mac PillTests")
}
Task { @MainActor in await run() }
RunLoop.main.run()
