import LecternCore
import PDFKit
import SwiftUI

// The boards use smoothstep for all transitions except the linear beams and page arrival.
enum TopicMotion {
    static func clamp(_ t: Double) -> Double { min(1, max(0, t)) }

    static func smooth(_ t: Double) -> Double {
        let x = clamp(t)
        return x * x * (3 - 2 * x)
    }

    static func beam(_ fraction: Double, edge: Double) -> Double {
        clamp(min(fraction, 1 - fraction) / edge)
    }

    struct Slide {
        let index: Int
        let move: Double
        let sweep: Double

        init(_ elapsed: Double) {
            let slides = max(0, elapsed) / (3.8 / 3)
            index = Int(slides)
            let u = slides - Double(index)
            move = smooth((u - 0.74) / 0.26)
            sweep = clamp(u / 0.72)
        }
    }

    struct Sort {
        static let widths = [58.0, 42, 66, 50, 62, 38, 54, 46]
        static let themes = [(10.0, 7.0, 44.0), (18, 37, 44), (18, 14, 56), (18, 43, 50),
                             (18, 20, 48), (10, 30, 36), (18, 49, 40), (18, 49, 40)]
        static let order = [[0, 3, 1, 5, 2, 7, 4, 6], [4, 1, 6, 2, 0, 5, 3, 7],
                            [2, 6, 0, 7, 3, 1, 5, 4], Array(0...7)]
        let elapsed: Double
        let settled: Double

        init(elapsed: Double, sinceCompletion: Double, reduceMotion: Bool) {
            self.elapsed = reduceMotion ? 0 : elapsed
            settled = reduceMotion ? 1 : smooth(sinceCompletion / 0.6)
        }

        func line(_ i: Int) -> (x: Double, y: Double, width: Double, highlight: Double) {
            let step = Int(elapsed / 0.85)
            let swap = smooth((elapsed - Double(step) * 0.85) / 0.5)
            let a = Self.order[(step + 3) % 4][i], b = Self.order[step % 4][i]
            let y = 7 + 6 * (Double(a) + Double(b - a) * swap)
            let go = a == b || step % 4 == 3 ? 0 : sin(.pi * swap)
            let (x2, y2, w2) = Self.themes[i], width = Self.widths[i]
            return (10 + (x2 - 10) * settled + (i.isMultiple(of: 2) ? -5 : 5) * go * (1 - settled),
                    y + (y2 - y) * settled, width + (w2 - width) * settled, go * (1 - settled))
        }
    }

    struct Row {
        let start: Int
        let count: Int
        let beamX: Double
        let opacity: Double
        private let u: Double
        private let enter: Bool
        private let leave: Bool

        init(_ elapsed: Double, pages: Int, still: Bool) {
            let n = still ? 0 : Int(max(0, elapsed) / 3.2)
            u = max(0, elapsed) - Double(n) * 3.2
            start = n % ((pages + 5) / 6) * 6
            count = min(6, pages - start)
            let f = still ? 0 : clamp((u - 0.4) / 2.2)
            beamX = f * (Double(count) * 121.4 - 8.4)
            opacity = beam(f, edge: 0.04)
            leave = !still && pages > 6
            enter = leave || (!still && n == 0)
        }

        func page(_ column: Int) -> (x: Double, y: Double, opacity: Double, lit: Double) {
            let c = Double(column), x = c * 121.4
            let lit = opacity > 0 ? 1 - smooth((abs(beamX - x - 56.5) - 46) / 40) : 0
            let remaining = enter ? pow(1 - clamp((u - c * 0.025) / 0.35), 3) : 0
            let go = leave ? smooth((u - 2.85 - c * 0.02) / 0.22) : 0
            return (x + remaining * 14, -3 * lit - 6 * go, (1 - remaining) * (1 - go), lit)
        }
    }
}

struct TopicScan {
    let lecture: LectureRowSummary?
    var started: Date = .now
    let topics: Int
    var sorting: Date?
    var finished: Date?
}

private struct VisibleTimeline<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var visible = false
    @ViewBuilder let content: (Date, Bool) -> Content

    var body: some View {
        TimelineView(.animation(paused: still || !visible)) { context in
            content(context.date, still)
        }
        .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        .onDisappear { visible = false }
    }
}

private struct ScanSheet: View {
    var image: NSImage?
    var lit = 0.0

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.s, style: .circular)
        shape.fill(Theme.surface).overlay {
            if let image { Image(nsImage: image).resizable().scaledToFit().padding(1).clipShape(shape) }
        }.overlay(shape.strokeBorder(Theme.borderStrong.mix(with: Theme.ai, by: lit, in: .device)))
    }
}

