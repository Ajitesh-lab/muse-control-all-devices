import CoreGraphics
import Foundation

/// Finds what Muse means on the screen. macOS knows the exact names and places of most buttons, links and fields.
/// Words read from the picture fill in the rest.
enum MacTargets {
    private static let kinds = [
        "AXButton": "button", "AXMenuItem": "menu item", "AXMenuButton": "menu", "AXPopUpButton": "menu", "AXLink": "link", "AXCheckBox": "checkbox", "AXRadioButton": "option",
        "AXSwitch": "switch", "AXTab": "tab", "AXTextField": "field", "AXTextArea": "field", "AXComboBox": "field", "AXSearchField": "field",
        "AXDisclosureTriangle": "arrow", "AXSlider": "slider", "AXIncrementor": "stepper",
    ]
    static let maximumControls = 80

    static func isControl(_ role: String) -> Bool { kinds[role] != nil || role == "AXMenuBarItem" }
    private static func clean(_ text: String) -> String { MuseGuard.words(text).joined(separator: " ") }

    /// Prefers a control with exactly this name, then a word with exactly this name, then anything that contains it.
    static func find(_ label: String, index: Int?, texts: [MuseText], controls: [MacElement], space: MuseSpace) throws -> CGPoint {
        let wanted = clean(label)
        guard !wanted.isEmpty else { throw MuseFailure("The label has no letters or numbers. Use x and y.") }
        let exact = unique(controls.filter { clean($0.label) == wanted })
        if index == nil, exact.count == 1 { return exact[0].center }

        // Words inside a control that also matches are the same place.
        func places(_ matches: (String) -> Bool) -> [CGPoint] {
            let hits = unique(controls.filter { matches(clean($0.label)) })
            let words = texts.filter { item in matches(clean(item.text)) && !hits.contains { $0.frame.contains(item.center) } }
            return (hits.map(\.center) + words.map { aim(label, in: $0) }).sorted { ($0.y, $0.x) < ($1.y, $1.x) }
        }
        var found = places { $0 == wanted }
        if found.isEmpty { found = places { " \($0) ".contains(" \(wanted) ") } }
        if found.isEmpty { found = places { $0.contains(wanted) } }
        guard !found.isEmpty else { throw MuseFailure("\"\(label.prefix(60))\" is not on the screen.") }
        if let index {
            guard found.indices.contains(index) else { throw MuseFailure("There are only \(found.count) matches.") }
            return found[index]
        }
        guard found.count == 1 else {
            let list = found.prefix(8).enumerated().map { "\($0) at \(Int($1.x * space.width)),\(Int($1.y * space.height))" }.joined(separator: "; ")
            throw MuseFailure("\(found.count) places match \"\(label.prefix(60))\". Repeat with index: \(list).")
        }
        return found[0]
    }

    /// The one control a near miss was meant for. Two close ones are not guessed between.
    static func nearest(_ point: CGPoint, _ controls: [MacElement], space: MuseSpace) -> CGPoint? {
        let near = unique(controls.filter { control in
            let x = max(control.frame.minX - point.x, 0, point.x - control.frame.maxX) * space.width
            let y = max(control.frame.minY - point.y, 0, point.y - control.frame.maxY) * space.height
            return hypot(x, y) <= 8 && control.frame.width * space.width < 80 && control.frame.height * space.height < 60
        })
        return near.count == 1 ? near[0].center : nil
    }

    /// Controls that the texts do not show already, such as icons and fields: [name, kind, x, y].
    static func payload(_ controls: [MacElement], beside texts: [MuseText], in space: MuseSpace) -> [[Any]] {
        unique(controls).filter { control in
            guard let kind = kinds[control.role] else { return false }
            return kind == "field" || !texts.contains { control.frame.contains($0.center) && clean($0.text) == clean(control.label) }
        }.prefix(maximumControls).map {
            [String($0.label.prefix(80)), kinds[$0.role] ?? "", Int(($0.center.x * space.width).rounded()), Int(($0.center.y * space.height).rounded())]
        }
    }

    /// A link in a heading or a button in a button is one place.
    private static func unique(_ controls: [MacElement]) -> [MacElement] {
        controls.reduce(into: []) { list, next in
            if !list.contains(where: { clean($0.label) == clean(next.label) && ($0.frame.contains(next.center) || next.frame.contains($0.center)) }) { list.append(next) }
        }
    }

    /// Neighbours such as tabs are often read as one line, so its middle may belong to something else.
    static func aim(_ label: String, in item: MuseText) -> CGPoint {
        guard !item.text.isEmpty, let range = item.text.range(of: label.trimmingCharacters(in: .whitespaces), options: [.caseInsensitive, .diacriticInsensitive]),
              !range.isEmpty else { return item.center }
        let start = item.text.distance(from: item.text.startIndex, to: range.lowerBound), length = item.text.distance(from: range.lowerBound, to: range.upperBound)
        return CGPoint(x: item.box.minX + item.box.width * (Double(start) + Double(length) / 2) / Double(item.text.count), y: item.box.midY)
    }
}

extension MacElement {
    var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
}
