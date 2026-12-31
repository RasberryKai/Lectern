import AppKit
import LecternCore
import SwiftUI

struct KnowledgeAnchors: PreferenceKey {
    static let defaultValue: [UUID: Anchor<CGRect>] = [:]
    static func reduce(value: inout [UUID: Anchor<CGRect>], nextValue: () -> [UUID: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

struct KnowledgeMetrics {
    let many: Bool
    let narrow: Bool
    var size: CGFloat { narrow ? 20 : many ? 18 : 23 }
    var line: CGFloat { narrow ? 34 : many ? 30 : 37 }
    var inset: CGFloat { narrow ? 30 : 44 }
    var gap: CGFloat { many ? 14 : 20 }
    var tracking: CGFloat { -0.012 * size }
}

/// Core Text determines the line breaks for the entire paragraph, including
/// punctuation outside a highlight. Split into words only after typesetting.
struct KnowledgeTypeset {
    struct Word {
        let text: String
        let emphasized: Bool
        let position: CGPoint
    }
    struct Clause: Identifiable {
        let sentence: KnowledgeSentence
        var id: UUID { sentence.id }
        var words = [Word]()
        var lines = [CGRect]()
        var bounds: CGRect { lines.reduce(.null) { $0.union($1) } }
    }
    var clauses = [Clause]()
    var height: CGFloat = 0

    init(_ sentences: [KnowledgeSentence], width: CGFloat, metrics: KnowledgeMetrics) {
        guard width > 0 else { return }
        let plain = NSFont.systemFont(ofSize: metrics.size)
        let bold = NSFont.systemFont(ofSize: metrics.size, weight: .semibold)
        for group in Dictionary(grouping: sentences, by: \.paragraph).sorted(by: { $0.key < $1.key }) {
            if height > 0 { height += metrics.gap }
            let paragraph = NSMutableAttributedString()
            var runs = [(clause: Int, range: NSRange, emphasized: Bool)]()
            for sentence in group.value {
                let index = clauses.count
                clauses.append(Clause(sentence: sentence))
                let separator = paragraph.length == 0 ? "" : " "
                for (part, bolded) in [(separator + sentence.before, false), (sentence.highlight, true), (sentence.after, false)] where !part.isEmpty {
                    runs.append((index, NSRange(location: paragraph.length, length: part.utf16.count), bolded))
                    paragraph.append(NSAttributedString(string: part, attributes: [
                        .font: bolded ? bold : plain, .kern: metrics.tracking
                    ]))
                }
            }
            let setter = CTTypesetterCreateWithAttributedString(paragraph)
            let string = paragraph.string as NSString
            var start = 0
            var firstRun = 0
            while start < paragraph.length {
                let count = max(1, CTTypesetterSuggestLineBreak(setter, start, width))
                let line = CTTypesetterCreateLine(setter, CFRange(location: start, length: count))
                let range = NSRange(location: start, length: count)
                while firstRun < runs.count && NSMaxRange(runs[firstRun].range) <= start { firstRun += 1 }
                for run in runs.dropFirst(firstRun) {
                    if run.range.location >= NSMaxRange(range) { break }
                    let intersection = NSIntersectionRange(run.range, range)
                    let part = string.substring(with: intersection)
                    var offset = intersection.location
                    var rect = CGRect.null
                    for segment in part.split(omittingEmptySubsequences: false, whereSeparator: \.isWhitespace) {
                        let length = segment.utf16.count
                        if length > 0 {
                            let a = CTLineGetOffsetForStringIndex(line, offset, nil)
                            let b = CTLineGetOffsetForStringIndex(line, offset + length, nil)
                            let box = CGRect(x: min(a, b), y: height, width: abs(b - a), height: metrics.line)
                            rect = rect.union(box)
                            clauses[run.clause].words.append(Word(text: String(segment), emphasized: run.emphasized,
                                position: CGPoint(x: box.minX, y: box.midY)))
                        }
                        offset += length + 1
                    }
                    if run.emphasized && !rect.isNull {
                        let h = ceil(metrics.size * 1.2) + (metrics.many ? 4 : 6)
                        clauses[run.clause].lines.append(rect.insetBy(dx: -4, dy: (metrics.line - h) / 2))
                    }
                }
                height += metrics.line
                start += count
            }
        }
    }
}

struct KnowledgeProse: View {
    let text: KnowledgeText
    let metrics: KnowledgeMetrics
    let failed: Bool
    let fresh: Set<UUID>
    let selected: UUID?
    let removing: UUID?
    let toggle: (UUID) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered: UUID?
    @FocusState private var nativeFocus: UUID?
    @State private var keyboardFocus: UUID?
    private var focused: UUID? { keyboardFocus ?? nativeFocus }
    @State private var width: CGFloat = 0
    @State private var layout = KnowledgeTypeset([], width: 0, metrics: .init(many: false, narrow: false))
    @State private var arriving = Set<UUID>()

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(layout.clauses) { clause in
                let id = clause.id
                let active = hovered == id || selected == id || focused == id
                let dim = (selected ?? hovered).map { $0 != id } ?? false
                let writing = text.pending.contains(id) && !failed
                KnowledgeClause(clause: clause, metrics: metrics, active: active,
                                focused: focused == id, writing: writing,
                                arrived: arriving.contains(id), fresh: !fresh.isDisjoint(with: clause.sentence.noteIDs))
                    .opacity(removing == id ? 0 : dim ? 0.42 : 1)
                    .animation(reduce ? nil : .easeOut(duration: 0.18), value: dim)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(reduce ? .identity : .asymmetric(insertion: .identity,
                        removal: .opacity.animation(.easeOut(duration: 0.2))))
                if !clause.lines.isEmpty {
                    target(clause, writing: writing)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: layout.height, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0; typeset() }
        .onChange(of: metrics.size) { typeset() }
        .onChange(of: metrics.many) { typeset() }
        .onChange(of: text) { old, new in
            arriving = Set(new.sentences.filter { !old.pending.isDisjoint(with: $0.noteIDs) && !new.pending.contains($0.id) }.map(\.id))
            hovered = nil
            keyboardFocus = nil
            typeset()
        }
        .background(KeyMonitor { event, editing in
            // macOS normally skips buttons when full keyboard access is off.
            // Keep native traversal for other controls and text editors.
            guard isEnabled, !editing, selected == nil else { return false }
            let modifiers = Key.modifiers(event)
            if let id = keyboardFocus, modifiers.isEmpty {
                if Key.isReturn(event) || event.keyCode == Key.space {
                    if !event.isARepeat { toggle(id) }
                    return true
                }
                if event.keyCode == Key.escape { keyboardFocus = nil; nativeFocus = nil; return true }
            }
            guard event.keyCode == Key.tab, modifiers.isEmpty || modifiers == .shift else { return false }
            let ids = layout.clauses.map(\.id).filter { failed || !text.pending.contains($0) }
            let back = modifiers == .shift
            let current = focused.flatMap { ids.firstIndex(of: $0) } ?? (back ? ids.count : -1)
            let next = current + (back ? -1 : 1)
            guard ids.indices.contains(next) else { keyboardFocus = nil; nativeFocus = nil; return false }
            keyboardFocus = ids[next]
            nativeFocus = ids[next]
            return true
        })
        .onChange(of: metrics.narrow) { keyboardFocus = nil }
        .onDisappear { hovered = nil; keyboardFocus = nil }
    }

    private func typeset() {
        layout = KnowledgeTypeset(text.sentences, width: width, metrics: metrics)
    }

    private func target(_ clause: KnowledgeTypeset.Clause, writing: Bool) -> some View {
        let bounds = clause.bounds
        let id = clause.id
        let shape = KnowledgeHitShape(lines: clause.lines.map { $0.offsetBy(dx: -bounds.minX, dy: -bounds.minY) })
        let button = Button {
            keyboardFocus = nil
            toggle(id)
        } label: {
            Color.clear.frame(width: bounds.width, height: bounds.height)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .contentShape(shape)
        .focusable(!writing, interactions: .activate)
        .focused($nativeFocus, equals: id)
        .focusEffectDisabled()
        .onKeyPress(keys: [.return, .space]) { _ in toggle(id); return .handled }
        .disabled(writing)
        .accessibilityLabel(clause.sentence.highlight)
        .accessibilityHint(clause.sentence.before + clause.sentence.highlight + clause.sentence.after)
        .accessibilityValue(selected == id ? "Expanded" : "Collapsed")
        return button.onContinuousHover { phase in
            if case .active(let point) = phase, shape.lines.contains(where: { $0.contains(point) }) {
                hovered = id
            } else if hovered == id { hovered = nil }
        }
        .anchorPreference(key: KnowledgeAnchors.self, value: .bounds) { [id: $0] }
        .offset(x: bounds.minX, y: bounds.minY)
    }
}

nonisolated private struct KnowledgeHitShape: Shape {
    let lines: [CGRect]
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for line in lines { path.addRect(line) }
        return path
    }
}

private struct KnowledgeClause: View {
    let clause: KnowledgeTypeset.Clause
    let metrics: KnowledgeMetrics
    let active, focused, writing, arrived, fresh: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var blue = false
    @State private var landed = true
    @State private var sweep = false
    private var curve: Animation { .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.32) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if !writing {
                ForEach(Array(clause.lines.enumerated()), id: \.offset) { _, rect in
                    let shape = RoundedRectangle(cornerRadius: Radius.s)
                    ZStack(alignment: .leading) {
                        Theme.aiWash.frame(width: active ? rect.width : 0)
                            .animation(reduce ? nil : .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.22), value: active)
                        Theme.borderStrong.frame(width: max(0, rect.width - 8), height: 1.5)
                            .offset(x: 4, y: metrics.size * 0.35 + (metrics.many ? 5 : 6))
                            .opacity(active ? 0 : 1)
                            .animation(reduce ? nil : .easeOut(duration: 0.18), value: active)
                    }
                    .frame(width: rect.width, height: rect.height, alignment: .leading)
                    .clipShape(shape)
                    .overlay { if focused { shape.stroke(Theme.ai, lineWidth: 2) } }
                    .offset(x: rect.minX, y: rect.minY)
                }
            }
            ForEach(Array(clause.words.enumerated()), id: \.offset) { index, word in
                Text(verbatim: word.text)
                    .font(.system(size: metrics.size, weight: word.emphasized ? .semibold : .regular))
                    .tracking(metrics.tracking)
                    .fixedSize()
                    .foregroundStyle(ink(for: word))
                    .frame(height: metrics.line)
                    .opacity(landed ? 1 : 0)
                    .offset(x: word.position.x, y: word.position.y - metrics.line / 2 + (landed ? 0 : 7))
                    .animation(reduce || !landed ? nil : curve.delay(Double(index) * 0.032), value: landed)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: writing) {
            sweep = false
            if writing && !reduce { withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) { sweep = true } }
        }
        .onChange(of: fresh) { _, value in
            if !value && !arrived { blue = false }
        }
        .task(id: clause.sentence) {
            guard !writing, arrived || fresh else { blue = false; return }
            blue = true
            if !reduce {
                landed = false
                await Task.yield()
                landed = true
            }
            try? await Task.sleep(for: .seconds(4.2))
            if !Task.isCancelled { withAnimation(reduce ? nil : .easeOut(duration: 0.9)) { blue = false } }
        }
    }

    private func ink(for word: KnowledgeTypeset.Word) -> AnyShapeStyle {
        guard writing else {
            return AnyShapeStyle(word.emphasized ? (blue ? Theme.ai : Theme.ink) : Theme.ink.opacity(0.87))
        }
        guard !reduce else { return AnyShapeStyle(Theme.faint) }
        let width = max(1, clause.bounds.width)
        let relative = (word.position.x - clause.bounds.minX) / width
        let start = (sweep ? 0.0 : -2.0) - relative
        let font = NSFont.systemFont(ofSize: metrics.size, weight: word.emphasized ? .semibold : .regular)
        let scale = width / max(1, (word.text as NSString).size(withAttributes: [.font: font]).width)
        return AnyShapeStyle(LinearGradient(stops: [.init(color: Theme.faint, location: 0.35),
            .init(color: Theme.ai, location: 0.5), .init(color: Theme.faint, location: 0.65)],
            startPoint: UnitPoint(x: start * scale, y: 0), endPoint: UnitPoint(x: (start + 3) * scale, y: 0)))
    }
}