private struct ScannedSlide: View {
    let url: URL
    let index: Int
    @State private var thumbnail: PDFThumbnail?

    var body: some View {
        ScanSheet(image: thumbnail?.image).frame(width: 96, height: 60)
            .task { thumbnail = try? await PDFThumbnailProvider.shared.thumbnail(sourceURL: url, pageIndex: index, width: 96) }
    }
}

struct TopicMapViewer: View {
    let scan: TopicScan
    let store: LibraryStore
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        if scan.finished == nil || !still {
            VisibleTimeline { now, still in
                let after = scan.finished.map { max(0, now.timeIntervalSince($0)) } ?? 0
                let fold = after - 0.6
                let sorting = scan.sorting.map { max(0, now.timeIntervalSince($0)) } ?? 0
                let into = still && scan.sorting != nil ? 1 : TopicMotion.smooth(sorting / 0.3)
                let elapsed = max(0, (scan.finished ?? now).timeIntervalSince(scan.sorting ?? now))
                let sort = TopicMotion.Sort(elapsed: elapsed, sinceCompletion: after, reduceMotion: still)
                ZStack(alignment: .topLeading) {
                    ScanSheet().frame(width: 96, height: 60).offset(x: 8, y: 8).opacity(0.45)
                    ScanSheet().frame(width: 96, height: 60).offset(x: 4, y: 4)
                    if into < 1, let lecture = scan.lecture {
                        slides(lecture, at: still ? 0 : (scan.sorting ?? now).timeIntervalSince(scan.started))
                            .opacity(1 - into)
                    }
                    if into > 0 {
                        lines(sort).opacity(into)
                    }
                }
                .frame(width: 108, height: 72, alignment: .topLeading)
                .padding(.vertical, 6)
                .frame(width: 132 * (1 - TopicMotion.smooth(fold / 0.3)), alignment: .leading)
                .clipped().opacity(1 - TopicMotion.smooth(fold / 0.2))
            }
            .accessibilityHidden(true)

        }
    }

    private func slides(_ lecture: LectureRowSummary, at elapsed: Double) -> some View {
        let slide = TopicMotion.Slide(elapsed)
        let url = store.sourceURL(moduleID: lecture.moduleID, lectureID: lecture.id)
        return ZStack(alignment: .topLeading) {
            ForEach(slide.index...slide.index + 1, id: \.self) { i in
                let current = i == slide.index
                let offset = 4 * (1 - slide.move)
                ScannedSlide(url: url, index: i % lecture.pageCount)
                    .offset(x: current ? -16 * slide.move : offset, y: current ? 0 : offset)
                    .opacity(current ? 1 - slide.move : min(1, slide.move * 2))
                    .zIndex(current ? 2 : 1)
            }
            if scan.sorting == nil {
                Capsule().fill(Theme.ai).frame(width: 2, height: 70)
                    .offset(x: slide.sweep * 94, y: -5)
                    .opacity(TopicMotion.beam(slide.sweep, edge: 0.06)).zIndex(3)
            }
        }.id(lecture.id)
    }

    private func lines(_ sort: TopicMotion.Sort) -> some View {
        ScanSheet().frame(width: 96, height: 60).overlay(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Theme.borderStrong).frame(width: 1, height: 11).offset(x: 12, y: 13).opacity(sort.settled)
                Rectangle().fill(Theme.borderStrong).frame(width: 1, height: 17).offset(x: 12, y: 36).opacity(sort.settled)
                ForEach(0..<8, id: \.self) { i in
                    let line = sort.line(i)
                    let heading = i == 0 || i == 5
                    Capsule().fill(Theme.faint.mix(with: heading ? Theme.ink : Theme.ai, by: heading ? sort.settled : line.highlight, in: .device))
                        .frame(width: line.width, height: 3).offset(x: line.x, y: line.y)
                }
            }.padding(1)
        }
    }
}

struct ExplanationAttachment: Identifiable {
    let id = UUID()
    let started = Date()
    let status: String
    let count: Int
    let previews: ExplanationPreviews

    init(pages: [TopicMap.Page], pdf: Data, names: [UUID: String]) {
        count = pages.count
        var seen = Set<UUID>()
        let sources = pages.compactMap { seen.insert($0.lectureID).inserted ? names[$0.lectureID] : nil }
        var list = sources.joined(separator: ", ")
        if sources.count > 1, let last = sources.last { list = sources.dropLast().joined(separator: ", ") + " and " + last }
        status = "Reading " + Format.count(count, "page") + (list.isEmpty ? "" : " from " + list)
        previews = ExplanationPreviews(pdf)
    }
}

