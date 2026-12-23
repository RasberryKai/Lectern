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
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Text("\(item.title), page \(page)").font(Theme.heading(20)).lineLimit(1)
                Spacer()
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
                Button("Close") { dismiss() }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.cancelAction)
            }.buttonStyle(SecondaryButtonStyle())
            if !fullPDF {
                TopicPageButtons(pages: item.pages, index: $index)
            }
            MapPDFPage(item: item, page: page, fullPDF: fullPDF).id(fullPDF)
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

private struct MapPDFPage: NSViewRepresentable {
    let item: PagePreview
    let page: Int
    let fullPDF: Bool

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.backgroundColor = NSColor(Theme.inset)
        view.displayMode = fullPDF ? .singlePageContinuous : .singlePage
        view.document = item.url.flatMap(PDFDocument.init(url:)) ?? item.data.flatMap(PDFDocument.init(data:))
        if let target = view.document?.page(at: page - 1) { view.go(to: target) }
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if !fullPDF, let target = view.document?.page(at: page - 1), view.currentPage !== target { view.go(to: target) }
    }
}
