import LecternCore
import PDFKit
import SwiftUI

private nonisolated struct TopicOptionsAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct TopicMapScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let controller: TopicController
    let map: TopicMap
    @State private var selected: UUID?
    @State private var unmatched = false
    @State private var expanded: UUID?
    @State private var openQuestion: Int?
    @State private var hidden = false
    @State private var asking = false
    @State private var options = false
    @State private var screenWidth: CGFloat = 0
    @AppStorage("v2.topics.right") private var sidebarWidth = 360.0
    @State private var preview: PagePreview?

    private var files: [PracticeFile] { controller.workspace.files }
    private var focus: [TopicMap.Topic] { map.focus(files: files) }
    private var topics: [TopicMap.Topic] { map.topics.filter { !$0.hidden }.sorted { $0.pinned && !$1.pinned } }
    private var extra: [TopicMap.Evidence] { map.evidence.filter { $0.partID == nil && file($0)?.kind == .exam } }
    private var busy: Bool { controller.working || controller.generating }
    private func file(_ item: TopicMap.Evidence) -> PracticeFile? { files.first { $0.id == item.fileID } }

    var body: some View {
        // Worked out once per update. Large maps have hundreds of parts.
        let focus = focus, topics = topics, extra = extra
        let topic = topics.first { $0.id == selected } ?? focus.first ?? topics.first
        HStack(spacing: 0) {
            VStack(spacing: 16) {
                HStack(alignment: .bottom, spacing: 10) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Button { app.topicModuleID = nil } label: { Image(systemName: "chevron.left").frame(width: 8) }
                                .buttonStyle(SecondaryButtonStyle(size: .sm)).accessibilityLabel("Back to the module")
                            if let module = app.module(controller.moduleID) {
                                ModuleTile(look: module.look)
                                Text(module.name).eyebrow()
                            }
                        }
                        Text("Topic map").modifier(Theme.display)
                    }
                    Spacer()
                    Button { options.toggle() } label: {
                        Image(systemName: "ellipsis").frame(width: 10, height: ButtonSize.md.height)
                    }.buttonStyle(SecondaryButtonStyle())
                        .contentShape(Rectangle())
                        .accessibilityLabel("Topic map options")
                        .anchorPreference(key: TopicOptionsAnchor.self, value: .bounds) { $0 }
                    Button { asking.toggle() } label: {
                        HStack(spacing: 6) {
                            LogoMark().stroke(lineWidth: 1.1).frame(width: 14, height: 14).accessibilityHidden(true)
                            Text("Ask AI").fontWeight(asking ? .semibold : .medium)
                            ShortcutKey(text: "⌘⇧A")
                        }
                    }.buttonStyle(SecondaryButtonStyle(foreground: asking ? Theme.accentText : Theme.ink,
                                                       stroke: asking ? Theme.accentText.opacity(0.25) : Theme.borderStrong,
                                                       fill: asking ? Theme.goodWash : Theme.surface))
                        .accessibilityAddTraits(asking ? .isSelected : [])
                        .keyboardShortcut("a", modifiers: [.command, .shift])
                }
                if let error = controller.error { ErrorBanner(message: error) }
                HStack(alignment: .top, spacing: 20) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            if !focus.isEmpty { section("Focus next", items: focus, current: topic?.id) }
                            section("All topics", items: topics.filter { !focus.contains($0) }, current: topic?.id)
                            if !extra.isEmpty {
                                section("Asked, but not in your lectures", items: [], current: nil)
                                tocRow(Format.count(extra.count, "question"), current: unmatched) {
                                    unmatched = true
                                    expanded = nil
                                    openQuestion = nil
                                }
                            }
                        }.padding(1)
                    }.frame(width: 270)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            if controller.generating && !controller.reading.isEmpty {
                                InlineNotice(title: "Reading \(controller.reading)…", message: "You can keep working.") {}
                                    .padding(.bottom, 24)
                            } else if let notice = map.notice {
                                updateNotice(notice, topic: topic)
                            }
                            if unmatched && !extra.isEmpty {
                                Text("Asked, but not in your lectures").font(Theme.heading(26)).padding(.bottom, 20)
                                ForEach(extra.indices, id: \.self) { index in
                                    let item = extra[index]
                                    if let source = file(item), source.questions.indices.contains(item.question - 1) {
                                        let question = source.questions[item.question - 1]
                                        let open = openQuestion == index
                                        line(question.text, type: question.type, open: open) { openQuestion = open ? nil : index }
                                        if open {
                                            sources("Practice material") { practiceSource(source, question: item.question) }.padding(.bottom, 18)
                                        }
                                    }
                                }
                            } else if let topic {
                                Text(topic.title).font(Theme.heading(26)).padding(.bottom, 20)
                                ForEach(topic.parts.filter { hidden || !$0.hidden }.sorted { $0.pinned && !$1.pinned }) { part in
                                    partRow(part)
                                }
                                let count = topic.parts.filter(\.hidden).count
                                if count > 0 {
                                    Divider()
                                    Button(hidden ? "Hide again" : Format.count(count, "hidden part")) { hidden.toggle() }
                                        .buttonStyle(LinkButtonStyle(color: Theme.quiet)).padding(.vertical, 14)
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 40).padding(.vertical, 34)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity).panel(padding: 0)
                }
            }.padding(.horizontal, 44).padding(.vertical, 30)
            if asking {
                // Leaves the topic list and an open topic readable in the smallest window.
                let maximum = max(300, min(680, screenWidth - 740))
                let width = min(sidebarWidth, maximum)
                PaneDivider(side: .right, width: width, maximum: maximum, defaultWidth: 360) {
                    sidebarWidth = max(300, $0)
                } focusChanged: { _ in
                } collapse: { asking = false }
                TopicAskPanel(controller: controller, map: map).frame(width: width)
            }
        }
        .overlayPreferenceValue(TopicOptionsAnchor.self) { anchor in
            if options, let anchor {
                GeometryReader { proxy in
                    let button = proxy[anchor]
                    ZStack(alignment: .topTrailing) {
                        Color.clear.contentShape(Rectangle()).onTapGesture { options = false }
                        optionMenu
                            .padding(.top, button.maxY + 6)
                            .padding(.trailing, proxy.size.width - button.maxX)
                            .onExitCommand { options = false }
                    }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { screenWidth = $0 }
        .sheet(item: $preview) { item in
            VStack {
                HStack { Text(item.title).font(Theme.heading(18)); Spacer(); Button("Done") { preview = nil }.buttonStyle(SecondaryButtonStyle()) }
                MapPDFPage(item: item)
            }.padding(20).frame(width: 780, height: 680)
        }
    }

    private var optionMenu: some View {
        let count = app.lectureRows(in: controller.moduleID).filter { !$0.isArchived && $0.pageCount > 0 }.count
        let label = map.lectureCount == count ? "All \(Format.count(count, "lecture"))" : "\(map.lectureCount) of \(Format.count(count, "lecture"))"
        return VStack(spacing: 0) {
            option("Choose lectures…", "\(label) \(count == 1 ? "is" : "are") in this map.") {
                app.choosingTopicLectures = controller.moduleID
            }.disabled(count == 0)
            Rectangle().fill(Theme.border).frame(height: 1).padding(.horizontal, 10).padding(.vertical, 6)
            option("Delete topic map", "Then you can generate a new one.", color: Theme.bad) {
                controller.delete(app)
            }
        }.disabled(busy).opacity(busy ? 0.5 : 1)
            .padding(6).frame(width: 288).panel(padding: 0, stroke: Theme.borderStrong)
            .shadow(color: Theme.shadow.opacity(0.12), radius: 12, y: 8)
    }

    private func option(_ title: String, _ detail: String, color: Color = Theme.ink, action: @escaping () -> Void) -> some View {
        Button {
            options = false
            action()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.body.weight(.semibold)).foregroundStyle(color)
                Text(detail).font(Theme.selectionDetail).foregroundStyle(Theme.quiet).frame(minHeight: 17.5)
            }.frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 9).contentShape(Rectangle())
        }.buttonStyle(InsetRowStyle())
    }

    @ViewBuilder private func updateNotice(_ title: String, topic: TopicMap.Topic?) -> some View {
        let added = files.first { $0.id == map.changedFileID && $0.kind == .exam }
        let matches = map.evidence.filter { $0.fileID == added?.id }
        let affected = (topic?.parts ?? []).filter { part in matches.contains { $0.partID == part.id } }
        let message = map.removedTopicCount.map { "\(Format.count($0, "topic")) went with it." } ??
            (affected.isEmpty ? "" : "It asks \(Format.count(affected.count, "part")) of this topic.")
        VStack(alignment: .leading, spacing: 6) {
            InlineNotice(title: title, message: message, embedded: !affected.isEmpty) {
                if map.canUndo && map.changes.isEmpty {
                    Button("Undo") { controller.acknowledge(app, undo: true) }.buttonStyle(LinkButtonStyle(size: .sm)).disabled(busy)
                }
                Button("Got it") { controller.acknowledge(app, undo: false) }
                    .buttonStyle(SecondaryButtonStyle(foreground: Theme.accentText, stroke: .clear, size: .sm)).disabled(busy)
            }
            ForEach(affected) { part in
                Rectangle().fill(Theme.accentText.opacity(0.14)).frame(height: 1)
                Button {
                    expanded = part.id
                } label: {
                    HStack {
                        Text(part.title)
                        Spacer()
                        if let source = added, let evidence = matches.first(where: { $0.partID == part.id }),
                           let marks = source.questions[evidence.question - 1].marks {
                            Text("Asked for \(Format.count(marks, "mark"))").font(Theme.small)
                        }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).padding(.bottom, 2)
            }
        }.foregroundStyle(Theme.accentText)
            .panel(padding: affected.isEmpty ? 0 : 14, fill: Theme.goodWash, stroke: Theme.goodWash)
            .padding(.bottom, 24)
    }

    private func section(_ title: String, items: [TopicMap.Topic], current: UUID?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(Theme.small.weight(.semibold)).foregroundStyle(Theme.quiet).padding(.horizontal, 12).padding(.bottom, 4)
            ForEach(items) { item in
                tocRow(item.title, count: item.parts.filter { !$0.hidden }.count, current: !unmatched && item.id == current) {
                    selected = item.id
                    unmatched = false
                    hidden = false
                    expanded = nil
                }
            }
        }.padding(.bottom, items.isEmpty ? 0 : 14)
    }

    private func tocRow(_ title: String, count: Int? = nil, current: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title).font(Theme.body.weight(.semibold)).multilineTextAlignment(.leading)
                    .foregroundStyle(current ? Theme.ink : Theme.quiet)
                Spacer(minLength: 0)
                if let count { Text("\(count)").font(Theme.small).monospacedDigit().foregroundStyle(Theme.quiet) }
            }.padding(.horizontal, 12).padding(.vertical, 10)
                .background(current ? Theme.surface : .clear, in: RoundedRectangle(cornerRadius: Radius.m))
                .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(current ? Theme.borderStrong : .clear))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(current ? .isSelected : [])
    }

    private func line(_ title: String, type: String?, open: Bool, hidden: Bool = false, action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Divider()
            Button(action: action) {
                HStack(spacing: 16) {
                    Text(title).font(.system(size: 14, weight: open ? .semibold : .regular)).strikethrough(hidden)
                        .foregroundStyle(hidden ? Theme.faint : Theme.ink).multilineTextAlignment(.leading)
                    Spacer()
                    if let type { Text(type).font(Theme.small).foregroundStyle(Theme.quiet) }
                    Image(systemName: "chevron.right").font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.quiet).frame(width: 14)
                        .rotationEffect(.degrees(open ? 90 : 0)).animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: open)
                }.padding(.vertical, 14).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(open ? "Open" : "Closed")
        }
    }

    private func sources<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Theme.small.weight(.semibold)).foregroundStyle(Theme.quiet)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), alignment: .leading, spacing: 8, content: content)
        }
    }

    private func source(_ name: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                PDFTile()
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(Theme.body.bold()).lineLimit(1)
                    Text(detail).font(Theme.small).foregroundStyle(Theme.quiet)
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 10).padding(.vertical, 8)
                .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Theme.border))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func practiceSource(_ file: PracticeFile, question number: Int) -> some View {
        let question = file.questions[number - 1]
        let marks = question.marks.map { ", " + Format.count($0, "mark") } ?? ""
        return source(file.name, detail: "Question \(number)\(marks)") { show(file, page: question.page) }
    }

    @ViewBuilder private func partRow(_ part: TopicMap.Part) -> some View {
        let open = part.id == expanded
        let evidence = map.evidence.filter { $0.partID == part.id }
        let exam = evidence.first { file($0)?.kind == .exam }
        line(part.title, type: part.questionType ?? exam.flatMap { item in file(item)?.questions[item.question - 1].type },
             open: open, hidden: part.hidden) {
            expanded = open ? nil : part.id
        }
        if open {
            VStack(alignment: .leading, spacing: 14) {
                PartExplanation(controller: controller, part: part)
                if !part.sources.isEmpty {
                    sources("Lectures") {
                        ForEach(part.sources, id: \.self) { item in
                            if let row = app.lectureRows(in: controller.moduleID).first(where: { $0.id == item.lectureID }) {
                                source(row.name, detail: "Page \(item.page)") {
                                    let url = app.store.sourceURL(moduleID: controller.moduleID, lectureID: row.id)
                                    preview = PagePreview(title: row.name, page: item.page, url: url)
                                }
                            }
                        }
                    }
                }
                if !evidence.isEmpty {
                    sources("Practice material") {
                        ForEach(evidence.indices, id: \.self) { index in
                            if let source = file(evidence[index]) { practiceSource(source, question: evidence[index].question) }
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

/// Shows the text while it is being written. Its own view, so arriving text redraws only this part.
private struct PartExplanation: View {
    @Environment(AppModel.self) private var app
    let controller: TopicController
    let part: TopicMap.Part

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let detail = part.detail ?? controller.explaining[part.id].flatMap({ $0 }) {
                Text(detail.explanation).font(Theme.body).lineSpacing(5)
                if !detail.question.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Example").font(Theme.small).foregroundStyle(Theme.quiet)
                        Text(detail.question).font(Theme.body.bold())
                        if !detail.answer.isEmpty { Text(detail.answer).font(Theme.body) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 14).padding(.horizontal, 16)
                        .background(Theme.inset, in: RoundedRectangle(cornerRadius: Radius.m))
                }
            } else if let error = controller.explainErrors[part.id] {
                VStack(alignment: .leading, spacing: 6) {
                    Text(error).font(Theme.small).foregroundStyle(Theme.bad)
                    Button("Try again") { controller.explain(part, app: app) }.buttonStyle(LinkButtonStyle())
                }
            } else {
                Text("Reading…").foregroundStyle(Theme.quiet)
            }
        }.task(id: part.detail == nil) { controller.explain(part, app: app) }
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
