import LecternCore
import SwiftUI

struct ChatWorkHint: Equatable {
    enum Glyph: Hashable {
        case mark, topicMap, slides, deck, card, web, writing, moduleOverview, sourceSearch, both

        var step: Self {
            switch self {
            case .slides, .deck: .both
            default: self
            }
        }
    }
    var doing: String
    var done: String?
    var glyph: Glyph = .mark
    var detail: String?
    var chips: [String] = []
    var groups = 1
}

struct ChatWorkingIndicator: View {
    let hint: ChatWorkHint
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let module: Bool
    init(_ hint: ChatWorkHint, module: Bool = false) { self.hint = hint; self.module = module }
    init(doing: String, done: String?) { self.init(ChatWorkHint(doing: doing, done: done)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: !module && hint.glyph == .topicMap ? .center : .top, spacing: 9) {
                glyph.frame(width: 18, height: 18).padding(.top, module ? 1 : 0).accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) { title; chips }
                    VStack(alignment: .leading, spacing: 5) {
                        title
                        if !hint.chips.isEmpty { chips }
                    }
                }
                .frame(minHeight: module ? 20 : nil)
            }
            .frame(minHeight: hint.glyph == .topicMap ? 20 : nil)
            if let detail = hint.detail {
                Text(detail).font(.system(size: 12)).foregroundStyle(Theme.quiet)
                    .lineLimit(1).padding(.leading, 27)
                    .padding(.top, module || hint.glyph == .topicMap ? -3 : 0)
            }
            HStack(spacing: 8) {
                HStack(spacing: 3) {
                    ForEach(0..<hint.groups, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(index == hint.groups - 1 ? Theme.ai : Theme.ink.opacity(0.75))
                            .frame(width: 6, height: 6)
                            .modifier(ChatActivityPulse(active: index == hint.groups - 1 && !reduceMotion))
                            .transition(reduceMotion ? .identity : .scale(scale: 0.4).combined(with: .opacity))
                    }
                }.accessibilityHidden(true)
                if let done = hint.done {
                    Label(done, systemImage: "checkmark").font(.system(size: 11)).foregroundStyle(Theme.faint)
                }
            }.padding(.leading, 27)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: hint.doing)
        .animation(reduceMotion || !module ? nil : .easeOut(duration: 0.25), value: hint.chips)
        .accessibilityElement(children: .combine)
    }

    private var title: some View {
        Text(hint.doing).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink)
            .id(hint.doing).transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 3)), removal: .identity))
    }

    private var chips: some View {
        HStack(spacing: 4) {
            ForEach(hint.chips, id: \.self) { label in
                ChatActivityChip(label: label, current: label == hint.chips.last)
                    .overlay {
                        if module {
                            RoundedRectangle(cornerRadius: Radius.s)
                                .strokeBorder(label == hint.chips.last ? Theme.ai : Theme.border)
                        }
                    }
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 3)))
            }
        }
    }

    @ViewBuilder private var glyph: some View {
        if hint.glyph == .mark {
            if reduceMotion { LogoMark().fill(Theme.ai) } else { DrawingLogoMark() }
        } else {
            ActivityGlyph(kind: hint.glyph, module: module).id(module ? hint.glyph.step : hint.glyph)
        }
    }
}

struct ChatActivityChip: View {
    let label: String
    var current = false

    var body: some View {
        Tag(label, tone: current ? .ai : .neutral, shape: .square).monospacedDigit()
    }
}

struct ChatActivityPulse: ViewModifier {
    let active: Bool
    @State private var low = false

    func body(content: Content) -> some View {
        content.opacity(active && low ? 0.35 : 1)
            .onChange(of: active, initial: true) { _, active in
                withAnimation(active ? .easeInOut(duration: 0.5).repeatForever(autoreverses: true) : nil) { low = active }
            }
    }
}

