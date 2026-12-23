import CoreGraphics
import Foundation

/// A contact with at least one phone number. Numbers never leave the phone.
struct MusePerson: Equatable, Sendable {
    struct Number: Equatable, Sendable { let label: String; let value: String }
    /// The full name comes first, then every shorter name Messages may show.
    let names: [String]
    let numbers: [Number]

    init(given: String, family: String = "", nickname: String = "", company: String = "", numbers: [Number]) {
        let full = [given, family].filter { !$0.isEmpty }.joined(separator: " ")
        let short = given.isEmpty || family.isEmpty ? "" : "\(given) \(family.prefix(1))"
        names = [full, nickname, given, short, full.isEmpty ? company : ""].filter { !MuseGuard.words($0).isEmpty }
        self.numbers = numbers
    }
}

enum MusePeople {
    private static let families: [Set<String>] = [
        ["mum", "mom", "mam", "mummy", "mommy", "mother", "mama"], ["dad", "daddy", "father", "papa"],
    ]
    private static func key(_ name: String) -> [String] {
        MuseGuard.words(name).filter { $0 != "my" }.map { word in families.first { $0.contains(word) }?.min() ?? word }
    }

    /// Only a full match counts. "Mum" must never reach "Josh's Mum".
    static func find(_ name: String, in people: [MusePerson]) throws -> MusePerson {
        let wanted = key(name)
        guard !wanted.isEmpty else { throw MuseFailure("Give the contact's name.") }
        let exact = distinct(people.filter { $0.names.contains { key($0) == wanted } })
        if exact.count == 1 { return exact[0] }
        let close = exact.isEmpty ? people.filter { person in
            person.names.contains { Set(key($0)).isSuperset(of: wanted) }
        } : exact
        let names = Array(Set(close.compactMap(\.names.first))).sorted().prefix(5).joined(separator: ", ")
        if exact.isEmpty {
            throw MuseFailure("No contact is called \"\(name.prefix(40))\"." + (names.isEmpty ? "" : " Similar: \(names).")
                + " Nothing was sent. Ask the user which contact they mean.")
        }
        throw MuseFailure("\(exact.count) contacts match \"\(name.prefix(40))\": \(names). Nothing was sent. Ask the user which one, then use the full name.")
    }

    static func number(of person: MusePerson, label: String?) throws -> String {
        let numbers = person.numbers.reduce(into: [MusePerson.Number]()) { list, next in
            if !list.contains(where: { $0.value == next.value }) { list.append(next) }
        }
        func matching(_ label: String) -> [MusePerson.Number] {
            numbers.filter { MuseGuard.words($0.label) == MuseGuard.words(label) }
        }
        let labels = label.map { [$0] } ?? ["iPhone", "mobile"]
        for label in labels where matching(label).count == 1 { return matching(label)[0].value }
        if label == nil, numbers.count == 1 { return numbers[0].value }
        let known = numbers.map { $0.label.isEmpty ? "no label" : $0.label }.joined(separator: ", ")
        throw MuseFailure("Which number should be used? This contact has: \(known). Nothing was sent. Repeat with number set to one of these, or ask the user.")
    }

    /// The same person can be saved twice.
    private static func distinct(_ people: [MusePerson]) -> [MusePerson] {
        people.reduce(into: []) { list, next in
            let values = Set(next.numbers.map(\.value))
            if !list.contains(where: { Set($0.numbers.map(\.value)) == values }) { list.append(next) }
        }
    }
}

/// A message that Messages shows but has not sent yet.
enum MuseDraft {
    enum Check: Equatable { case ready(CGPoint), wrongChat, wrongText }

    static func dialable(_ number: String) -> String? {
        let digits = number.filter { $0.isASCII && $0.isNumber }
        guard (3...15).contains(digits.count) else { return nil }
        return (number.trimmingCharacters(in: .whitespaces).hasPrefix("+") ? "+" : "") + digits
    }

    /// Everything except plain letters and digits is escaped, so the text cannot add to the link.
    static func link(number: String, text: String) -> String? {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        guard let number = dialable(number), let body = text.addingPercentEncoding(withAllowedCharacters: plain) else { return nil }
        return "sms:\(number)&body=\(body)"
    }

    /// Ready only if the right name is at the top and exactly this text waits next to a send button.
    static func check(names: [String], text: String, texts: [MuseText], buttons: [CGRect]) -> Check {
        guard texts.contains(where: { $0.center.y < 0.17 && shows($0.text, names) }) else { return .wrongChat }
        let button = buttons.first { matches(waiting(beside: $0, in: texts), text) }
        return button.map { .ready(CGPoint(x: $0.midX, y: $0.midY)) } ?? .wrongText
    }

    private static func shows(_ title: String, _ names: [String]) -> Bool {
        var words = MuseGuard.words(title)
        if words.count > 1, words.first == "to" { words.removeFirst() }
        return names.contains { name in
            let wanted = MuseGuard.words(name)
            if words == wanted { return true }
            // An emoji in the name may be read as a stray letter.
            let symbols = name.unicodeScalars.contains { $0.properties.isEmojiPresentation || $0.value == 0xFE0F }
            return symbols && words.starts(with: wanted) && words.dropFirst(wanted.count).joined().count == 1
        }
    }

    /// The lines of the text field, from the button's row upwards.
    private static func waiting(beside button: CGRect, in texts: [MuseText]) -> String {
        let left = texts.filter { $0.box.maxX <= button.minX + 0.02 && $0.center.y <= button.midY + 0.025 }
            .sorted { $0.center.y > $1.center.y }
        var lines = [String](), y = button.midY + 0.005
        for item in left {
            guard y - item.center.y < 0.031 else { break }
            lines.append(item.text)
            y = item.center.y
        }
        return lines.reversed().joined(separator: " ")
    }

    /// Reading the screen can get a letter wrong in a long text, but not in a short one.
    private static func matches(_ found: String, _ wanted: String) -> Bool {
        let a = Array(MuseGuard.words(found).joined()), b = Array(MuseGuard.words(wanted).joined())
        let allowed = b.count / 15
        guard !b.isEmpty, abs(a.count - b.count) <= allowed else { return false }
        return a == b || distance(a, b) <= allowed
    }

    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var next = [i + 1]
            for (j, y) in b.enumerated() { next.append(min(row[j + 1] + 1, next[j] + 1, row[j] + (x == y ? 0 : 1))) }
            row = next
        }
        return row[b.count]
    }
}
