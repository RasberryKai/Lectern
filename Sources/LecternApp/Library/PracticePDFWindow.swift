import LecternCore
import PDFKit
import SwiftUI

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