/// Keep PDFKit confined to one actor and rasterize only the rows being shown.
actor ExplanationPreviews {
    private let data: Data
    private lazy var document = PDFDocument(data: data)
    private var cache = NSCache<NSNumber, NSImage>()

    init(_ data: Data) {
        self.data = data
        cache.countLimit = 18
    }

    func thumbnail(_ index: Int) -> PDFThumbnail? {
        guard !Task.isCancelled else { return nil }
        let key = NSNumber(value: index)
        if let image = cache.object(forKey: key) { return PDFThumbnail(image: image) }
        guard let page = document?.page(at: index),
              let image = try? PDFThumbnailProvider.render(page, maxPixels: 320) else { return nil }
        cache.setObject(image, forKey: key)
        return PDFThumbnail(image: image)
    }
}

private struct ScannedPage: View {
    let previews: ExplanationPreviews
    let index: Int
    let lit: Double
    @State private var thumbnail: PDFThumbnail?

    var body: some View {
        ScanSheet(image: thumbnail?.image, lit: lit).frame(width: 113, height: 71)
            .task { thumbnail = await previews.thumbnail(index) }
    }
}

struct ExplanationScan: View {
    let attachment: ExplanationAttachment

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(attachment.status).font(Theme.body.weight(.semibold)).frame(minHeight: 20)
            GeometryReader { proxy in
                let scale = min(1, proxy.size.width / 720)
                VisibleTimeline { now, still in
                    let row = TopicMotion.Row(now.timeIntervalSince(attachment.started), pages: attachment.count, still: still)
                    ZStack(alignment: .topLeading) {
                        ForEach(row.start..<row.start + row.count, id: \.self) { i in
                            let page = row.page(i - row.start)
                            ScannedPage(previews: attachment.previews, index: i, lit: page.lit)
                                .offset(x: page.x, y: 14 + page.y).opacity(page.opacity)
                        }
                        Capsule().fill(Theme.ai).frame(width: 2, height: 83)
                            .offset(x: row.beamX, y: 8).opacity(row.opacity)
                    }.scaleEffect(scale, anchor: .topLeading)
                }.accessibilityHidden(true)
            }.frame(height: 93)
        }
    }
}

struct ExplanationText: View {
    let text: String
    let writing: Bool
    var emphasized = false

    // A template attachment keeps the caret inline, including after a soft wrap.
    private static let caret: Image = {
        let image = NSImage(size: NSSize(width: 10, height: 14), flipped: false) { _ in
            NSBezierPath(roundedRect: NSRect(x: 3, y: 0, width: 7, height: 14), xRadius: 2, yRadius: 2).fill()
            return true
        }
        image.isTemplate = true
        return Image(nsImage: image)
    }()

    var body: some View {
        Group {
            if writing {
                VisibleTimeline { now, still in
                    let opacity = still ? 1 : 0.625 + 0.375 * cos(2 * .pi * now.timeIntervalSinceReferenceDate)
                    Text("\(text)\(Text(Self.caret).foregroundColor(Theme.ai.opacity(opacity)).baselineOffset(-2))")
                }.accessibilityLabel(text)
            } else {
                Text(text)
            }
        }.font(emphasized ? Theme.topicBody.weight(.semibold) : Theme.topicBody).lineSpacing(6)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ExplanationMath: View {
    let text: String
    let stream: TopicMathStream
    let emphasized: Bool
    @Environment(\.self) private var environment
    @State private var height: CGFloat = 0

    var body: some View {
        let size = Theme.topicBody.resolve(in: environment.fontResolutionContext).pointSize
        ZStack(alignment: .topLeading) {
            // Reserve the wrapped source's height until WebKit measures the full field.
            if height == 0 {
                ExplanationText(text: stream.placeholder, writing: stream.caret, emphasized: emphasized)
            }
            MathPreviewWebView(previewText: "", emphasisRuns: [],
                               appearance: .init(size: size, emphasized: emphasized,
                                                 ink: Theme.ink.resolve(in: environment), lineHeight: size + 9),
                               contentHeight: $height, topic: stream)
                .frame(height: max(1, height))
                .opacity(height == 0 ? 0 : 1)
                .accessibilityLabel(text)
        }
    }
}
