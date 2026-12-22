import LecternCore
import PDFKit
import SwiftUI

struct TopicMapScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let controller: TopicController
    let map: TopicMap
    @State private var selected: UUID?
    @State private var unmatched = false
    @State private var expanded: UUID?
    @State private var hidden = false
    @State private var asking = false
    @State private var preview: PagePreview?

    private var files: [PracticeFile] { controller.workspace.files }
    private var focus: [TopicMap.Topic] { map.focus(files: files) }
    private var topics: [TopicMap.Topic] { map.topics.filter { !$0.hidden }.sorted { $0.pinned && !$1.pinned } }
    private var topic: TopicMap.Topic? { topics.first { $0.id == selected } ?? focus.first ?? topics.first }
    private var extra: [TopicMap.Evidence] { map.evidence.filter { $0.partID == nil && file($0)?.kind == .exam } }
    private var busy: Bool { controller.working || controller.generating }
    private func file(_ item: TopicMap.Evidence) -> PracticeFile? { files.first { $0.id == item.fileID } }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 16) {
                HStack(alignment: .bottom, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Button { app.topicModuleID = nil } label: { Image(systemName: "arrow.left") }
                                .buttonStyle(SecondaryButtonStyle(size: .sm)).accessibilityLabel("Back to the module")
                            if let module = app.module(controller.moduleID) {
                                ModuleTile(look: module.look)
                                Text(module.name).font(Theme.body.weight(.semibold))
                            }
                        }
                        Text("Topic map").modifier(Theme.display)
                    }
                    Spacer()
                    Button { asking.toggle() } label: {
                        HStack { Text("Ask AI"); ShortcutKey(text: "⌘⇧A") }
                    }.buttonStyle(SecondaryButtonStyle(foreground: asking ? Theme.ai : Theme.ink, fill: asking ? Theme.aiWash : Theme.surface))
                        .keyboardShortcut("a", modifiers: [.command, .shift])
                }
                if let error = controller.error { ErrorBanner(message: error) }
                HStack(alignment: .top, spacing: 20) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            if !focus.isEmpty { section("Focus next", items: focus) }
                            section("All topics", items: topics.filter { !focus.contains($0) })
                            if !extra.isEmpty {
                                section("Asked, but not in your lectures", items: [])
                                Button(Format.count(extra.count, "question")) { unmatched = true; expanded = nil }
                                    .buttonStyle(QuietButtonStyle())
                            }
                        }.padding(1)
                    }.frame(width: 270)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            if let notice = map.notice, map.changes.isEmpty { updateNotice(notice) }
                            if unmatched && !extra.isEmpty {
                                Text("Asked, but not in your lectures").font(Theme.heading(26)).padding(.bottom, 20)
                                ForEach(extra.indices, id: \.self) { index in
                                    let item = extra[index]
                                    if let source = file(item), source.questions.indices.contains(item.question - 1) {
                                        let question = source.questions[item.question - 1]
                                        Divider()
                                        Button { show(source, page: question.page) } label: {
                                            HStack { Text(question.text); Spacer(); Tag(question.type, tone: .neutral, shape: .pill) }
                                        }.buttonStyle(.plain).padding(.vertical, 14)
                                    }
                                }
                            } else if let topic {
                                Text(topic.title).font(Theme.heading(26)).padding(.bottom, 20)
                                ForEach(topic.parts.filter { hidden || !$0.hidden }.sorted { $0.pinned && !$1.pinned }) { part in
                                    partRow(part)
                                }
                                let count = topic.parts.filter(\.hidden).count
                                if count > 0 {
                                    Button(hidden ? "Hide again" : Format.count(count, "hidden part")) { hidden.toggle() }
                                        .buttonStyle(LinkButtonStyle(color: Theme.quiet)).padding(.vertical, 14)
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 40).padding(.vertical, 34)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity).panel(padding: 0)
                }
            }.padding(.horizontal, 44).padding(.vertical, 30)
            if asking {
                Divider()
                TopicAskPanel(controller: controller, map: map).frame(width: 400).background(Theme.surface)
            }
        }
        .sheet(item: $preview) { item in
            VStack {
                HStack { Text(item.title).font(Theme.heading(18)); Spacer(); Button("Done") { preview = nil }.buttonStyle(SecondaryButtonStyle()) }
                MapPDFPage(item: item)
            }.padding(20).frame(width: 780, height: 680)
        }
    }

    private func updateNotice(_ title: String) -> some View {
        let added = files.first { $0.id == map.changedFileID && $0.kind == .exam }
        let matches = map.evidence.filter { $0.fileID == added?.id }
        let affected = topic?.parts.filter { part in matches.contains { $0.partID == part.id } } ?? []
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(title).font(Theme.body.bold())
                if !affected.isEmpty {
                    Text("It asks \(Format.count(affected.count, "part")) of this topic.").font(Theme.body)
                }
                Spacer()
                if map.canUndo {
                    Button("Undo") { controller.acknowledge(app, undo: true) }.buttonStyle(LinkButtonStyle())
                }
                Button("Got it") { controller.acknowledge(app, undo: false) }.buttonStyle(SecondaryButtonStyle(size: .sm))
            }
            ForEach(affected) { part in
                Divider()
                Button {
                    expanded = part.id
                    if part.detail == nil { explain(part) }
                } label: {
                    HStack {
                        Text(part.title)
                        Spacer()
                        if let source = added, let evidence = matches.first(where: { $0.partID == part.id }),
                           let marks = source.questions[evidence.question - 1].marks {
                            Text("Asked for \(Format.count(marks, "mark"))").font(Theme.small)
                        }
                    }.padding(.vertical, 6).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }.foregroundStyle(Theme.accentText).disabled(busy)
            .panel(padding: 14, fill: Theme.goodWash, stroke: Theme.goodWash).padding(.bottom, 24)
    }

    private func explain(_ part: TopicMap.Part) {
        controller.update(app) {
            try await app.runner.explainPart(part.id, in: controller.moduleID, backend: app.settings.backend, model: app.settings.selectedModel)
        }
    }

    private func section(_ title: String, items: [TopicMap.Topic]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(Theme.small.weight(.semibold)).foregroundStyle(Theme.quiet).padding(.horizontal, 12).padding(.bottom, 4)
            ForEach(items) { item in
                let current = !unmatched && item.id == topic?.id
                Button {
                    selected = item.id
                    unmatched = false
                    hidden = false
                    expanded = nil
                } label: {
                    HStack(spacing: 10) {
                        Text(item.title).font(Theme.body.weight(.semibold)).multilineTextAlignment(.leading)
                        Spacer()
                        Text("\(item.parts.filter { !$0.hidden }.count)").font(Theme.small).monospacedDigit()
                    }.foregroundStyle(current ? Theme.ink : Theme.quiet).padding(.horizontal, 12).padding(.vertical, 10)
                        .background(current ? Theme.surface : .clear, in: RoundedRectangle(cornerRadius: Radius.m))
                        .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(current ? Theme.borderStrong : .clear))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }.padding(.bottom, 14)
    }

    @ViewBuilder private func partRow(_ part: TopicMap.Part) -> some View {
        let open = part.id == expanded
        let evidence = map.evidence.filter { $0.partID == part.id }
        let exam = evidence.first { file($0)?.kind == .exam }
        Divider()
        Button {
            expanded = open ? nil : part.id
            if !open && part.detail == nil {
                explain(part)
            }
        } label: {
            HStack(spacing: 16) {
                Text(part.title).font(Theme.heading(14, weight: open ? .semibold : .regular)).strikethrough(part.hidden)
                    .foregroundStyle(part.hidden ? Theme.faint : Theme.ink)
                Spacer()
                if let type = part.questionType ?? exam.flatMap({ item in file(item)?.questions[item.question - 1].type }) {
                    Tag(type, tone: .neutral, shape: .pill)
                }
                Image(systemName: "chevron.right").foregroundStyle(Theme.quiet).frame(width: 14)
                    .rotationEffect(.degrees(open ? 90 : 0)).animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: open)
            }.padding(.vertical, 14).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(busy && !open && part.detail == nil)
        if open {
            VStack(alignment: .leading, spacing: 14) {
                if let detail = part.detail {
                    Text(detail.explanation).font(Theme.body).lineSpacing(5)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Example").font(Theme.small).foregroundStyle(Theme.quiet)
                        Text(detail.question).font(Theme.body.bold())
                        Text(detail.answer).font(Theme.body)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 14).padding(.horizontal, 16)
                        .background(Theme.inset, in: RoundedRectangle(cornerRadius: Radius.m))
                } else if busy { Text("Reading…").foregroundStyle(Theme.quiet) }
                if !part.sources.isEmpty {
                    Text("Lectures").font(Theme.small.bold()).foregroundStyle(Theme.quiet)
                    ForEach(part.sources, id: \.self) { source in
                        if let row = app.lectureRows(in: controller.moduleID).first(where: { $0.id == source.lectureID }) {
                            Button("PDF   \(row.name), page \(source.page)") {
                                let url = app.store.sourceURL(moduleID: controller.moduleID, lectureID: row.id)
                                preview = PagePreview(title: row.name, page: source.page, url: url)
                            }.buttonStyle(LinkButtonStyle(color: Theme.ink))
                        }
                    }
                }
                if !evidence.isEmpty {
                    Text("Practice material").font(Theme.small.bold()).foregroundStyle(Theme.quiet)
                    ForEach(evidence.indices, id: \.self) { index in
                        let item = evidence[index]
                        if let source = file(item) {
                            Button("PDF   \(source.name) · Question \(item.question)") {
                                show(source, page: source.questions[item.question - 1].page)
                            }.buttonStyle(LinkButtonStyle(color: Theme.ink))
                        }
                    }
                }
            }.padding(.bottom, 18)
        }
    }

    private func show(_ file: PracticeFile, page: Int) {
        Task {
            do {
                let bytes = try await app.store.practicePDF(moduleID: controller.moduleID, file: file)
                preview = PagePreview(title: file.name, page: page, data: bytes)
            } catch { controller.error = error.localizedDescription }
        }
    }
}

private struct PagePreview: Identifiable {
    let id = UUID()
    let title: String
    let page: Int
    var url: URL?
    var data: Data?
}

private struct MapPDFPage: NSViewRepresentable {
    let item: PagePreview
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePage
        view.document = item.url.flatMap(PDFDocument.init(url:)) ?? item.data.flatMap(PDFDocument.init(data:))
        if let page = view.document?.page(at: item.page - 1) { view.go(to: page) }
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {}
}
