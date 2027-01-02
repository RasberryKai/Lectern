import SwiftUI

/// The large illustrations are distinct from the 18 pt activity glyphs in normal answers.
/// They run only while their owning, real operation is in flight.
struct ModuleReadingArtwork: View {
    enum Kind: Equatable { case pages, slides, topics, notes }
    let kind: Kind
    var paused = false
    var warning = false
    @State private var pausedAt: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var started = Date()

    var body: some View {
        TimelineView(.animation(paused: reduceMotion || paused)) { timeline in
            Canvas { context, size in
                var context = context
                context.scaleBy(x: size.width / 112, y: size.height / 80)
                let elapsed = max(0, (pausedAt ?? timeline.date).timeIntervalSince(started))
                switch kind {
                case .pages: pages(context, elapsed: elapsed)
                case .slides: slides(context, elapsed: elapsed)
                case .topics: topics(context, elapsed: elapsed)
                case .notes: notes(context, elapsed: elapsed)
                }
            }
        }
        .frame(width: 112, height: 80).background(warning ? Theme.surface : Theme.canvas, in: RoundedRectangle(cornerRadius: Radius.m))
        .clipShape(RoundedRectangle(cornerRadius: Radius.m)).accessibilityHidden(true)
        .opacity(warning ? 0.8 : paused ? 0.55 : 1)
        .onChange(of: kind) { _, _ in
            started = Date()
            pausedAt = paused ? started : nil
        }
        .onChange(of: paused, initial: true) { _, stopped in
            if stopped { pausedAt = Date() }
            else if let pausedAt {
                started.addTimeInterval(Date().timeIntervalSince(pausedAt))
                self.pausedAt = nil
            }
        }
    }

    private func pages(_ context: GraphicsContext, elapsed: Double) {
        moduleBox(context, CGRect(x: 26, y: 10, width: 60, height: 76), radius: Radius.s)
        for row in 0..<3 {
            let y = CGFloat(20 + row * 23)
            moduleLine(context, x: 35, y: y, width: 14, height: 3, color: Theme.ink)
            for subrow in 0..<2 {
                let phase = modulePhase(elapsed, delay: Double(row * 2 + subrow) * 0.24, duration: 2.4)
                let scale = reduceMotion ? 1 : moduleTween(phase, [(0, 0), (0.14, 1), (1, 1)], curve: .easeOut)
                let opacity = reduceMotion ? 1 : moduleTween(phase, [(0, 1), (0.82, 1), (0.92, 0), (1, 0)], curve: .easeOut)
                moduleLine(context, x: 35, y: y + CGFloat(7 + subrow * 6), width: (subrow == 0 ? 42 : 29.4) * scale,
                           height: 2, color: Theme.ai, opacity: opacity)
            }
        }
    }

    private func slides(_ context: GraphicsContext, elapsed: Double) {
        for offset in [10.0, 5.0] {
            moduleBox(context, CGRect(x: 22 + offset, y: 20 - offset, width: 68, height: 44), radius: Radius.s)
        }
        let phase = modulePhase(elapsed, duration: 2.4)
        let x = reduceMotion ? 0 : moduleTween(phase, [(0, 0), (0.84, 0), (0.98, -26), (0.99, 5), (1, 0)], curve: .easeInOut)
        let opacity = reduceMotion ? 1 : moduleTween(phase, [(0, 1), (0.84, 1), (0.98, 0), (0.99, 0), (1, 1)], curve: .easeInOut)
        var front = context; front.opacity = opacity; front.translateBy(x: x, y: 0)
        moduleBox(front, CGRect(x: 22, y: 20, width: 68, height: 44), radius: Radius.s)
        moduleLine(front, x: 30, y: 28, width: 26, height: 3, color: Theme.ink)
        for row in 0..<3 {
            let p = modulePhase(elapsed, delay: Double(row) * 0.24, duration: 2.4)
            let scale = reduceMotion ? 1 : moduleTween(p, [(0, 0), (0.14, 1), (1, 1)], curve: .easeOut)
            let alpha = reduceMotion ? 1 : moduleTween(p, [(0, 1), (0.82, 1), (0.92, 0), (1, 0)], curve: .easeOut)
            moduleLine(front, x: 30, y: CGFloat(36 + row * 7), width: (row == 0 ? 50 : 35) * scale,
                       height: 2, color: Theme.ai, opacity: alpha)
        }
    }

