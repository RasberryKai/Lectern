import PDFKit
import SwiftUI

/// Keep the thumbnail document on its actor. PDFView receives a separate document
/// so drawing and selection never race background thumbnail generation.
actor TopicPDF {
    private let bytes: Data
    private let thumbnails: PDFDocument

    init(data: Data) throws {
        guard let document = PDFDocument(data: data), !document.isLocked else {
            throw PDFThumbnailError.unreadableSource
        }
        bytes = data
        thumbnails = document
    }

    @concurrent nonisolated static func load(data: Data? = nil, url: URL? = nil) async throws -> TopicPDF {
        try Task.checkCancellation()
        if let data { return try TopicPDF(data: data) }
        guard let url else { throw PDFThumbnailError.invalidRequest }
        return try TopicPDF(data: Data(contentsOf: url))
    }

    func thumbnail(_ number: Int) throws -> PDFThumbnail {
        try Task.checkCancellation()
        guard number > 0, number <= thumbnails.pageCount, let page = thumbnails.page(at: number - 1) else {
            throw PDFThumbnailError.invalidRequest
        }
        let bounds = page.bounds(for: .cropBox)
        let scale = 360 / max(bounds.width, bounds.height)
        guard scale.isFinite, scale > 0 else { throw PDFThumbnailError.invalidRequest }
        let size = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
        return PDFThumbnail(image: page.thumbnail(of: size, for: .cropBox))
    }

    func document(page number: Int, full: Bool) throws -> sending PDFDocument {
        try Task.checkCancellation()
        guard let document = PDFDocument(data: bytes), number > 0, number <= document.pageCount,
              let page = document.page(at: number - 1) else { throw PDFThumbnailError.invalidRequest }
        if full { return document }
        // Prevent trackpad paging into unrelated pages while browsing a topic.
        let result = PDFDocument()
        guard let copy = page.copy() as? PDFPage else { throw PDFThumbnailError.unreadableSource }
        result.insert(copy, at: 0)
        return result
    }
}

struct TopicThumbnail: View {
    let pdf: TopicPDF?
    let page: TopicSource.Page
    let selected: Bool
    let select: () -> Void
    @State private var hovered = false
    @State private var image: NSImage?

    var body: some View {
        Button(action: select) {
            VStack(spacing: 4) {
                Group {
                    if let image {
                        Image(nsImage: image).resizable().scaledToFit()
                    } else {
                        Theme.inset.aspectRatio(1.5, contentMode: .fit)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Radius.s))
                .overlay {
                    RoundedRectangle(cornerRadius: Radius.s)
                        .strokeBorder(selected ? Theme.surface : hovered ? Theme.accentText : Theme.borderStrong,
                                      lineWidth: selected ? 2 : 1)
                        .padding(selected ? -2 : -1)
                    if selected {
                        RoundedRectangle(cornerRadius: Radius.s).strokeBorder(Theme.accentText, lineWidth: 2).padding(-4)
                    }
                }
                Text(page.label).font(Theme.selectionDetail).monospacedDigit().fontWeight(selected ? .semibold : .regular)
                    .foregroundStyle(selected || hovered ? Theme.accentText : Theme.quiet)
            }
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .accessibilityLabel(page.question == nil ? "Page \(page.number)" : page.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task(id: pdf.map(ObjectIdentifier.init), priority: .utility) {
            guard let pdf, let result = try? await pdf.thumbnail(page.number), !Task.isCancelled else { return }
            image = result.image
        }
    }
}

struct TopicPDFStage: View {
    let pdf: TopicPDF
    let page: Int
    let full: Bool
    @State private var document: PDFDocument?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let document {
                if full {
                    TopicPDFView(document: document, target: page)
                } else if let slide = document.page(at: 0) {
                    let bounds = slide.bounds(for: .cropBox)
                    let rotated = slide.rotation % 180 != 0
                    let size = rotated ? CGSize(width: bounds.height, height: bounds.width) : bounds.size
                    TopicPDFView(document: document, target: nil)
                        .aspectRatio(size, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: Radius.s))
                        .overlay(RoundedRectangle(cornerRadius: Radius.s).stroke(Theme.border))
                }
            } else if failed {
                Text("This page is unavailable.").foregroundStyle(Theme.quiet)
            }
        }
        .task {
            do {
                let loaded = try await pdf.document(page: page, full: full)
                try Task.checkCancellation()
                document = loaded
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

private struct TopicPDFView: NSViewRepresentable {
    let document: PDFDocument
    let target: Int?

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.backgroundColor = NSColor(Theme.inset)
        view.displayBox = .cropBox
        view.displayMode = target == nil ? .singlePage : .singlePageContinuous
        view.displaysPageBreaks = target != nil
        view.pageShadowsEnabled = target != nil
        view.autoScales = true
        view.document = document
        if let target, let page = document.page(at: target - 1) { view.go(to: page) }
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {}
}
