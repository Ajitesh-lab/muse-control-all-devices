import SwiftUI

/// Bars that move with the user's voice, or with Muse's.
struct MuseWave: View {
    let tone: MuseTone
    let meter: MuseMeter?
    var height = 24.0
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let isLive = tone.isMoving && !still
        TimelineView(.animation(minimumInterval: 1 / 60, paused: !isLive)) { time in
            let level = isLive ? meter?.next() ?? 0 : 0
            Canvas { context, size in
                let heights = isLive ? heights(time.date.timeIntervalSinceReferenceDate, level) : MuseBars.resting
                context.fill(MuseBars(heights: heights).path(in: CGRect(origin: .zero, size: size)), with: .foreground)
            }
        }
        .frame(width: height * 4 / 3, height: height)
        .foregroundStyle(tone.colour)
        .accessibilityHidden(true)
    }

    /// Working runs a wave through the bars. A voice makes them jump.
    private func heights(_ time: Double, _ level: Double) -> [Double] {
        let isBusy = tone == .work || tone == .wait
        return MuseBars.shape.enumerated().map { index, shape in
            let phase = Double(index)
            let idle = isBusy ? 9 * (0.5 + 0.5 * sin(time * 5 - phase * 0.9)) : 1.5 * (1 + sin(time * 2 + phase))
            let voice = level * 20 * shape * (0.82 + 0.18 * sin(time * 13 + phase * 1.7))
            return min(4 + max(idle, voice), 24)
        }
    }
}
