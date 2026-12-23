import LecternCore
import PDFKit
import SwiftUI

struct TopicPageWindow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var item: PagePreview
    @Binding var memory: [UUID: Int]
    @State private var fullPDF = false
    @State private var hoveredSource: UUID?
    @State private var hoveredQuestion: String?
    @State private var sourceHeight: CGFloat = 0
    @State private var loadedPDF: (id: UUID, pdf: TopicPDF)?
    private var pdf: TopicPDF? { loadedPDF?.id == source.id ? loadedPDF?.pdf : nil }
    @State private var failure: String?

    init(item: PagePreview, memory: Binding<[UUID: Int]>) {
        _item = State(initialValue: item)
        _memory = memory
    }

    private var source: TopicSource { item.source }
    private var page: TopicSource.Page { item.page }
    private var title: String {
        source.name + ", " + (page.question == nil ? "page \(page.number)" : page.label.lowercased())
    }

    var body: some View {
        HStack(spacing: 0) {
            if !fullPDF { rail.frame(width: 280) }
            VStack(spacing: 16) {
                header
                stage
                if !fullPDF && page.question == nil { details.id(item.position) }
            }
            .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 24)
        }
        .foregroundStyle(Theme.ink).background(Theme.surface)
        .transaction { $0.animation = nil }
        .background(KeyMonitor(allowsShortcutsInReadOnlyText: true) { event, editing in
            guard Key.modifiers(event).isEmpty else { return false }
            if event.keyCode == Key.escape { dismiss(); return true }
            guard !editing && !fullPDF else { return false }
            switch event.keyCode {
            case Key.left: item.step(-1)
            case Key.right: item.step(1)
            case Key.up: item.jump(item.sourceIndex - 1, memory: memory)
            case Key.down: item.jump(item.sourceIndex + 1, memory: memory)
            default: return false
            }
            return true
        })
        .onChange(of: item.position, initial: true) {
            memory[source.id] = item.pageIndex
            hoveredQuestion = nil
        }
        .task(id: source.id) {
            let current = source
            loadedPDF = nil
            failure = nil
            do {
                let loaded: TopicPDF
                if let file = current.file {
                    let bytes = try await app.store.practicePDF(moduleID: item.moduleID, file: file)
                    loaded = try await TopicPDF.load(data: bytes)
                } else {
                    let url = app.store.sourceURL(moduleID: item.moduleID, lectureID: current.id)
                    loaded = try await TopicPDF.load(url: url)
                }
                try Task.checkCancellation()
                loadedPDF = (current.id, loaded)
            } catch {
                if !Task.isCancelled { failure = "The PDF for “\(current.name)” could not be opened." }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(title).font(Theme.heading(20)).lineLimit(1).help(title)
            if !fullPDF {
                if !page.metadata.isEmpty { Text(page.metadata).font(Theme.selectionLabel) }
                Text("\(item.position) of \(item.total)").monospacedDigit().foregroundStyle(Theme.quiet)
                    .font(Theme.selectionLabel).fixedSize()
            }
            Spacer(minLength: 0)
            if !fullPDF {
                Button { item.step(-1) } label: { Image(systemName: "chevron.left").frame(width: 10) }
                    .disabled(item.position == 1).accessibilityLabel("Previous page")
                Button { item.step(1) } label: { Image(systemName: "chevron.right").frame(width: 10) }
                    .disabled(item.position == item.total).accessibilityLabel("Next page")
            }
            if source.group == .lectures {
                Button("Open in Prepare") {
                    let ref = LectureRef(moduleID: item.moduleID, lectureID: source.id)
                    let number = page.number
                    dismiss()
                    Task { await app.openLectureSource(ref, page: number, cardID: nil) }
                }.disabled(pdf == nil)
            } else {
                Button(fullPDF ? (page.question == nil ? "Back to topic pages" : "Back to question") : "Open PDF") {
                    fullPDF.toggle()
                }.disabled(pdf == nil)
            }
            Button("Close") { dismiss() }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.cancelAction)
        }.buttonStyle(SecondaryButtonStyle())
    }

    private var stage: some View {
        ZStack {
            if let pdf {
                TopicPDFStage(pdf: pdf, page: page.number, full: fullPDF)
                    .id(item.position).id(fullPDF).accessibilityLabel(title)
            } else if let failure {
                Text(failure).foregroundStyle(Theme.quiet)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(fullPDF ? 0 : 20)
        .background(Theme.inset, in: RoundedRectangle(cornerRadius: Radius.m))
        .clipShape(RoundedRectangle(cornerRadius: Radius.m))
    }

    private var rail: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(TopicSource.Group.allCases, id: \.self) { group in
                                let indices = item.sources.indices.filter { item.sources[$0].group == group }
                                if !indices.isEmpty {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(group.rawValue).font(Theme.selectionDetail).foregroundStyle(Theme.quiet)
                                            .padding(.horizontal, 10).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
                                        ForEach(indices, id: \.self) { i in sourceRow(i).id(i) }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 12).padding(.top, 18).padding(.bottom, 14)
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { sourceHeight = $0 }
                    }
                    .onChange(of: item.sourceIndex, initial: true) { reader.scrollTo(item.sourceIndex) }
                    .onChange(of: sourceHeight) { reader.scrollTo(item.sourceIndex) }
                }
                .frame(height: min(sourceHeight > 0 ? sourceHeight : geo.size.height, geo.size.height * 0.55))
                Rectangle().fill(Theme.border).frame(height: 1)
                thumbnails.id(source.id)
                Rectangle().fill(Theme.border).frame(height: 1)
                HStack(spacing: 16) {
                    HStack(spacing: 4) { ShortcutKey(text: "←"); ShortcutKey(text: "→"); Text("Page") }
                    HStack(spacing: 4) { ShortcutKey(text: "↑"); ShortcutKey(text: "↓"); Text("Source") }
                }.font(Theme.selectionDetail).foregroundStyle(Theme.quiet)
                    .padding(.horizontal, 18).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Theme.sidebar).overlay(alignment: .trailing) { Rectangle().fill(Theme.border).frame(width: 1) }
        .accessibilityElement(children: .contain).accessibilityLabel("Sources of this topic")
    }

    private func sourceRow(_ index: Int) -> some View {
        let row = item.sources[index]
        let active = index == item.sourceIndex
        let hover = hoveredSource == row.id
        return Button { item.jump(index, memory: memory) } label: {
            HStack(spacing: 8) {
                Text(row.name).font(active ? Theme.topicGroup : Theme.topicRow)
                    .foregroundStyle(hover ? Theme.accentText : active ? Theme.ink : Theme.quiet)
                Spacer(minLength: 0)
                Text(row.count).font(Theme.selectionDetail).monospacedDigit().foregroundStyle(Theme.quiet)
            }
            .multilineTextAlignment(.leading).padding(.horizontal, 10).padding(.vertical, 6)
            .frame(minHeight: 34).contentShape(Rectangle())
            .background(active ? Theme.surface : hover ? Theme.inset : .clear, in: RoundedRectangle(cornerRadius: Radius.m))
            .overlay(RoundedRectangle(cornerRadius: Radius.m).stroke(active ? Theme.borderStrong : .clear))
        }.buttonStyle(.plain).onHover { hoveredSource = $0 ? row.id : nil }
            .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var thumbnails: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 2), spacing: 12) {
                    ForEach(source.pages.indices, id: \.self) { i in
                        TopicThumbnail(pdf: pdf, page: source.pages[i], selected: item.pageIndex == i) {
                            item.pageIndex = i
                        }.id(i)
                    }
                }.padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 24)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { _ in
                        // Async thumbnails can replace a landscape placeholder with a tall page.
                        reader.scrollTo(item.pageIndex)
                    }
            }.onChange(of: item.pageIndex, initial: true) { reader.scrollTo(item.pageIndex) }
        }
    }

    private var details: some View {
        let links = item.links
        return ScrollView {
            HStack(alignment: .top, spacing: 36) {
                if let sentence = page.sentence {
                    column("On this page") { Text(sentence) }
                }
                column("Used for") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(page.skills) { Text($0.title) }
                    }
                }
                if !links.isEmpty {
                    column("Practise it") {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(links, id: \.source) { link in
                                let file = item.sources[link.source]
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(file.name).font(Theme.body).foregroundStyle(Theme.quiet)
                                    ChatChipFlow(horizontalSpacing: 6, verticalSpacing: 6) {
                                        ForEach(link.pages, id: \.self) { i in
                                            let key = "\(link.source)-\(i)"
                                            let hover = hoveredQuestion == key
                                            Button(file.pages[i].label) {
                                                item.sourceIndex = link.source
                                                item.pageIndex = i
                                            }.buttonStyle(SecondaryButtonStyle(foreground: hover ? Theme.accentText : Theme.ink,
                                                stroke: hover ? Theme.accentText : Theme.borderStrong, size: .compact))
                                                .onHover { hoveredQuestion = $0 ? key : nil }
                                        }
                                    }
                                }
                            }
                        }
                    }.frame(width: 250)
                }
            }
        }.frame(height: 200)
    }

    private func column<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Theme.topicSection).accessibilityAddTraits(.isHeader)
            content().font(Theme.topicBody).lineSpacing(5)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
