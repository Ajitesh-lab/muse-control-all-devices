import SwiftUI

/// What Muse did in this session. Never holds typed text or anything read from the screen.
struct MuseHistory: View {
    let entries: [MuseSession.Entry]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List(entries) { entry in
            HStack(spacing: 12) {
                Image(systemName: entry.result == .done ? "checkmark" : entry.result == .running ? "circle.dotted" : "hand.raised.fill")
                    .foregroundStyle(entry.result == .refused ? .orange : .secondary).frame(width: 24)
                    .accessibilityLabel(entry.result == .done ? "Done" : entry.result == .running ? "Running" : "Not done")
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                    if let times = Self.times(entry) { Text(times).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                Text(entry.date, style: .time).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("What Muse did").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { dismiss() } }
    }

    private static func times(_ entry: MuseSession.Entry) -> String? {
        let parts = [entry.thinking.map { String(format: "Muse %.1f s", $0) }, entry.seconds.map { String(format: "iPhone %.1f s", $0) }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
