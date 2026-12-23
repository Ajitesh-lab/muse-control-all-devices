import Foundation

typealias Action = MuseCallRules.Action
let id = "call-1"
let voice = Data([1, 0, 2, 0]), other = Data([5, 0, 6, 0]), silence = Data(count: 4)

func ready() -> MuseCallRules {
    var rules = MuseCallRules(callID: id)
    expectEqual(try? rules.receive(["type": "hatch.voice.session", "call_id": id, "session_id": "s"]), [.ready], "ready")
    return rules
}
func sound(_ data: Data, _ reply: String? = nil, rate: Int = 24000, channels: Int = 1) -> [String: Any] {
    var event: [String: Any] = ["type": "continuous_audio_video.delta", "audio_delta": ["audio_frames": data.base64EncodedString(), "format": ["type": "audio/pcm", "rate": rate], "num_channels": channels] as [String: Any]]
    event["response_id"] = reply
    return event
}
func started(_ item: String) -> [String: Any] { ["type": "input_audio_buffer.speech_started", "item_id": item] }
func turn(_ item: String) -> [String: Any] { ["type": "hatch.voice.turn_started", "item_id": item, "submission_message_id": "m"] }
func words(_ text: String) -> [String: Any] { ["type": "response.output_audio_transcript.delta", "delta": text] }
func fails(_ rules: MuseCallRules, _ event: [String: Any]) -> Bool { var rules = rules; do { _ = try rules.receive(event); return false } catch { return true } }

