import LecternCore
import SwiftUI

/// Coverage: selected slides on the left, a curved line to each card made from them on the right.
///
/// View-only. It reads card sources, slide selection, skip reasons and verdicts the lecture
/// already stores. Uncovered slides get a red outline. Opening from Review can also
/// show the focused card's source slide when it was left out in Prepare.
struct CoverageView: View {
    let model: LectureWindowModel
    @State private var cardPreview: CoverageCardPreview?

    private var sourceURL: URL { model.app.store.sourceURL(moduleID: model.ref.moduleID, lectureID: model.ref.lectureID) }

    var body: some View {
        let lecture = model.lecture
        let cards = model.scopedCards
        let numbers = model.cardNumbers
        var cardsByPage: [Int: [Card]] = [:]
        for card in cards { for page in Set(card.sourcePages) { cardsByPage[page, default: []].append(card) } }
        var skipReasons: [Int: String] = [:]
        // Skip reasons are stored for the lecture and can be replaced by a later generation.
        if model.reviewCardScope == .all {
            for skipped in lecture.skippedSlides { skipReasons[skipped.slide] = skipped.reason }
        }
        let entryPage = model.coverageEntryPage
        let slides = lecture.slides.filter { $0.isSelected || $0.pageIndex + 1 == entryPage }
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 28) {
                    if slides.isEmpty {
                        Text("Select slides in Prepare to see their cards here.")
                            .font(Theme.body).foregroundStyle(Theme.quiet)
                    }
                    ForEach(slides) { slide in
                        let page = slide.pageIndex + 1
                        CoverageRow(
                            slide: slide, cards: cardsByPage[page] ?? [], numbers: numbers,
                            skipReason: skipReasons[page], showsBacks: model.coverageShowsBacks,
                            isEntrySlide: page == entryPage, sourceURL: sourceURL,
                            layoutRevision: model.lecture.pdfLayoutRevision, sourcePageCount: model.lecture.pageCount,
                            enlargeSlide: { model.enlargedPage = page },
                            previewCard: { card, number in
                                cardPreview = CoverageCardPreview(card: card, number: number)
                            }
                        )
                        .id(page)
                    }
                }
                .frame(maxWidth: 880, alignment: .leading)
                .padding(.horizontal, 32).padding(.top, 32).padding(.bottom, 40)
                .frame(maxWidth: .infinity)
            }
            .onAppear {
                if let entryPage { proxy.scrollTo(entryPage, anchor: .center) }
            }
        }
        .background(Theme.canvasGrid)
        .sheet(item: $cardPreview) { preview in
            CoverageCardSheet(preview: preview)
        }
    }
}

// MARK: - Row

private struct CoverageRow: View {
    let slide: SlideState
    let cards: [Card]
    let numbers: [UUID: Int]
    let skipReason: String?
    let showsBacks: Bool
    let isEntrySlide: Bool
    let sourceURL: URL
    let layoutRevision: UUID?
    let sourcePageCount: Int
    let enlargeSlide: () -> Void
    let previewCard: (Card, Int) -> Void

    static let slideWidth: CGFloat = 220
    static let linesWidth: CGFloat = 140
    static let cardSpacing: CGFloat = 10

    private var page: Int { slide.pageIndex + 1 }
    private var hasLiveCards: Bool { cards.contains { $0.verdict != .bad } }
    private var uncovered: Bool { !hasLiveCards }