private struct ActivityGlyph: View {
    let kind: ChatWorkHint.Glyph
    let module: Bool
    @State private var start = Date.now
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
            let time = max(0, context.date.timeIntervalSince(start))
            let side: CGFloat = module || kind == .topicMap || kind == .sourceSearch ? 18 : 16
            let flip = cycle(time, period: 2)
            let spin = cycle(time, period: 1.8)
            ZStack {
                switch kind {
                case .mark: Color.clear
                case .topicMap:
                    TopicMapGlyph(date: context.date, reduceMotion: reduceMotion)
                case .slides where !module:
                    let scan = cycle(time, period: 2.6)
                    RoundedRectangle(cornerRadius: Radius.s).strokeBorder(Theme.ai, lineWidth: 1.4)
                        .background(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                line(10); line(8); line(6)
                            }.padding(.top, 3)
                        }
                        .overlay(alignment: .top) {
                            Rectangle().fill(Theme.ai.opacity(0.8)).frame(height: 2).offset(y: 1 + 9 * scan)
                        }.frame(width: 18, height: 14)
                case .deck where !module:
                    let fan = cycle(time, period: 1.6)
                    card.opacity(0.35).rotationEffect(.degrees(-22 * fan)).offset(x: -3 * fan)
                    card.opacity(0.6).rotationEffect(.degrees(16 * fan)).offset(x: 3 * fan)
                    card.offset(y: -2 * fan)
                case .moduleOverview, .sourceSearch, .slides, .deck, .both:
                    ModuleActivityGlyph(kind: kind, frame: ModuleActivityFrame(elapsed: time, reduceMotion: reduceMotion))
                case .card:
                    card.opacity(0.35).rotationEffect(.degrees(-12)).offset(x: -2, y: 1)
                    card.overlay(line(6)).rotation3DEffect(.degrees(180 * flip), axis: (x: 0, y: 1, z: 0))
                case .web:
                    Circle().strokeBorder(Theme.ai, lineWidth: 1.4)
                    Ellipse().strokeBorder(Theme.ai, lineWidth: 1.2).scaleEffect(x: 0.12 + 0.8 * spin, y: 1)
                    Ellipse().strokeBorder(Theme.ai.opacity(0.4), lineWidth: 1).scaleEffect(x: 0.95 - 0.8 * spin, y: 1)
                    line(14)
                case .writing:
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(0..<3) { row in
                            let progress = (time - Double(row) * 0.25).truncatingRemainder(dividingBy: 1.6)
                            line(16 - CGFloat(row) * 4)
                                .scaleEffect(x: reduceMotion ? 1 : min(1, max(0, progress / 0.72)), anchor: .leading)
                        }
                    }
                }
            }.frame(width: side, height: side)
        }
    }

    private func cycle(_ time: Double, period: Double) -> Double {
        reduceMotion ? 0.5 : (1 - cos(2 * .pi * time / period)) / 2
    }

    private var card: some View {
        RoundedRectangle(cornerRadius: 2).fill(Theme.surface)
            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Theme.ai, lineWidth: 1.4))
            .frame(width: 11, height: 15)
    }

    private func line(_ width: CGFloat) -> some View {
        Capsule().fill(Theme.ai).frame(width: width, height: 1.5)
    }
}

/// The sidebar owns the clock origin, so each map read starts with the theme alone.
private struct TopicMapGlyph: View {
    let date: Date
    let reduceMotion: Bool
    @State private var start = Date.now

    var body: some View {
        let frame = TopicMapFrame(elapsed: date.timeIntervalSince(start), reduceMotion: reduceMotion)
        Canvas { context, _ in
            let ink = GraphicsContext.Shading.color(Theme.ai)
            context.fill(Path(roundedRect: CGRect(x: 1, y: 1, width: 4, height: 4), cornerSize: CGSize(width: 1, height: 1)), with: ink)

            // Scale the strokes around the SVG origins, including their round caps.
            func line(x: Double, y: Double, from start: CGPoint = .zero, to end: CGPoint,
                      scaleX: Double = 1, scaleY: Double = 1,
                      opacity: Double = 1) {
                guard scaleX > 0, scaleY > 0, opacity > 0 else { return }
                var layer = context
                layer.opacity = opacity
                layer.translateBy(x: x, y: y)
                layer.scaleBy(x: scaleX, y: scaleY)
                var path = Path()
                path.move(to: start)
                path.addLine(to: end)
                layer.stroke(path, with: ink, style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
            }
            line(x: 7.5, y: 3, to: CGPoint(x: 8.5, y: 0))
            line(x: 3, y: 6, from: CGPoint(x: 0, y: 1), to: CGPoint(x: 0, y: 10), scaleY: frame.stem, opacity: 0.5)
            for (index, length) in [8.5, 6, 7.5].enumerated() {
                let row = frame.row(index)
                line(x: 6.5, y: 8 + 4 * Double(index), to: CGPoint(x: length, y: 0),
                     scaleX: row.width, opacity: row.opacity)
            }
        }
    }
}

/// Normalized keyframes from lectern-map.css (vln and rwl).
struct TopicMapFrame {
    let elapsed: TimeInterval
    let reduceMotion: Bool

