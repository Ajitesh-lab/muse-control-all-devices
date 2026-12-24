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
                CallButtons(state: context.state)
            }.padding(18)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Mark(state: context.state, height: 34).frame(maxHeight: .infinity) }
                DynamicIslandExpandedRegion(.trailing) { CallButtons(state: context.state) }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.title).font(.headline).contentTransition(.opacity).frame(maxHeight: .infinity)
                }
            } compactLeading: {
                Mark(state: context.state, height: 20)
            } compactTrailing: {
                // The microphone being on must never be a surprise.
                MicrophoneSign(state: context.state)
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

/// Whether Muse can hear the user.
private struct MicrophoneSign: View {
    let state: SkydiveAttributes.ContentState

    var body: some View {
        let isOff = state.voice == .off
        Image(systemName: isOff || state.isMuted ? "mic.slash.fill" : "mic.fill").font(.caption)
            .foregroundStyle(isOff ? Color.secondary : state.isMuted ? .orange : .green)
            .accessibilityLabel(isOff ? "Microphone off" : state.isMuted ? "Muted" : "Microphone on")
    }
}

/// Starts, mutes and ends the call from any app.
private struct CallButtons: View {
    let state: SkydiveAttributes.ContentState

    var body: some View {
        HStack(spacing: 10) {
            if state.voice == .off {
                Button(intent: StartTalkingIntent()) { label("mic.fill", .blue) }.accessibilityLabel("Talk to Muse")
            } else {
                if state.isMuted {
                    Button(intent: UnmuteIntent()) { label("mic.slash.fill", .orange) }.accessibilityLabel("Unmute")
                } else {
                    Button(intent: MuteIntent()) { label("mic.fill", .gray) }.accessibilityLabel("Mute")
                }
                Button(intent: StopTalkingIntent()) { label("phone.down.fill", .red) }.accessibilityLabel("End call")
            }
        }
        .buttonStyle(.plain)
    }

    private func label(_ symbol: String, _ colour: Color) -> some View {
        Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(.white)
            .frame(width: 44, height: 44).background(colour, in: Circle())
    }
}