do { // Getting ready
    var rules = MuseCallRules(callID: id)
    expectEqual(try? rules.receive(sound(silence)), [], "silence before ready is ignored")
    expect(fails(rules, sound(voice)), "a voice before ready is refused")
    expect(fails(rules, ["type": "hatch.voice.session", "call_id": "someone-else", "session_id": "s"]), "another call's session is refused")
    expect(fails(rules, ["type": "hatch.voice.session", "call_id": id, "session_id": ""]), "a session needs a name")
    expect(fails(rules, ["type": "error"]), "an error before ready ends the call")
    expect(fails(rules, ["no": "type"]), "an event needs a type")
    rules = ready()
    expect(rules.isReady && fails(rules, ["type": "hatch.voice.session", "call_id": id, "session_id": "s"]), "ready happens once")
    expectEqual(try? rules.receive(["type": "error", "error": ["code": "x"]]), [], "one failed operation does not end the call")
    expect(fails(rules, ["type": "error", "error": ["code": "session_dead"]]), "a dead session does")
    expectEqual(try? rules.receive(["type": "something.new"]), [], "unknown events are ignored")
}
do { // The side chat
    let chat = MuseSideChat.id(for: "vm-1")
    expectEqual(chat, MuseSideChat.id(for: "vm-1"), "the iPhone and the Mac find the same chat")
    expect(UUID(uuidString: chat) != nil && chat == chat.lowercased(), "it looks like any other chat id")
    expect(chat != MuseSideChat.id(for: "vm-2"), "another Muse has its own")
    expect(chat != MuseSideChat.id(for: "vm-1", attempt: 1), "a deleted chat can be replaced")
    func joins(_ thread: Any?) -> [Action]? {
        var rules = MuseCallRules(callID: id, chat: chat)
        var event: [String: Any] = ["type": "hatch.voice.session", "call_id": id, "session_id": "s"]
        event["thread_id"] = thread
        let actions = try? rules.receive(event)
        if actions != [.ready] { expect(!rules.isReady, "the microphone stays closed in the wrong chat") }
        return actions
    }
    expectEqual(joins(chat), [.ready], "the call starts in the side chat")
    expectEqual(joins("main"), [.wrongChat], "never in another chat")
    expectEqual(joins(nil), [.wrongChat], "nor in one Muse does not name")
}
do { // Sound
    var rules = ready()
    expectEqual(try? rules.receive(sound(voice, "a")), [.play(voice)], "Muse is heard")
    expectEqual(try? rules.receive(["type": "response.output_audio.delta", "delta": voice.base64EncodedString()]), [.play(voice)], "the older form too")
    expect(fails(rules, sound(voice, "a", rate: 48000)), "a wrong rate is refused")
    expect(fails(rules, sound(voice, "a", channels: 2)), "stereo is refused")
    expect(fails(rules, sound(Data([1, 2, 3]), "a")), "half a sample is refused")
    expect(fails(rules, sound(Data(count: 24000 * 2 * 4 + 2), "a")), "too much at once is refused")
    expectEqual(try? rules.receive(["type": "hatch.voice.switch_input_hold", "held": true]), [.hold(true)], "Muse can pause the microphone")
    expectEqual(try? rules.receive(["type": "conversation.item.added", "item": ["type": "session_control", "name": " Stop"]]), [.goodbye], "Muse can end the call")
    expectEqual(try? rules.receive(["type": "conversation.item.added", "item": ["type": "message", "name": "stop"]]), [], "a message cannot")
}
do { // Interrupting
    var rules = ready()
    _ = try? rules.receive(sound(voice, "a"))
    expectEqual(try? rules.receive(started("i1")), [.heard, .flush], "talking silences Muse at once")
    expectEqual(try? rules.receive(sound(voice, "a")), [], "the old answer stays silent")
    expectEqual(try? rules.receive(words("old")), [], "and so do its words")
    expectEqual(try? rules.receive(sound(other, "b")), [], "a new answer waits until Muse confirms the turn")
    expectEqual(try? rules.receive(turn("i1")), [.thinking(true), .play(other)], "then it plays from its start")
    expectEqual(try? rules.receive(sound(voice, "b")), [.play(voice)], "and goes on")
    expectEqual(try? rules.receive(started("i1")), [.heard], "a repeated start does not cut it off")
    expectEqual(try? rules.receive(sound(voice, "b")), [.play(voice)], "it still plays")
}
do { // A turn that was not the user's
    var rules = ready()
    _ = try? rules.receive(started("i1"))
    _ = try? rules.receive(sound(other, "b"))
    expectEqual(try? rules.receive(turn("i2")), [.thinking(true)], "someone else's turn plays nothing")
    expectEqual(try? rules.receive(sound(other, "b")), [], "what was held is gone")
    expectEqual(try? rules.receive(turn("i1")), [.thinking(true)], "until the right turn comes")
    expectEqual(try? rules.receive(sound(voice, "c")), [.play(voice)], "and a new answer plays")
}
do { // Words
    var rules = ready()
    expectEqual(try? rules.receive(["type": "response.created"]), [.reply], "a new answer clears the caption")
    expectEqual(try? rules.receive(words("Hi")), [.words("Hi")], "words are shown")
    _ = try? rules.receive(started("i1"))
    _ = try? rules.receive(["type": "response.created"])
    _ = try? rules.receive(sound(other, "b"))
    expectEqual(try? rules.receive(words("Yes")), [], "words wait with their sound")
    expectEqual(try? rules.receive(turn("i1")), [.thinking(true), .play(other), .words("Yes")], "and come with it, in order")
}
do { // Too much held back
    var rules = ready(), refused = false
    _ = try? rules.receive(started("i1"))
    for _ in 0..<3 where !refused { do { _ = try rules.receive(sound(Data(repeating: 1, count: 24000 * 2 * 2), "b")) } catch { refused = true } }
    expect(refused, "held sound has a limit")
}
do { // Lines
    var lines = MuseLines()
    let text = Data("{\"type\":\"a\",\"t\":\"é\"}\r\n\n{\"type\":\"b\"}\n{\"ty".utf8)
    var found = [String]()
    for byte in text { found += ((try? lines.feed(Data([byte]))) ?? []).compactMap { $0["type"] as? String } }
    expectEqual(found, ["a", "b"], "lines arrive in any pieces")
    expectEqual((try? lines.feed(Data("pe\":\"c\"}\n".utf8)))?.first?["type"] as? String, "c", "the rest of a line")
    expect((try? lines.feed(Data("[1]\n".utf8))) == nil, "only objects")
    var long = MuseLines()
    expect((try? long.feed(Data(repeating: 65, count: 1024 * 1024 + 1))) == nil, "a line has a limit")
}
do { // The app hears the user first
    var rules = ready()
    _ = try? rules.receive(["type": "response.created", "response": ["id": "r1"]])
    _ = try? rules.receive(sound(voice, "a"))
    let cut = rules.bargeIn()
    expectEqual(cut, [.flush], "Muse is silenced, and what it is doing goes on")
    expectEqual(try? rules.receive(sound(voice, "a")), [], "the rest of it stays silent")
    expectEqual(try? rules.receive(words("old")), [], "and so do its words")
    _ = try? rules.receive(started("i1"))
    expect(!rules.reopen(), "Muse heard the user, so it was no false alarm")
    _ = try? rules.receive(turn("i1"))
    expectEqual(try? rules.receive(sound(other, "b")), [.play(other)], "the new answer plays")
    rules = ready()
    _ = try? rules.receive(["type": "response.created", "response": ["id": "r1"]])
    _ = try? rules.receive(["type": "response.done", "response": ["id": "r1"]])
    _ = try? rules.receive(sound(voice, "a"))
    _ = rules.bargeIn()
    expect(rules.reopen(), "only a noise")
    expectEqual(try? rules.receive(sound(voice, "a")), [], "what was cut off stays off")
    expectEqual(try? rules.receive(sound(other, "b")), [.play(other)], "but Muse is not muted for good")
}
do { // Telling the user from Muse's own echo
    func trigger(_ ear: inout MuseEar, _ levels: [Double]) -> Int? { levels.firstIndex { ear.hears($0) } }
    func echo(_ loud: Double, _ count: Int) -> [Double] { (0..<count).map { max(0, loud + 0.07 * sin(Double($0) * 1.7)) } }
    var ear = MuseEar()
    expectEqual(trigger(&ear, echo(0.08, 500)), nil, "a quiet echo is not the user")
    let talking = trigger(&ear, echo(0.6, 25))
    expect((talking ?? 99) <= 6, "the user is noticed within a quarter of a second")
    ear = MuseEar(); _ = trigger(&ear, echo(0.08, 50))
    expect(trigger(&ear, echo(0.45, 25)) != nil, "a soft voice too")
    ear = MuseEar(); _ = trigger(&ear, echo(0.08, 50))
    expectEqual(trigger(&ear, [0.9, 0.8, 0.1, 0.1, 0.1, 0.1, 0.9, 0.1, 0.1, 0.1]), nil, "a knock is not")
    ear = MuseEar()
    expectEqual(trigger(&ear, echo(0.5, 500)), nil, "nor is a loud echo from the speaker")
    expect(trigger(&ear, echo(0.85, 25)) != nil, "but a louder voice over it is")
    ear = MuseEar(); for _ in 0..<9 { ear.wasWrong() }
    expect(ear.minimum <= 0.75, "it never becomes deaf")
}
do { // Taking the Mac back
    var hands = MacGestures()
    expect(!hands.escape(at: 10) && hands.escape(at: 10.4), "Escape twice stops")
    expect(!hands.escape(at: 10.6), "a third press starts again")
    expect(!hands.escape(at: 12), "two slow presses do not")
    hands.otherKey()
    expect(!hands.escape(at: 12.2), "another key in between does not")
    expect(!hands.moved(30, at: 20) && !hands.moved(30, at: 20.1) && hands.moved(30, at: 20.2), "a real movement takes the mouse back")
    expect(!hands.moved(50, at: 30) && !hands.moved(50, at: 31), "small nudges do not")
}
finish("Mac CallTests")