    private func phase(delay: Double = 0) -> Double {
        max(0, elapsed - delay).truncatingRemainder(dividingBy: 2.4) / 2.4
    }

    var stem: Double {
        if reduceMotion { return 1 }
        let t = phase()
        if t < 0.30 { return UnitCurve.easeInOut.value(at: t / 0.30) }
        if t > 0.85 { return 1 - UnitCurve.easeInOut.value(at: (t - 0.85) / 0.15) }
        return 1
    }

    func row(_ index: Int) -> (width: Double, opacity: Double) {
        if reduceMotion { return (1, 1) }
        let t = phase(delay: Double(index) * 0.22)
        let growth = min(1, max(0, (t - 0.08) / 0.22))
        let fade = min(1, max(0, (t - 0.72) / 0.12))
        return (UnitCurve.easeOut.value(at: growth), 1 - UnitCurve.easeOut.value(at: fade))
    }
}

/// The mark traces its outline, fills, then wipes away, on a 2.2 s loop.
struct DrawingLogoMark: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.2) / 2.2
            let phase = Self.phase(t)
            ZStack {
                LogoMark().fill(Theme.ai.opacity(phase.fill))
                LogoMark().trim(from: phase.from, to: phase.to)
                    .stroke(Theme.ai, style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityHidden(true)
    }

    private static func phase(_ t: Double) -> (from: Double, to: Double, fill: Double) {
        func ease(_ x: Double) -> Double { x * x * (3 - 2 * x) }
        switch t {
        case ..<0.55: return (0, ease(t / 0.55), 0)
        case ..<0.70: return (0, 1, ease((t - 0.55) / 0.15))
        case ..<0.88: return (0, 1, 1)
        default: let x = ease((t - 0.88) / 0.12); return (x, 1, 1 - x)
        }
    }
}

extension LectureWindowModel {
    var displayedRunningChat: Job? {
        guard let job = runningChat else { return nil }
        if job.isLectureChat == true { return job.threadID == displayedChat.id ? job : nil }
        return displayedChat.id == lecture.currentChat.id ? job : nil
    }

    func chatWorkingHint(_ progress: JobProgress?, sourceLabel: String = "") -> ChatWorkHint? {
        ChatWorkHint.current(progress, sourceLabel: sourceLabel, cardNumbers: cardNumbers)
    }

    func chatActivityChip(_ ref: ContextRef) -> String? {
        ChatWorkHint.activityChip(ref, cardNumbers: cardNumbers)
    }
}

