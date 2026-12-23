import ActivityKit
import SwiftUI
import WidgetKit

@main struct SkydiveWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SkydiveAttributes.self) { context in
            HStack(spacing: 14) {
                Mark(state: context.state, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.state.title).font(.headline).contentTransition(.opacity)
                    Text("Muse can see and use this iPhone").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                TalkButton(voice: context.state.voice)
            }.padding(18)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Mark(state: context.state, height: 34).frame(maxHeight: .infinity) }
                DynamicIslandExpandedRegion(.trailing) { TalkButton(voice: context.state.voice) }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.title).font(.headline).contentTransition(.opacity).frame(maxHeight: .infinity)
                }
            } compactLeading: {
                Mark(state: context.state, height: 20)
            } compactTrailing: {
                // The microphone being on must never be a surprise.
                Image(systemName: context.state.voice == .off ? "mic.slash.fill" : "mic.fill").font(.caption)
                    .foregroundStyle(context.state.voice == .off ? Color.secondary : .green)
                    .accessibilityLabel(context.state.voice == .off ? "Microphone off" : "Microphone on")
            } minimal: {
                Mark(state: context.state, height: 20)
            }
        }
    }
}

/// The wave. iOS does not let it move all the time here, so it changes height and colour instead.
private struct Mark: View {
    let state: SkydiveAttributes.ContentState
    let height: Double

    var body: some View {
        MuseBars(heights: state.tone.isMoving ? MuseBars.raised : MuseBars.resting)
            .fill(state.tone.colour)
            .frame(width: height * 4 / 3, height: height)
            .accessibilityElement().accessibilityLabel(state.title)
    }
}

/// Turns the microphone on or off from any app.
private struct TalkButton: View {
    let voice: SkydiveAttributes.Voice

    var body: some View {
        if voice == .off {
            Button(intent: StartTalkingIntent()) { label("mic.fill", .blue) }
                .buttonStyle(.plain).accessibilityLabel("Talk to Muse")
        } else {
            Button(intent: StopTalkingIntent()) { label("mic.slash.fill", .red) }
                .buttonStyle(.plain).accessibilityLabel("Stop talking")
        }
    }

    private func label(_ symbol: String, _ colour: Color) -> some View {
        Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(.white)
            .frame(width: 44, height: 44).background(colour, in: Circle())
    }
}
