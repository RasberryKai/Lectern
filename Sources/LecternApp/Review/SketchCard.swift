import LecternCore
import SwiftUI

// MARK: - Animation

/// A card is written line by line, stamped with the Lectern mark, and dealt onto the pile.
/// The stamp fades as the card lands, so pile cards stay plain and the loop has no seam.
/// Pure function of time, so Reduce Motion simply freezes it on a finished card.
struct GenerationAnimation: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let period: Double = 3.2

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            scene(phase: reduceMotion ? 0.8 : CGFloat(t.truncatingRemainder(dividingBy: Self.period) / Self.period))
        }
        .frame(width: 280, height: 200)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func scene(phase p: CGFloat) -> some View {
        let deal = ease(seg(p, 0.84, 1))
        ZStack {
            // The pile shifts back one slot while the finished card lands on top; slots look
            // identical, so the loop has no seam.
            ForEach((0..<3).reversed(), id: \.self) { slot in
                SketchCard(lines: [1, 1, 1, 1, 1], divider: 1, stamp: 0)
                    .pose(.lerp(Pose.slot(slot), Pose.slot(slot + 1), deal))
            }
            let enter = ease(seg(p, 0, 0.1))
            SketchCard(lines: [ease(seg(p, 0.10, 0.24)), ease(seg(p, 0.22, 0.32)),
                               ease(seg(p, 0.40, 0.52)), ease(seg(p, 0.50, 0.62)), ease(seg(p, 0.60, 0.70))],
                       divider: ease(seg(p, 0.32, 0.40)),
                       stamp: overshoot(seg(p, 0.72, 0.79)) * (1 - deal))
                .pose(.lerp(Pose(y: 10 * (1 - enter), scale: 0.97 + 0.03 * enter, opacity: enter), .slot(0), deal))
        }
        .offset(y: 14)
    }

    private func seg(_ p: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { min(max((p - a) / (b - a), 0), 1) }
    private func ease(_ x: CGFloat) -> CGFloat { x * x * (3 - 2 * x) }
    private func overshoot(_ x: CGFloat) -> CGFloat {
        let c: CGFloat = 1.9, u = x - 1
        return 1 + (c + 1) * u * u * u + c * u * u
    }
}

private struct Pose {
    var x: CGFloat = 0, y: CGFloat = 0, angle: Double = 0, scale: CGFloat = 1, opacity: Double = 1

    static func slot(_ index: Int) -> Pose {
        switch index {
        case 0: Pose(x: -14, y: -10, angle: -6, scale: 0.95)
        case 1: Pose(x: 16, y: -18, angle: 5, scale: 0.91)
        case 2: Pose(x: -22, y: -25, angle: -10, scale: 0.87)
        default: Pose(x: 0, y: -34, angle: 0, scale: 0.84, opacity: 0)
        }
    }

    static func lerp(_ a: Pose, _ b: Pose, _ t: CGFloat) -> Pose {
        Pose(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t, angle: a.angle + (b.angle - a.angle) * Double(t),
             scale: a.scale + (b.scale - a.scale) * t, opacity: a.opacity + (b.opacity - a.opacity) * Double(t))
    }
}

private extension View {
    func pose(_ pose: Pose) -> some View {
        scaleEffect(pose.scale).rotationEffect(.degrees(pose.angle)).offset(x: pose.x, y: pose.y).opacity(pose.opacity)
    }
}

/// A flashcard drawn as ink: question lines, a rule, answer lines, and the mark as approval stamp.
private struct SketchCard: View {
    /// Draw progress 0...1 for two question lines then three answer lines.
    let lines: [CGFloat]
    let divider: CGFloat
    let stamp: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    private static let widths: [CGFloat] = [118, 78, 140, 132, 92]

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: Radius.l).fill(Theme.surface)
            RoundedRectangle(cornerRadius: Radius.l).strokeBorder(colorScheme == .dark ? Theme.faint : Theme.border, lineWidth: 1)
            VStack(alignment: .leading, spacing: 7) {
                line(0, height: 6, color: Theme.ink.opacity(0.72))
                line(1, height: 6, color: Theme.ink.opacity(0.72))
                Rectangle().fill(Theme.borderStrong)
                    .frame(width: 148 * divider, height: 1)
                    .frame(width: 148, alignment: .leading)
                    .padding(.vertical, 3)
                line(2, height: 5, color: Theme.accent.opacity(0.5))
                line(3, height: 5, color: Theme.accent.opacity(0.5))
                line(4, height: 5, color: Theme.accent.opacity(0.5))
            }
            .padding(16)
            LogoMark().fill(Theme.accent)
                .frame(width: 24, height: 24)
                .scaleEffect(0.4 + 0.6 * stamp)
                .opacity(Double(min(stamp, 1)))
                .offset(x: 146, y: 10)
        }
        .frame(width: 184, height: 116)
        .compositingGroup()
        .shadow(color: Theme.shadow.opacity(0.07), radius: 10, y: 4)
    }

    private func line(_ index: Int, height: CGFloat, color: Color) -> some View {
        let width = Self.widths[index]
        return Capsule().fill(color)
            .frame(width: width * lines[index], height: height)
            .frame(width: width, alignment: .leading)
    }
}

/// The compact 18pt board glyph has its own writing and dealing sequence.
struct SketchGlyph: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { tick in
            let time = tick.date.timeIntervalSinceReferenceDate
            let phase = reduceMotion ? 0.8 : time.truncatingRemainder(dividingBy: 3.2) / 3.2
            let deal = ease(phase, 0.82, 0.96)
            let enter = ease(phase, 0, 0.08)
            ZStack {
                page(Theme.borderStrong).rotationEffect(.degrees(-12)).offset(x: 0.5, y: 1)
                page(Theme.ink)
                    .overlay {
                        VStack(alignment: .leading, spacing: 1.4) {
                            Capsule().frame(width: 6 * ease(phase, 0.1, 0.24), height: 1.3)
                            Capsule().frame(width: 4 * ease(phase, 0.22, 0.32), height: 1.3)
                            Rectangle().fill(Theme.borderStrong).frame(width: 6, height: 1)
                            Capsule().fill(Theme.accent).frame(width: 5.5 * ease(phase, 0.5, 0.64), height: 1.3)
                        }.foregroundStyle(Theme.ink)
                    }
                    .scaleEffect(1 - 0.1 * deal).rotationEffect(.degrees(-12 * deal))
                    .offset(x: deal - 0.5, y: 2 * (1 - enter - deal)).opacity(enter * (1 - deal))
            }
        }.frame(width: 18, height: 18)
    }

    private func page(_ stroke: Color) -> some View {
        RoundedRectangle(cornerRadius: Radius.s).fill(Theme.surface)
            .strokeBorder(stroke, lineWidth: 1.2).frame(width: 11, height: 14)
    }

    // CSS ease = cubic-bezier(.25,.1,.25,1). Invert the x coordinate.
    private func ease(_ phase: Double, _ start: Double, _ end: Double) -> Double {
        if phase <= start { return 0 }
        if phase >= end { return 1 }
        let x = (phase - start) / (end - start)
        var low = 0.0, high = 1.0
        for _ in 0..<12 {
            let t = (low + high) / 2
            if 0.75 * t * (1 - t) + t * t * t < x { low = t } else { high = t }
        }
        let t = (low + high) / 2
        return 0.3 * t * (1 - t) * (1 - t) + t * t * (3 - 2 * t)
    }
}
