import Foundation
import PDFKit

/// Fractions of the upright, displayed CropBox. Origin at its top left.
/// Part zero belongs to the stem. Parts 1...26 belong to A...Z.
struct FigureBox: Codable, Hashable, Sendable {
    let page, part: Int
    let x, y, width, height: Double

    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    var valid: Bool {
        [x,y,width,height].allSatisfy(\.isFinite) && x >= 0 && y >= 0 &&
        width >= 0.03 && height >= 0.025 && x + width <= 1 && y + height <= 1 &&
        width * height <= 0.8 && (0...26).contains(part)
    }

    func matches(_ original: Self) -> Bool {
        guard valid, original.valid, page == original.page, part == original.part else { return false }
        let common = rect.intersection(original.rect)
        return !common.isNull && common.width * common.height >= 0.6 * max(width * height, original.width * original.height)
    }

    // Render directly into a crop-sized opaque bitmap. No adjacent pixels or PDF
    // objects survive in the review thumbnail. Core Graphics handles page rotation.
    func image(in document: CGPDFDocument, limit: Int) -> CGImage? {
        guard valid, page > 0, page <= document.numberOfPages, let source = document.page(at: page),
              (1...1600).contains(limit), source.rotationAngle % 90 == 0 else { return nil }
        let box = source.getBoxRect(.cropBox).intersection(source.getBoxRect(.mediaBox))
        guard !box.isNull, !box.isInfinite, (1...100000).contains(box.width), (1...100000).contains(box.height) else { return nil }
        let swapped = source.rotationAngle % 180 != 0
        let w = swapped ? box.height : box.width, h = swapped ? box.width : box.height
        let scale = min(5, CGFloat(limit) / max(w * width, h * height))
        let pixels = (Int(w * width * scale), Int(h * height * scale))
        guard min(pixels.0, pixels.1) >= 16,
              let context = CGContext(data: nil, width: pixels.0, height: pixels.1, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: pixels.0, height: pixels.1))
        // getDrawingTransform may cap magnification at 1. Apply magnification
        // separately and ask CGPDF only for the crop origin and page rotation.
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -x * w, y: -(1 - y - height) * h)
        let pageRect = CGRect(x: 0, y: 0, width: w, height: h)
        context.concatenate(source.getDrawingTransform(.cropBox, rect: pageRect, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(source)
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var ink = 0
        for row in 0..<pixels.1 {
            for column in 0..<pixels.0 {
                let offset = row * context.bytesPerRow + column * 4
                if min(data[offset], data[offset + 1], data[offset + 2]) < 235 { ink += 1 }
                if ink >= 32 { return context.makeImage() }
            }
        }
        return nil
    }
}

package struct PracticeFigure: Codable, Hashable, Sendable {
    let fileID: UUID
    let digest, questionDigest: String
    let index: Int
    let anchor: String?
    let box: FigureBox
    // A corrected rectangle is locally checked, not a third visual review.
    let adjusted: Bool
    package var page: Int { box.page }
    package var shared: Bool { box.part == 0 }

    init(file: PracticeFile, index: Int, box: FigureBox, adjusted: Bool) {
        self.fileID = file.id
        self.digest = file.digest
        self.index = index
        questionDigest = PromptBuilder.hash(file.questions[index].text)
        anchor = box.part == 0 ? nil : file.layouts?[index]?.partStarts[box.part - 1]
        self.box = box
        self.adjusted = adjusted
    }

    func belongs(to file: PracticeFile, question: Int) -> Bool {
        guard file.kind == .exercises, file.id == fileID, file.digest == digest, file.questions.indices.contains(index),
              question == index, box.valid, page > 0, page <= file.pageCount,
              abs(page - file.questions[index].page) <= 1, questionDigest == PromptBuilder.hash(file.questions[index].text),
              let layout = file.layouts?[index], layout.figures?.contains(where: { box.matches($0) }) == true else { return false }
        return box.part == 0 || (layout.partStarts.indices.contains(box.part - 1) && layout.partStarts[box.part - 1] == anchor)
    }

    @concurrent package func render(store: LibraryStore, module: UUID, file: PracticeFile) async throws -> CGImage {
        guard belongs(to: file, question: index), file.review?.figures?[index]?.contains(self) == true else { throw LectureError.staleSnapshot }
        let bytes = try await store.practicePDF(moduleID: module, file: file)
        try Task.checkCancellation()
        guard let provider = CGDataProvider(data: bytes as CFData), let pdf = CGPDFDocument(provider),
              pdf.numberOfPages == file.pageCount, let image = box.image(in: pdf, limit: 1400) else { throw LectureError.staleSnapshot }
        return image
    }
}

extension PracticePilot {
    package func visuals(at position: Int, in file: PracticeFile, part: Int, multipart: Bool) -> (images: [PracticeFigure], pages: [Int]) {
        guard file.id == fileID, file.digest == digest, file.kind == .exercises, entries.indices.contains(position) else { return ([], []) }
        let entry = entries[position], i = entry.question - 1
        guard file.questions.indices.contains(i), PromptBuilder.hash(file.questions[i].text) == entry.questionDigest else { return ([], []) }
        let drafts = file.layouts?[i]?.figures ?? []
        let reviewed = file.review?.figures?[i] ?? []
        let images = reviewed.prefix(27).filter {
            $0.belongs(to: file, question: i) && ($0.box.part == 0 || (multipart && $0.box.part == part + 1))
        }
        var pages = Set<Int>()
        if file.layouts?[i]?.figures != nil && drafts.isEmpty { pages.insert(entry.page) }
        for draft in drafts where !multipart || draft.part == 0 || draft.part == part + 1 {
            guard draft.page > 0, draft.page <= file.pageCount, abs(draft.page - entry.page) <= 1 else {
                pages.insert(entry.page)
                continue
            }
            pages.insert(draft.page)
        }
        return (Array(images), pages.sorted())
    }
}
