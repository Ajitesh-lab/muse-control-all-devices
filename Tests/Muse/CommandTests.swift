import CoreGraphics
import Foundation

func parse(_ command: String, _ json: String = "{}") -> MuseRequest? {
    let params = try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
    return try? MuseRequest.parse(command, params)
}
func text(_ value: String, _ x: Double, _ y: Double) -> MuseText {
    MuseText(text: value, box: CGRect(x: x - 0.1, y: y - 0.01, width: 0.2, height: 0.02))
}

// Parsing
expectEqual(parse("phone.tap", #"{"label":" General "}"#), .tap(.label("General", index: nil), confirmed: false), "label tap")
expectEqual(parse("phone.tap", #"{"x":10,"y":20.5,"confirmed":true}"#), .tap(.point(CGPoint(x: 10, y: 20.5)), confirmed: true), "point tap")
expectEqual(parse("phone.tap", #"{"x":10}"#), nil, "tap needs y")
expectEqual(parse("phone.tap"), nil, "tap needs a target")
expectEqual(parse("phone.tap", #"{"label":"A","index":1e300}"#), nil, "huge index does not crash")
expectEqual(parse("phone.tap", #"{"label":"A","confirmed":1}"#), .tap(.label("A", index: nil), confirmed: false), "only a real true confirms")
expectEqual(parse("phone.tap", #"{"label":"A","confirmed":"true"}"#), .tap(.label("A", index: nil), confirmed: false), "a string does not confirm")
expectEqual(parse("phone.type", #"{"text":"I’m here","enter":true}"#),
            .type("I'm here", into: nil, clear: false, enter: true, confirmed: false), "smart quote")
expectEqual(parse("phone.type", #"{"text":"hi 👋"}"#), nil, "emoji")
expectEqual(parse("phone.type", #"{"text":"a\nb"}"#), nil, "line break")
expectEqual(parse("phone.type", "{\"text\":\"" + String(repeating: "x", count: 501) + "\"}"), nil, "too long")
expectEqual(parse("phone.type", #"{"text":""}"#), nil, "empty")
expectEqual(parse("phone.key", #"{"key":"Enter"}"#), .key(.enter, confirmed: false), "key")
expectEqual(parse("phone.key", #"{"key":"cmd+q"}"#), nil, "unknown key")
expectEqual(parse("phone.swipe", #"{"direction":"down"}"#), .scroll(.down), "scroll")
expectEqual(parse("phone.swipe", #"{"from_x":1,"from_y":2,"to_x":3}"#), nil, "partial drag")
expectEqual(parse("phone.open", #"{"name":"Messages"}"#), .open("Messages"), "open")
expectEqual(parse("phone.siri", #"{"request":" Play Halo by Beyoncé "}"#), .siri("Play Halo by Beyonce", confirmed: false), "Siri, without accents")
expectEqual(parse("phone.siri", #"{"request":"?"}"#), nil, "Siri needs words")
expectEqual(parse("phone.siri", "{\"request\":\"" + String(repeating: "x", count: 121) + "\"}"), nil, "Siri gets one short request")
for request in ["Play Back in Black by AC/DC", "Play Call Me Maybe", "Play Signed, Sealed, Delivered", "Set a timer for 5 minutes", "Pause the music"] {
    expect((try? MuseGuard.check(siri: request, confirmed: false)) != nil, "Siri may: \(request)")
}
for request in ["Call mum", "Text Sam hello", "Unlock the front door", "Turn off my alarms", "Play Halo and then text Sam hello"] {
    expect((try? MuseGuard.check(siri: request, confirmed: false)) == nil, "Siri needs a yes: \(request)")
    expect((try? MuseGuard.check(siri: request, confirmed: true)) != nil, "Siri after a yes: \(request)")
}
for request in ["Open Wallet", "Open Cash App", "Play Halo and open PayPal"] { expect((try? MuseGuard.check(siri: request, confirmed: true)) == nil, "Siri never: \(request)") }
expectEqual(parse("phone.wait", #"{"seconds":600}"#), .wait(10), "wait is capped")
expectEqual(parse("phone.screen", #"{"include_image":false}"#), .screen(image: false), "text only")
expectEqual(parse("shell.run"), nil, "unknown command")
expectEqual(parse("phone.run", #"{"steps":[{"command":"home"},{"command":"phone.back"}]}"#), .run([.home, .back]), "steps as a list")
for bad in [#"{}"#, #"{"steps":"nope"}"#, #"{"steps":[]}"#, #"{"steps":[{"name":"Notes"}]}"#] { expectEqual(parse("phone.run", bad), nil, "bad steps \(bad)") }
expectEqual(parse("phone.run", "{\"steps\":[" + Array(repeating: "{\"command\":\"home\"}", count: 13).joined(separator: ",") + "]}"), nil, "too many steps")

// Safety
for name in ["Wallet", "Chase", "PayPal", "Bank of America", "Google Authenticator", "Passwords"] {
    expect(MuseGuard.isBlockedApp(name), "blocks \(name)")
}
for name in ["Messages", "Settings", "Notes", "Purchases", "Maps"] { expect(!MuseGuard.isBlockedApp(name), "allows \(name)") }
for label in ["Send", "Pay $20", "Buy Now", "Delete Account", "Place Order", "Sign Out"] {
    expect(MuseGuard.needsConfirmation(label), "asks for \(label)")
    expect((try? MuseGuard.check(tap: label, confirmed: false)) == nil, "refuses unconfirmed \(label)")
    expect((try? MuseGuard.check(tap: label, confirmed: true)) != nil, "allows confirmed \(label)")
}
for label in ["General", "Search", "Sender name", "I will send it to you tomorrow"] { expect(!MuseGuard.needsConfirmation(label), "no prompt for \(label)") }
expect((try? MuseGuard.check(tap: "Wallet", confirmed: true)) == nil, "confirmation cannot unlock a blocked app")
expect(MuseGuard.isSecretScreen([text("Enter Passcode", 0.5, 0.3)]), "passcode screen")
expect(!MuseGuard.isSecretScreen([text("Face ID & Passcode", 0.5, 0.3)]), "settings row is not a passcode prompt")

// Labels and coordinates
let screen = [text("General", 0.3, 0.3), text("General Info", 0.3, 0.4), text("Photo", 0.3, 0.5), text("Photo", 0.3, 0.6)]
expectEqual(try? MuseLabel.find("general", index: nil, in: screen), screen[0], "exact match wins")
expect((try? MuseLabel.find("Photo", index: nil, in: screen)) == nil, "ambiguous label is refused")
expectEqual(try? MuseLabel.find("Photo", index: 1, in: screen), screen[3], "index picks a match")
expect((try? MuseLabel.find("Photo", index: 9, in: screen)) == nil, "index out of range")
for name in ["phone.open", "phone.run", "device.guide"] {
    let entry = MuseCatalog.commands()[name] as? [String: Any]
    expect((entry?["description"] as? String)?.contains("texting") == true, "\(name) says when to use the iPhone")
}
let apps = "com.apple.Preferences\tSettings\ncom.google.chrome.ios\tChrome\na\tMaps\nb\tGoogle Maps\nc\tNotes\nd\tNotes"
expectEqual(MuseApps.find("settings", in: apps)?.bundle, "com.apple.Preferences", "app by name")
expectEqual(MuseApps.find("Google Chrome", in: apps)?.bundle, "com.google.chrome.ios", "app by its longer name")
expectEqual(MuseApps.find("Maps", in: apps)?.bundle, "a", "exact app name wins")
expect(MuseApps.find("Notes", in: apps) == nil && MuseApps.find("Mail", in: apps) == nil && MuseApps.find("a", in: "") == nil, "unclear or missing app")
do { // Texting
    typealias N = MusePerson.Number
    let mum = MusePerson(given: "Mum", numbers: [N(label: "mobile", value: "+447700900001")])
    let josh = MusePerson(given: "Josh's", family: "Mum", numbers: [N(label: "mobile", value: "+447700900002")])
    let ann = MusePerson(given: "Ann", family: "Lee", numbers: [N(label: "home", value: "1111"), N(label: "work", value: "2222")])
    let ann2 = MusePerson(given: "Ann", family: "Ray", numbers: [N(label: "home", value: "3333"), N(label: "mobile", value: "4444")])
    let people = [mum, mum, josh, ann, ann2]
    func fails(_ body: () throws -> Any) -> String { do { _ = try body(); return "" } catch { return (error as? MuseFailure)?.message ?? "?" } }
    expect((try? MusePeople.find("my mom", in: people)) == mum, "mom finds Mum, and a duplicate is fine")
    let similar = fails { try MusePeople.find("Mum", in: [josh]) }
    expect(similar.contains("Similar: Josh's Mum") && similar.contains("Nothing was sent"), "never someone else's mum: \(similar)")
    expect(fails { try MusePeople.find("Ann", in: people) }.contains("2 contacts"), "two people called Ann")
    expect((try? MusePeople.find("ann lee", in: people)) == ann, "full name")
    expect(fails { try MusePeople.find("Zed", in: people) }.contains("No contact"), "unknown name")
    expect(fails { try MusePeople.number(of: ann, label: nil) }.contains("home, work"), "asks which number")
    expect(!fails { try MusePeople.number(of: ann, label: nil) }.contains("1111"), "numbers stay private")
    expectEqual(try? MusePeople.number(of: ann, label: "Work"), "2222", "number by label")
    expectEqual(try? MusePeople.number(of: ann2, label: nil), "4444", "mobile first")
    expectEqual(MuseDraft.link(number: "+44 (7700) 900-001", text: "Hi & bye?\n#1 \u{1F600}"), "sms:+447700900001&body=Hi%20%26%20bye%3F%0A%231%20%F0%9F%98%80", "link")
    expect(MuseDraft.link(number: "1", text: "hi") == nil, "no number")
    expect((try? MuseRequest.parse("phone.message", ["to": "Mum", "text": "Hi \u{1F600}", "confirmed": true])) == .message(to: "Mum", number: nil, text: "Hi \u{1F600}", confirmed: true), "message")
    for bad in [["to": "Mum"], ["text": "hi"], ["to": "!", "text": "hi"], ["to": "Mum", "text": " "], ["to": "Mum", "text": "a\u{0007}b"], ["to": "Mum", "text": String(repeating: "a", count: 501)]] {
        expect((try? MuseRequest.parse("phone.message", bad)) == nil, "bad message \(bad.keys)")
    }
    func at(_ text: String, _ x: Double, _ y: Double, _ width: Double = 0.3) -> MuseText { MuseText(text: text, box: CGRect(x: x, y: y - 0.01, width: width, height: 0.02)) }
    let button = CGRect(x: 0.87, y: 0.535, width: 0.08, height: 0.037)
    func check(_ title: String, _ lines: [MuseText], _ text: String, names: [String] = ["Mum"]) -> MuseDraft.Check {
        MuseDraft.check(names: names, text: text, texts: [at(title, 0.4, 0.1)] + lines, buttons: [button])
    }
    let ready = MuseDraft.Check.ready(CGPoint(x: button.midX, y: button.midY))
    let old = at("See you", 0.5, 0.49)
    expectEqual(check("Mum >", [old, at("I'm on my way!", 0.15, 0.553)], "I'm on my way!"), ready, "right chat and text")
    expectEqual(check("To: Mum", [at("On my", 0.15, 0.528), at("way", 0.15, 0.553)], "On my way"), ready, "two lines")
    expectEqual(check("Mum & Dad", [at("hi", 0.15, 0.553)], "hi"), .wrongChat, "a group is not Mum")
    expectEqual(check("Josh's Mum", [at("hi", 0.15, 0.553)], "hi"), .wrongChat, "another chat")
    expectEqual(check("Mum v", [at("hi", 0.15, 0.553)], "hi", names: ["Mum \u{1F600}"]), ready, "emoji in the name")
    expectEqual(check("Mum", [at("hi hi", 0.15, 0.553)], "hi"), .wrongText, "an older draft is in the way")
    expectEqual(check("Mum", [at("old draft", 0.15, 0.528), at("hi", 0.15, 0.553)], "hi"), .wrongText, "an older draft above")
    expectEqual(check("Mum", [at("no", 0.15, 0.553)], "on"), .wrongText, "short texts must match exactly")
    expectEqual(check("Mum", [at("iMessage", 0.15, 0.553)], "hi"), .wrongText, "empty field")
    expectEqual(MuseDraft.check(names: ["Mum"], text: "hi", texts: [at("Mum", 0.4, 0.1), at("hi", 0.15, 0.553)], buttons: []), .wrongText, "no send button")
}
expect(MuseCatalog.whenToUse.contains("stay silent") && MuseCatalog.callReminder.contains("need a yes before sending"), "quiet on a call, but still asks before sending")
expect(MuseCatalog.whenToUse.contains("Okay, on it") && MuseCatalog.callReminder.contains("Never say that you will try"), "says it is on it, not that it will try")
expect(MuseCatalog.guide.contains(MuseCatalog.whenToUse), "the guide says when to use the iPhone")
do {
    func allowed(_ x: Double, _ y: Double, _ texts: [MuseText], confirmed: Bool = false) -> Bool {
        (try? MuseGuard.check(point: CGPoint(x: x, y: y), in: texts, confirmed: confirmed)) != nil
    }
    let button = [text("Delete Account", 0.5, 0.8), text("Profile", 0.5, 0.2)]
    expect(!allowed(0.1, 0.8, button), "edge of a wide button needs a yes")
    expect(!allowed(0.5, 0.825, button), "bottom of a tall button needs a yes")
    expect(allowed(0.1, 0.8, button, confirmed: true), "confirmed edge tap")
    expect(allowed(0.1, 0.2, button), "other rows are free")
    let pair = [text("Delete", 0.25, 0.6), text("Cancel", 0.75, 0.6)]
    expect(allowed(0.75, 0.6, pair) && allowed(0.92, 0.6, pair), "Cancel beside Delete is free")
    let icons = [text("Wallet", 0.15, 0.5), text("Notes", 0.4, 0.5)]
    expect(!allowed(0.15, 0.45, icons, confirmed: true), "icon of a blocked app")
    expect(allowed(0.4, 0.45, icons), "icon beside a blocked app")
    expect(MuseGuard.isPartOfBlockedName("Cash") && !MuseGuard.isPartOfBlockedName("Calendar"), "part of a blocked name")
}
expectEqual(MuseGuard.text(at: CGPoint(x: 0.31, y: 0.401), in: screen)?.text, "General Info", "text under a tap")
let space = MuseSpace(imageWidth: 1206, imageHeight: 2622)
expectEqual(space.height, 1304, "space keeps the aspect ratio")
expectEqual(space.fraction(CGPoint(x: 300, y: 652)), CGPoint(x: 0.5, y: 0.5), "centre")
expectEqual(space.fraction(CGPoint(x: 600, y: 10)), nil, "outside the screen")

// Every advertised command is one this phone understands.
let samples: [String: String] = ["phone.tap": #"{"label":"A"}"#, "phone.type": #"{"text":"a"}"#, "phone.key": #"{"key":"tab"}"#,
    "phone.swipe": #"{"direction":"up"}"#, "phone.open": #"{"name":"Notes"}"#, "phone.wait": #"{"seconds":1}"#,
    "phone.expect": #"{"text":"a"}"#, "phone.message": #"{"to":"Mum","text":"a"}"#, "phone.siri": #"{"request":"Play a"}"#, "phone.run": #"{"steps":"[{\"command\":\"home\"}]"}"#]
for name in MuseCatalog.commands().keys where name != "device.guide" {
    expect(parse(name, samples[name] ?? "{}") != nil, "\(name) is implemented")
}
expect(JSONSerialization.isValidJSONObject(MuseCatalog.commands()), "the catalog is valid JSON")
// Longer tasks
func list(_ count: Int, _ more: String = "") -> String { "{\"steps\":[" + Array(repeating: #"{"command":"home"}"#, count: count).joined(separator: ",") + "]\(more)}" }
expectEqual(parse("phone.run", list(2, ",\"background\":true")), .job([.home, .home]), "a task that goes on by itself")
expect(parse("phone.run", list(13)) == nil && parse("phone.run", list(60, ",\"background\":true")) != nil && parse("phone.run", list(61, ",\"background\":true")) == nil, "it may have more steps")
expectEqual(parse("phone.jobs", #"{"cancel":"all"}"#), .jobs(cancel: .all, wait: 0), "stopping all tasks")
expectEqual(parse("phone.jobs", #"{"cancel":2,"wait":900}"#), .jobs(cancel: .one(2), wait: 40), "stopping one, and a limit to waiting")
expect(parse("phone.jobs", #"{"cancel":"banana"}"#) == nil && parse("phone.jobs", #"{"cancel":""}"#) == .jobs(cancel: nil, wait: 0), "a wrong number stops nothing")
expect(MuseCatalog.guide.utf8.count <= 4096, "Muse accepts the guide: \(MuseCatalog.guide.utf8.count) bytes")
expect(MuseCatalog.whenToUse.contains("carry on with the task") && MuseCatalog.spokeReminder.contains("did not cancel"), "a question does not end a task")
// Talking to other people
for name in ["phone.message", "phone.siri", "phone.run", "phone.open", "device.guide"] {
    let words = ((MuseCatalog.commands()[name] as? [String: Any])?["description"] as? String) ?? ""
    expect(words.contains(MuseManners.rule), "\(name) says when to stay out of a conversation")
}
for text in [MuseCatalog.callReminder, MuseCatalog.spokeReminder] {
    expect(text.contains(MuseManners.reminder), "every answer on a call repeats it")
}
for text in [MuseManners.rule, MuseManners.reminder] {
    for part in [MuseManners.pause, MuseManners.resume, "someone else"] { expect(text.contains(part), "it covers \(part)") }
}
expect(MuseManners.rule.contains("not sure") && MuseManners.rule.contains("do not have to say your name"), "unsure means no action, but requests need no name")
expect(MuseManners.rule.contains("stop always counts"), "the user can stop it even while it waits")
finish("CommandTests")
