import LecternCore
import PDFKit
import SwiftUI

struct PagePreview: Identifiable {
    let id = UUID()
    let title: String
    let pages: [Int]
    var ref: LectureRef?
    var url: URL?
    var data: Data?
    var skills: [TopicMap.Part] = []
    var question: Int?
    var supplementID: UUID?
}

struct TopicPageWindow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let item: PagePreview
    @State private var index = 0
    @State private var fullPDF = false

    var body: some View {
        let page = item.pages[index]
        PDFPreviewSheet(title: "\(item.title), page \(page)") {
            if !fullPDF {
                Button { index -= 1 } label: { Image(systemName: "chevron.left").frame(width: 10) }
                    .disabled(index == 0).accessibilityLabel("Previous page")
                Button { index += 1 } label: { Image(systemName: "chevron.right").frame(width: 10) }
                    .disabled(index == item.pages.count - 1).accessibilityLabel("Next page")
            }
            if let ref = item.ref {
                Button("Open in Prepare") {
                    dismiss()
                    Task { await app.openLectureSource(ref, page: page, cardID: nil) }
                }
            } else {
                Button(fullPDF ? (item.supplementID == nil ? "Back to question" : "Back to topic pages") : "Open PDF") { fullPDF.toggle() }
            }
        } content: {
            if !fullPDF {
                TopicPageButtons(pages: item.pages, index: $index)
            }
            MapPDFPage(page: page, fullPDF: fullPDF) {
                item.url.flatMap(PDFDocument.init(url:)) ?? item.data.flatMap(PDFDocument.init(data:))
            }.id(fullPDF)
                .frame(maxWidth: .infinity, maxHeight: .infinity).clipShape(RoundedRectangle(cornerRadius: Radius.m))
            if !fullPDF {
                VStack(alignment: .leading, spacing: 4) {
                    if let ref = item.ref {
                        Text("This page is used for").foregroundStyle(Theme.quiet)
                        ForEach(item.skills.filter { skill in
                            skill.sources.contains { $0.lectureID == ref.lectureID && $0.page == page }
                        }) { skill in Text(skill.title).fontWeight(.medium) }
                    } else if let fileID = item.supplementID {
                        Text("This page supports").foregroundStyle(Theme.quiet)
                        ForEach(item.skills.filter { skill in
                            skill.supportingPages.contains { $0.fileID == fileID && $0.page == page }
                        }) { skill in Text(skill.title).fontWeight(.medium) }
                    } else if let question = item.question {
                        Text("Asked in").foregroundStyle(Theme.quiet)
                        Text("Question \(question)").fontWeight(.medium)
                    }
                }.font(Theme.selectionLabel).lineSpacing(4)
            }
        }
    }
}

private struct PDFPreviewSheet<Controls: View, Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    @ViewBuilder let controls: Controls
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Text(title).font(Theme.heading(20)).lineLimit(1)
                Spacer()
                controls
                Button("Close") { dismiss() }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.cancelAction)
            }.buttonStyle(SecondaryButtonStyle())
            content
        }.padding(24).background(Theme.surface)
    }
}

struct TopicPageButtons: View {
    let pages: [Int]
    @Binding var index: Int

    struct PageButton: Identifiable {
        let id: Int
        let selected: Bool
        let select: () -> Void
        var label: String { String(id) }
    }

    var buttons: [PageButton] {
        pages.enumerated().map { i, page in
            PageButton(id: page, selected: index == i) { index = i }
        }
    }

    var body: some View {
        ChatChipFlow(horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(buttons) { button in
                let on = button.selected
                Button(action: button.select) {
                    Text(verbatim: button.label).monospacedDigit().fontWeight(on ? .semibold : .regular)
                }.buttonStyle(SecondaryButtonStyle(foreground: on ? Theme.canvas : Theme.ink,
                                                   stroke: on ? Theme.ink : Theme.borderStrong,
                                                   fill: on ? Theme.ink : Theme.surface))
                    .accessibilityLabel(Text(verbatim: button.label))
                    .accessibilityAddTraits(on ? .isSelected : [])
            }
        }.accessibilityElement(children: .contain)
            .accessibilityLabel("Pages used in this topic")
    }
}

struct MapPDFPage: NSViewRepresentable {
    let page: Int
    let fullPDF: Bool
    let loadDocument: () -> PDFDocument?

    func makeNSView(context: Context) -> PDFView { makePDFView() }

    func makePDFView() -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.backgroundColor = NSColor(Theme.inset)
        view.displayMode = fullPDF ? .singlePageContinuous : .singlePage
        view.document = loadDocument()
        if let target = view.document?.page(at: page - 1) { view.go(to: target) }
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if !fullPDF, let target = view.document?.page(at: page - 1), view.currentPage !== target { view.go(to: target) }
    }
}

struct PracticePDFWindow: View {
    @Environment(AppModel.self) private var app
    let controller: TopicController
    @State var selection: UUID

    private var files: [PracticeFile] { controller.workspace.files }
    var index: Int? { files.firstIndex { $0.id == selection } }

    func neighbor(_ offset: Int) -> UUID? {
        guard let index, files.indices.contains(index + offset) else { return nil }
        return files[index + offset].id
    }

    var body: some View {
        let file = index.map { files[$0] }
        PDFPreviewSheet(title: file?.name ?? "Practice material") {
            if let index {
                Text("\(index + 1) of \(files.count)").font(Theme.small).monospacedDigit()
                    .foregroundStyle(Theme.quiet).accessibilityLabel("Source \(index + 1) of \(files.count)")
                sourceButton(-1, symbol: "chevron.left", label: "Previous source", key: "←")
                sourceButton(1, symbol: "chevron.right", label: "Next source", key: "→")
            }
        } content: {
            if let file {
                PracticeDocument(store: app.store, moduleID: controller.moduleID, file: file)
                    .id(file.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.m))
            } else {
                Text("This practice material is no longer available.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 480, idealWidth: 820, maxWidth: .infinity,
               minHeight: 360, idealHeight: 680, maxHeight: .infinity)
        .background(KeyMonitor(allowsShortcutsInReadOnlyText: true) { event, editing in
            guard !editing, Key.modifiers(event).isEmpty,
                  event.keyCode == Key.left || event.keyCode == Key.right else { return false }
            // Consume both bounds too, so PDFKit never turns a page at the ends.
            if let id = neighbor(event.keyCode == Key.left ? -1 : 1) { selection = id }
            return true
        })
    }

    private func sourceButton(_ offset: Int, symbol: String, label: String, key: String) -> some View {
        Button {
            if let id = neighbor(offset) { selection = id }
        } label: { Image(systemName: symbol).frame(width: 10) }
            .disabled(neighbor(offset) == nil).accessibilityLabel(label).help("\(label) (\(key))")
    }
}

struct PracticeDocument: View {
    let store: LibraryStore
    let moduleID: UUID
    let file: PracticeFile
    @State private var document: PDFDocument?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let document {
                MapPDFPage(page: 1, fullPDF: true) { document }
            } else if failed {
                Text("The saved PDF could not be opened.").foregroundStyle(Theme.bad)
            } else {
                ProgressView("Opening PDF…")
            }
        }.task {
            do {
                document = try await load()
                failed = document == nil
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    func load() async throws -> PDFDocument? {
        let data = try await store.practicePDF(moduleID: moduleID, file: file)
        try Task.checkCancellation()
        guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.pageCount > 0 else { return nil }
        return pdf
    }
}