    private func topics(_ context: GraphicsContext, elapsed: Double) {
        for row in 0..<4 {
            let y = 14 + CGFloat(row) * (43.0 / 3.0)
            let phase = modulePhase(elapsed, delay: Double(row) * 0.4, duration: 2.4)
            let scan = reduceMotion ? 0 : moduleTween(phase, [(0, 0), (0.08, 1), (0.14, 1), (0.22, 0), (1, 0)], curve: .easeInOut)
            let hit = reduceMotion ? (row == 1 ? 0.0 : 1.0) : (row == 1 ? 0 : moduleTween(phase, [(0, 0), (0.08, 0), (0.16, 1), (0.60, 1), (0.72, 0), (1, 0)], curve: .easeOut))
            let circle = Path(ellipseIn: CGRect(x: 16, y: y, width: 9, height: 9))
            context.stroke(circle, with: .color(Theme.borderStrong), lineWidth: 1.5)
            var ink = context; ink.opacity = hit
            ink.fill(circle, with: .color(Theme.ai)); ink.stroke(circle, with: .color(Theme.ai), lineWidth: 1.5)
            moduleLine(context, x: 33, y: y + 3, width: row.isMultiple(of: 2) ? 63 : 44.1, height: 3, color: Theme.borderStrong)
            moduleLine(context, x: 33, y: y + 3, width: row.isMultiple(of: 2) ? 63 : 44.1, height: 3, color: Theme.ai, opacity: scan)
        }
    }

    private func notes(_ context: GraphicsContext, elapsed: Double) {
        for row in 0..<4 {
            let y = CGFloat(7 + row * 17)
            if row > 0 { moduleLine(context, x: 18, y: y - 5, width: 76, height: 1, color: Theme.border) }
            if row < 3 {
                let phase = modulePhase(elapsed, delay: Double(row) * 0.3, duration: 2.4)
                let scan = reduceMotion ? 0 : moduleTween(phase, [(0, 0), (0.08, 1), (0.14, 1), (0.22, 0), (1, 0)], curve: .easeInOut)
                let widths = [60.8, 47.12, 54.72]
                moduleLine(context, x: 18, y: y + 3, width: widths[row], height: 3, color: Theme.borderStrong)
                moduleLine(context, x: 18, y: y + 3, width: widths[row], height: 3, color: Theme.ai, opacity: scan)
            } else {
                let phase = modulePhase(elapsed, duration: 2.4)
                let scale = reduceMotion ? 1 : moduleTween(phase, [(0, 0), (0.42, 0), (0.58, 1), (1, 1)], curve: .easeOut)
                let alpha = reduceMotion ? 1 : moduleTween(phase, [(0, 1), (0.88, 1), (1, 0)], curve: .easeOut)
                moduleLine(context, x: 18, y: y + 3, width: 41.04 * scale, height: 3, color: Theme.ai, opacity: alpha)
            }
        }
    }
}

struct ModuleReadingBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var started = Date()
    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            GeometryReader { geometry in
                let halfCycle = max(0, timeline.date.timeIntervalSince(started)) / 1.3
                let fraction = halfCycle.truncatingRemainder(dividingBy: 2)
                let progress = reduceMotion ? 1 : UnitCurve.easeInOut.value(at: fraction <= 1 ? fraction : 2 - fraction)
                Capsule().fill(Theme.ai).frame(width: geometry.size.width * 0.35)
                    .offset(x: geometry.size.width * 0.35 * 1.86 * progress)
            }
        }
        .frame(height: 4).background(Theme.border, in: Capsule()).clipShape(Capsule()).accessibilityHidden(true)
    }
}

struct ModuleReadingStep: Identifiable {
    var id: String { title }
    let title: String
    var result: String? = nil
    var isComplete = false
}