    var body: some View {
        HStack(alignment: .slideCenter, spacing: Self.linesWidth) {
            slideColumn.frame(width: Self.slideWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: Self.cardSpacing) {
                ForEach(cards) { card in
                    let number = numbers[card.id] ?? 0
                    CoverageCard(
                        card: card, number: number, otherPages: Set(card.sourcePages).subtracting([page]).sorted(),
                        showsBack: showsBacks, preview: { previewCard(card, number) }
                    )
                    .anchorPreference(key: CoverageAnchors.self, value: .unitPoint(.leading)) {
                        CoverageAnchors(cards: [$0])
                    }
                }
            }
            .frame(minWidth: 240, maxWidth: 520, alignment: .leading)
            .alignmentGuide(.slideCenter) { $0[VerticalAlignment.center] }
        }
        .overlayPreferenceValue(CoverageAnchors.self) { anchors in
            GeometryReader { geometry in
                if let slide = anchors.slide {
                    coverageLines(from: geometry[slide], to: anchors.cards.map { geometry[$0] })
                        .stroke(Theme.borderStrong, style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .frame(minHeight: 135)
        .accessibilityElement(children: .contain)
    }

    private var slideColumn: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Slide \(page)").eyebrow()
            Button(action: enlargeSlide) {
                SlideImage(sourceURL: sourceURL, pageIndex: slide.pageIndex,
                           width: Self.slideWidth, cornerRadius: 6, layoutRevision: layoutRevision, sourcePageCount: sourcePageCount)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.black.opacity(0.08)))
                    .shadow(color: .black.opacity(0.12), radius: 1.5, y: 1)
                    .overlay {
                        if uncovered {
                            RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.bad, lineWidth: 2).padding(-2)
                        }
                        if isEntrySlide {
                            RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.ai, lineWidth: 3).padding(-6)
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(width: Self.slideWidth)
            }
            .buttonStyle(.plain)
            .help("Enlarge slide \(page)")
            .alignmentGuide(.slideCenter) { $0[VerticalAlignment.center] }
            .anchorPreference(key: CoverageAnchors.self, value: .unitPoint(.trailing)) {
                CoverageAnchors(slide: $0)
            }
            .accessibilityLabel("Slide \(page), \(statusText ?? "\(cards.count) cards")")
            .accessibilityAddTraits(isEntrySlide ? .isSelected : [])
            if let statusText {
                Text(statusText)
                    .font(.system(size: 12, weight: uncovered ? .semibold : .regular))
                    .foregroundStyle(uncovered ? Theme.bad : Theme.faint)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var statusText: String? {
        guard uncovered else { return nil }
        if let skipReason { return "No cards · AI skipped it: “\(skipReason)”" }
        return "No cards"
    }

    private func coverageLines(from slide: CGPoint, to cards: [CGPoint]) -> Path {
        var path = Path()
        for card in cards {
            let width = card.x - slide.x
            path.move(to: CGPoint(x: slide.x + 4, y: slide.y))
            path.addCurve(to: CGPoint(x: card.x - 6, y: card.y),
                          control1: CGPoint(x: slide.x + width * 0.5, y: slide.y),
                          control2: CGPoint(x: slide.x + width * 0.45, y: card.y))
            path.move(to: CGPoint(x: card.x - 13, y: card.y - 5))
            path.addLine(to: CGPoint(x: card.x - 6, y: card.y))
            path.addLine(to: CGPoint(x: card.x - 13, y: card.y + 5))
        }
        return path
    }
}

private extension VerticalAlignment {
    /// The slide thumbnail's centre, so lines leave from the slide itself rather than its label.
    nonisolated enum SlideCenter: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
    }
    static let slideCenter = VerticalAlignment(SlideCenter.self)
}

// MARK: - Lines

/// Each row resolves its connectors against the actual thumbnail and card heights.
private nonisolated struct CoverageAnchors: PreferenceKey {
    var slide: Anchor<CGPoint>?
    var cards: [Anchor<CGPoint>] = []

    static var defaultValue: Self { Self() }

    static func reduce(value: inout Self, nextValue: () -> Self) {
        let next = nextValue()
        value.slide = value.slide ?? next.slide
        value.cards.append(contentsOf: next.cards)
    }
}

// MARK: - Card

private struct CoverageCard: View {
    let card: Card
    let number: Int
    let otherPages: [Int]
    let showsBack: Bool
    let preview: () -> Void

    private var isBad: Bool { card.verdict == .bad }

    var body: some View {
        Button(action: preview) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    VerdictDot(verdict: card.verdict)
                    Text("C\(number)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.faint)
                    Spacer(minLength: 0)
                    if !otherPages.isEmpty {
                        Text("also slide\(otherPages.count == 1 ? "" : "s") \(otherPages.map(String.init).joined(separator: ", "))")
                            .font(.system(size: 11)).foregroundStyle(Theme.faint)
                            .multilineTextAlignment(.trailing)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text(verbatim: card.front)
                    .font(.system(size: 13))
                    .strikethrough(isBad)
                    .foregroundStyle(isBad ? Theme.faint : Theme.ink)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                if showsBack {
                    Text(verbatim: card.back)
                        .font(.system(size: 12)).foregroundStyle(Theme.quiet)
                        .lineLimit(2)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.borderStrong))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Preview card \(number)")
        .accessibilityLabel("Card \(number), \(card.verdict.v2Title): \(card.front)")
        .accessibilityValue(showsBack ? card.back : "")
    }
}

private nonisolated struct CoverageCardPreview: Identifiable {
    let card: Card
    let number: Int
    var id: UUID { card.id }
}

private struct CoverageCardSheet: View {
    let preview: CoverageCardPreview

    var body: some View {
        LecturePreviewSheet(title: "Card \(preview.number)") {
            EmptyView()
        } content: {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let sample = preview.card.solve?.draft.sample.checkedContent {
                        SolveExerciseView(content: sample, mode: .browse)
                    } else {
                        Text("Front").eyebrow()
                        RenderedCardText(text: preview.card.front, size: 20, emphasized: true)
                        Rectangle().fill(Theme.border).frame(height: 1)
                        Text("Back").eyebrow()
                        RenderedCardText(text: preview.card.back, size: 17, emphasized: false, showsListBullets: true)
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: 900, alignment: .leading)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

/// Green Good, red Bad, hollow To review.
private struct VerdictDot: View {
    let verdict: CardVerdict
    var body: some View {
        Group {
            if verdict.isAwaitingReview {
                Circle().strokeBorder(Theme.faint, lineWidth: 1.5)
            } else {
                Circle().fill(verdict.v2Color)
            }
        }
        .frame(width: 7, height: 7)
    }
}