extension ChatWorkHint {
    static func current(_ progress: JobProgress?, sourceLabel: String = "", cardNumbers: [UUID: Int] = [:]) -> ChatWorkHint? {
        guard let progress, progress.stage != "Queued" else { return ChatWorkHint(doing: "Waiting for a free slot") }
        if progress.stage == "Stopping" { return ChatWorkHint(doing: "Stopping") }
        if ["Succeeded", "Failed", "Cancelled", "Persistence failed"].contains(progress.stage) { return nil }

        let activity = progress.activity
        // Keep the opening provider status, but skip generic updates after the first concrete activity.
        let firstConcrete = activity.firstIndex { !isGeneric($0) } ?? activity.endIndex
        let steps = activity[..<firstConcrete] + activity[firstConcrete...].filter { !isGeneric($0) }
        let current = steps.last ?? .waitingForProvider
        let answering = progress.streamedText.contains { !$0.isWhitespace }
        let visible = answering ? .writing : current
        let glyph = activityGlyph(visible)
        let prior = steps.dropLast().reversed().compactMap { step -> String? in
            switch step {
            case .reading, .provided, .pastedText, .searchedWeb, .readWebPage:
                return activityLabel(step, sourceLabel: sourceLabel, cardNumbers: cardNumbers)
            default:
                return nil
            }
        }.first
        let held = !answering && !isGeneric(current) && activity.last.map(isGeneric) == true && current != .writing
        var hint = ChatWorkHint(doing: activityLabel(visible, sourceLabel: sourceLabel, cardNumbers: cardNumbers, held: held),
                                done: prior, glyph: glyph)
        let groups = steps.map(activityGlyph)
        hint.groups = min(7, max(1, zip(groups, groups.dropFirst()).filter { $0 != $1 }.count + 1))
        if case .searchingWeb(let query) = visible, let query, !query.isEmpty {
            hint.detail = "“\(query)”"
        }
        if glyph == .slides || glyph == .card {
            let recent = steps.reversed().prefix { activityGlyph($0) == glyph }
            var chips: [String] = []
            for step in recent.reversed() {
                guard let ref = activityReference(step), let chip = activityChip(ref, cardNumbers: cardNumbers) else { continue }
                chips.removeAll { $0 == chip }
                chips.append(chip)
            }
            hint.chips = Array(chips.suffix(4))
        }
        return hint
    }

    fileprivate static func activityChip(_ ref: ContextRef, cardNumbers: [UUID: Int]) -> String? {
        switch ref {
        case .slide(let page): "S\(page)"
        case .card(let id): cardNumbers[id].map { "C\($0)" }
        default: nil
        }
    }

    private static func isGeneric(_ step: JobActivity) -> Bool {
        step == .waitingForProvider || step == .thinking
    }

    private static func activityReference(_ step: JobActivity) -> ContextRef? {
        switch step {
        case .loading(let ref), .reading(let ref), .provided(let ref): ref
        default: nil
        }
    }

    private static func activityGlyph(_ step: JobActivity) -> Glyph {
        if let ref = activityReference(step) {
            switch ref {
            case .slide, .allSlides: return .slides
            case .card: return .card
            case .allCards: return .deck
            }
        }
        switch step {
        case .accessingWeb, .searchingWeb, .readingWebPage, .searchedWeb, .readWebPage: return .web
        case .writing: return .writing
        case .searchingSources: return .sourceSearch
        case .readingSources, .images: return .slides
        default: return .mark
        }
    }

    private static func sourceName(_ ref: ContextRef, cardNumbers: [UUID: Int]) -> String {
        switch ref {
        case .slide(let page): "slide \(page)"
        case .card(let id): cardNumbers[id].map { "card \($0)" } ?? "a card"
        case .allSlides: "the slides"
        case .allCards: "your cards"
        }
    }

    private static func activityLabel(_ step: JobActivity, sourceLabel: String, cardNumbers: [UUID: Int], held: Bool = false) -> String {
        let selection = sourceLabel.isEmpty ? "sources" : sourceLabel
        func name(_ ref: ContextRef) -> String { sourceName(ref, cardNumbers: cardNumbers) }
        switch step {
        case .waitingForProvider: return "Contacting your AI provider"
        case .noting: return "Noting this down"
        case .thinking: return "Thinking about your question"
        case .writing: return "Writing the answer"
        case .loading(let ref):
            return (held ? "Source lookup · " : ref == .allCards ? "Searching " : "Reading ") + name(ref)
        case .reading(let ref): return "Read " + name(ref)
        case .provided(let ref): return "Using " + name(ref)
        case .images: return held ? "Your images" : "Reading your images"
        case .pastedText: return "Read pasted text"
        case .searchingSources: return (held ? "Search · " : "Searching ") + selection
        case .readingSources: return held ? "Source lookup" : "Reading attached material"
        case .accessingWeb: return held ? "Web activity" : "Using the web"
        case .searchingWeb: return held ? "Web search" : "Searching the web"
        case .readingWebPage(let host): return held ? "Web page · " + host : "Reading " + host
        case .searchedWeb: return "Searched the web"
        case .readWebPage(let source): return "Read " + source.host
        }
    }
}