/// Conversions and chat actions use the stop shortcut. Imports supply their own rows and controls.
struct ModuleWorkingBlock<Rows: View, Footer: View>: View {
    let kind: ModuleReadingArtwork.Kind
    let title: String
    let detail: String
    var progress: Double? = nil
    var paused = false
    var warning = false
    var onPage = false
    @ViewBuilder var rows: () -> Rows
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                ModuleReadingArtwork(kind: kind, paused: paused, warning: warning)
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(Theme.body.weight(.semibold)).foregroundStyle(Theme.ink)
                        .lineLimit(2).truncationMode(.middle).help(title)
                    Text(detail).font(Theme.small.monospacedDigit()).foregroundStyle(warning ? Theme.ink : Theme.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                    if let progress {
                        ProgressBar(value: progress, total: 1, tone: paused ? .paused : .ai, importing: true).padding(.top, 2)
                    } else { ModuleReadingBar() }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, onPage ? 6 : 0)
            }
            .padding(11).background(warning ? Theme.amberWash : Color.clear)
            .accessibilityElement(children: .combine)
            rows()
            ChatChangeDivider()
            footer()
        }
        .clipShape(RoundedRectangle(cornerRadius: Radius.l))
        .panel(padding: 0, stroke: warning ? Theme.amber.opacity(0.45) : Theme.borderStrong)
    }
}

extension ModuleWorkingBlock where Rows == ModuleWorkingSteps, Footer == ModuleStopFooter {
    init(kind: ModuleReadingArtwork.Kind, title: String, detail: String,
         steps: [ModuleReadingStep], currentStep: Int = 0) {
        self.init(kind: kind, title: title, detail: detail) {
            ModuleWorkingSteps(steps: steps, currentStep: currentStep)
        } footer: { ModuleStopFooter() }
    }
}

struct ModuleWorkingSteps: View {
    let steps: [ModuleReadingStep]
    let currentStep: Int
    var body: some View {
        if !steps.isEmpty {
            ChatChangeDivider()
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                    ModuleStepLabel(title: step.isComplete ? step.result ?? step.title : step.title,
                                    status: step.isComplete ? .done : index == currentStep ? .active : .later)
                }
            }.padding(.horizontal, 12).padding(.vertical, 9)
        }
    }
}

struct ModuleStopFooter: View {
    var body: some View {
        HStack(spacing: 4) {
            Text("Stop with")
            Image(systemName: "stop.fill").font(.system(size: 9))
            Text("below or")
            ShortcutKey(text: "⌘.")
        }.font(Theme.small).foregroundStyle(Theme.quiet).padding(.horizontal, 12).padding(.vertical, 9)
    }
}

struct ModuleStepLabel: View {
    enum Status { case done, active, waiting, later, failed }
    let title: String
    let status: Status
    var detail: String? = nil
    var singleLine = false

    private var ink: Color {
        switch status {
        case .done, .waiting: Theme.quiet
        case .active, .failed: Theme.ink
        case .later: Theme.faint
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                if status == .done {
                    Circle().fill(Theme.good)
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.surface)
                } else {
                    Circle().strokeBorder(status == .active ? Theme.ai : status == .failed ? Theme.bad : Theme.borderStrong,
                                          lineWidth: 1.5)
                    if status == .active { Circle().fill(Theme.ai).frame(width: 6, height: 6) }
                }
            }.frame(width: 14, height: 14).accessibilityHidden(true)
            Text(title).font(Theme.questionDetail.weight(status == .active ? .medium : .regular))
                .foregroundStyle(ink).lineLimit(singleLine ? 1 : nil)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let detail {
                Text(detail).font(Theme.importDetail).fixedSize()
                    .foregroundStyle(status == .active ? Theme.ai : status == .failed ? Theme.bad : Theme.quiet)
            }
        }
        .frame(minHeight: 18).accessibilityElement(children: .combine)
        .accessibilityValue(status == .done ? "Done" : "")
    }
}

struct ModuleInstructionMoveArtwork: View {
    var running: Bool
    var failed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var started = Date()

