import SwiftUI

/// A single frame of the hand-drawn scramble sheet.
struct ScrambleFrame: View {
    static let restingFrame = 110
    let sheet: Image
    let ink: Color
    let side: CGFloat
    let frame: Int

    var body: some View {
        ink.mask {
            sheet
                .resizable()
                .interpolation(.high)
                .frame(width: side * 15, height: side * 15)
                .offset(x: -CGFloat(frame % 15) * side, y: -CGFloat(frame / 15) * side)
                .frame(width: side, height: side, alignment: .topLeading)
                .clipped()
                .luminanceToAlpha()
                .environment(\.layoutDirection, .leftToRight)
        }
        .frame(width: side, height: side)
    }
}

/// A 7.5-second loop sampled at 30 fps. Only the monochrome stroke is stored.
struct BrainMark: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    let side: CGFloat
    var animated = false
    var cycle: TimeInterval = 7.5

    var body: some View {
        let moving = animated && !reduceMotion && scenePhase == .active
        TimelineView(.animation(minimumInterval: cycle / 225, paused: !moving)) { context in
            let elapsed = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
            let frame = moving ? Int(elapsed * 225 / cycle) : ScrambleFrame.restingFrame
            ScrambleFrame(sheet: Image("Scramble"), ink: .primary, side: side, frame: frame)
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

struct BrainProgressStyle: ProgressViewStyle {
    @Environment(\.controlSize) private var size

    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 10) {
            BrainMark(side: size == .small ? 16 : size == .large ? 54 : 26, animated: true)
            configuration.label
        }
    }
}