    var body: some View {
        TimelineView(.animation(paused: !running || reduceMotion)) { timeline in
            Canvas { context, size in
                var context = context
                context.translateBy(x: (size.width - 342) / 2, y: (size.height - 120) / 2)
                let elapsed = max(0, timeline.date.timeIntervalSince(started))
                moduleBox(context, CGRect(x: 0, y: 0, width: 104, height: 120), radius: Radius.s)
                moduleLine(context, x: 14, y: 16, width: 38, height: 4, color: Theme.ink)
                for row in 0..<4 {
                    let phase = modulePhase(elapsed, delay: Double(row) * 0.55, duration: 3.6)
                    let moving = running && !reduceMotion
                    let shift = moving ? moduleTween(phase, [(0, 0), (0.08, 0), (0.20, 46), (0.88, 46), (0.89, 0), (1, 0)], curve: .easeInOut) : 0
                    let alpha = moving ? moduleTween(phase, [(0, 1), (0.08, 1), (0.20, 0), (0.89, 0), (1, 1)], curve: .easeInOut) : 1
                    let widths = [74.0, 59.2, 74.0, 45.88]
                    moduleLine(context, x: 14 + shift, y: CGFloat(36 + row * 16), width: widths[row], height: 4,
                               color: moving && phase >= 0.08 && phase < 0.89 ? Theme.ai : Theme.borderStrong, opacity: alpha)
                }
                var arrow = Path()
                arrow.move(to: CGPoint(x: 136, y: 60)); arrow.addLine(to: CGPoint(x: 152, y: 60))
                arrow.move(to: CGPoint(x: 146, y: 54)); arrow.addLine(to: CGPoint(x: 152, y: 60)); arrow.addLine(to: CGPoint(x: 146, y: 66))
                context.stroke(arrow, with: .color(running ? Theme.ai : Theme.faint), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                moduleBox(context, CGRect(x: 184, y: 0, width: 158, height: 120), radius: Radius.m)
                for row in 0..<4 {
                    if row > 0 { moduleLine(context, x: 198, y: CGFloat(4 + row * 28), width: 130, height: 1, color: Theme.border) }
                    guard !failed else { continue }
                    let moving = running && !reduceMotion
                    let phase = modulePhase(elapsed, delay: Double(row) * 0.55 + 0.3, duration: 3.6)
                    let scale = moving ? moduleTween(phase, [(0, 0), (0.05, 0), (0.18, 1), (1, 1)], curve: .easeOut) : 1
                    let alpha = moving ? moduleTween(phase, [(0, 1), (0.84, 1), (0.94, 0), (1, 0)], curve: .easeOut) : 1
                    let widths = [101.4, 80.6, 101.4, 65.0]
                    moduleLine(context, x: 198, y: CGFloat(12 + row * 28), width: widths[row] * scale, height: 4, color: Theme.ai, opacity: alpha)
                    let sourcePhase = modulePhase(elapsed, delay: Double(row) * 0.55 + 0.45, duration: 3.6)
                    let sourceAlpha = moving ? moduleTween(sourcePhase, [(0, 0), (0.08, 0), (0.16, 1), (0.84, 1), (0.94, 0), (1, 0)], curve: .easeOut) : 1
                    moduleLine(context, x: 198, y: CGFloat(21 + row * 28), width: 44.2, height: 3, color: Theme.borderStrong, opacity: sourceAlpha)
                }
            }
        }
        .background(Theme.canvas).accessibilityHidden(true)
        .onChange(of: running) { _, value in if value { started = Date() } }
    }
}

private func modulePhase(_ elapsed: Double, delay: Double = 0, duration: Double) -> Double {
    guard elapsed >= delay else { return 0 }
    return (elapsed - delay).truncatingRemainder(dividingBy: duration) / duration
}

/// Each segment uses the CSS keyframe's easing, including pauses between keyframes.
private func moduleTween(_ phase: Double, _ frames: [(Double, Double)], curve: UnitCurve) -> Double {
    guard let first = frames.first, let last = frames.last else { return 0 }
    if phase <= first.0 { return first.1 }
    for index in 1..<frames.count {
        let before = frames[index - 1], after = frames[index]
        if phase <= after.0 {
            let t = curve.value(at: (phase - before.0) / (after.0 - before.0))
            return before.1 + (after.1 - before.1) * t
        }
    }
    return last.1
}

private func moduleLine(_ context: GraphicsContext, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat,
                        color: Color, opacity: Double = 1) {
    guard width > 0, opacity > 0 else { return }
    var context = context; context.opacity *= opacity
    context.fill(Path(roundedRect: CGRect(x: x, y: y, width: width, height: height),
                      cornerSize: CGSize(width: Radius.s / 2, height: Radius.s / 2)), with: .color(color))
}

private func moduleBox(_ context: GraphicsContext, _ rect: CGRect, radius: CGFloat) {
    let path = Path(roundedRect: rect, cornerSize: CGSize(width: radius, height: radius))
    context.fill(path, with: .color(Theme.surface))
    context.stroke(path, with: .color(Theme.borderStrong), lineWidth: 1)
}
