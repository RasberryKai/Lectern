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
    let controller: TopicController
    let map: TopicMap
    @State private var attemptedMigration = false
    @State private var selected: UUID?
    @State private var unmatched = false
    @State private var openQuestion: Int?
    @State private var hidden = false
    @State private var asking = false
    @State private var options = false
    @State private var hoveredSource: String?
    @State private var screenHeight: CGFloat = 0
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
                    TopicIndex(topics: topics, groups: map.themes, focus: focus,
                               names: Dictionary(uniqueKeysWithValues: app.lectureRows(in: controller.moduleID).map { ($0.id, $0.name) }),
                               current: unmatched && !extra.isEmpty ? nil : topic?.id, extra: extra.count) { id in
                        selected = id
                        unmatched = id == nil
                        hidden = false
                        openQuestion = nil
                    }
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
                                topicPage(topic).id(topic.id)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 40).padding(.top, 34).padding(.bottom, 44)
                    }.id(unmatched ? nil : topic?.id).frame(maxWidth: .infinity, maxHeight: .infinity).panel(padding: 0)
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
        .task(id: map.needsThemeMigration && !busy) {
            if map.needsThemeMigration && !busy && !attemptedMigration {
                attemptedMigration = true
                controller.update(app) {
                    try await app.runner.sortLegacyMap(controller.moduleID, backend: app.settings.backend, model: app.settings.selectedModel)
                }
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
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { screenHeight = $0 }
        .sheet(item: $preview) { item in
            TopicPageWindow(item: item)
                .frame(width: screenWidth * 0.75, height: screenHeight * 0.82)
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
                HStack {
                    Text(part.title)
                    Spacer()
                    if let source = added, let evidence = matches.first(where: { $0.partID == part.id }),
                       let marks = source.questions[evidence.question - 1].marks {
                        Text("Asked for \(Format.count(marks, "mark"))").font(Theme.small)
                    }
                }.padding(.bottom, 2)
            }
        }.foregroundStyle(Theme.accentText)
            .panel(padding: affected.isEmpty ? 0 : 14, fill: Theme.goodWash, stroke: Theme.goodWash)
            .padding(.bottom, 24)
    }

    private func line(_ title: String, type: String?, open: Bool, action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Divider()
            Button(action: action) {
                HStack(spacing: 16) {
                    Text(title).font(.system(size: 14, weight: open ? .semibold : .regular))
                        .foregroundStyle(Theme.ink).multilineTextAlignment(.leading)
                    Spacer()
                    if let type { Text(type).font(Theme.small).foregroundStyle(Theme.quiet) }
                    Image(systemName: "chevron.right").font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.quiet).frame(width: 14)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }.padding(.vertical, 14).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(open ? "Open" : "Closed")
        }
    }

    private func sources<Content: View>(_ title: String, columns: Int = 2, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(Theme.topicSection)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), alignment: .leading, spacing: 8, content: content)
        }
    }

    private func source(_ name: String, detail: String, action: @escaping () -> Void) -> some View {
        let key = name + detail
        return Button(action: action) {
            HStack(spacing: 10) {
                PDFTile()
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(Theme.body.weight(.semibold)).lineLimit(1)
                    Text(detail).font(Theme.selectionDetail).foregroundStyle(Theme.quiet)
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 10).padding(.vertical, 8)
                .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(hoveredSource == key ? Theme.ink : Theme.border))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hoveredSource = $0 ? key : nil }
    }

    private func practiceSource(_ file: PracticeFile, question number: Int) -> some View {
        let question = file.questions[number - 1]
        let marks = question.marks.map { ", " + Format.count($0, "mark") } ?? ""
        let type = question.type.isEmpty ? "" : ": " + question.type
        return source(file.name, detail: "Question \(number)\(type)\(marks)") { show(file, number: number) }
    }

    private func topicPage(_ topic: TopicMap.Topic) -> some View {
        let narrow = asking || screenWidth < 1170
        let skills = topic.visibleSkills
        let ids = Set(skills.map(\.id))
        let questions = map.evidence.filter { $0.partID.map(ids.contains) == true }
        let lectures = topic.lectures
        let notes = Dictionary(grouping: skills.flatMap(\.supportingPages), by: \.fileID)
        let supplemental = files.filter { $0.kind == .other && notes[$0.id] != nil }
        let hasSources = !lectures.isEmpty || !questions.isEmpty || !supplemental.isEmpty
        let tiles = VStack(alignment: .leading, spacing: 20) {
            if !lectures.isEmpty {
                sources("Lectures", columns: narrow ? 2 : 1) {
                    ForEach(lectures, id: \.id) { lecture in
                        if let row = app.lectureRows(in: controller.moduleID).first(where: { $0.id == lecture.id }) {
                            let pages = lecture.pages
                            source(row.name, detail: pages.count == 1 ? "Page \(pages[0])" : "\(pages.count) pages") {
                                let ref = LectureRef(moduleID: controller.moduleID, lectureID: row.id)
                                let url = app.store.sourceURL(moduleID: controller.moduleID, lectureID: row.id)
                                preview = PagePreview(title: row.name, pages: pages, ref: ref, url: url, skills: skills)
                            }
                        }
                    }
                }
            }
            if !supplemental.isEmpty {
                sources("Other material", columns: narrow ? 2 : 1) {
                    ForEach(supplemental) { file in
                        let pages = Set(notes[file.id, default: []].map(\.page)).sorted()
                        source(file.name, detail: pages.count == 1 ? "Page \(pages[0])" : "\(pages.count) pages") {
                            Task {
                                do {
                                    let data = try await app.store.practicePDF(moduleID: controller.moduleID, file: file)
                                    preview = PagePreview(title: file.name, pages: pages, data: data, skills: skills,
                                                          supplementID: file.id)
                                } catch { controller.error = error.localizedDescription }
                            }
                        }
                    }
                }
            }
            if !questions.isEmpty {
                sources("Practice material", columns: narrow ? 2 : 1) {
                    ForEach(questions.indices, id: \.self) { i in
                        if let file = file(questions[i]), file.questions.indices.contains(questions[i].question - 1) {
                            practiceSource(file, question: questions[i].question)
                        }
                    }
                }
            }
        }
        return HStack(alignment: .top, spacing: 56) {
            VStack(alignment: .leading, spacing: 30) {
                if hasSources { TopicExplanation(controller: controller, topic: topic) }
                if narrow && hasSources { tiles }
                VStack(alignment: .leading, spacing: 0) {
                    Text("What you should be able to do").font(Theme.topicSection).padding(.bottom, 10)
                    ForEach(skills + (hidden ? topic.parts.filter(\.hidden) : [])) { skill in
                        Rectangle().fill(Theme.border).frame(height: 1)
                        Text(skill.title).font(Theme.topicBody).lineSpacing(5).strikethrough(skill.hidden)
                            .foregroundStyle(skill.hidden ? Theme.faint : Theme.ink).padding(.vertical, 11)
                    }
                    let count = topic.parts.filter(\.hidden).count
                    if count > 0 {
                        Button(hidden ? "Hide again" : Format.count(count, "hidden part")) { hidden.toggle() }
                            .buttonStyle(LinkButtonStyle(color: Theme.quiet)).padding(.vertical, 14)
                    }
                }.frame(maxWidth: 720, alignment: .leading)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if !narrow && hasSources { tiles.frame(width: 300) }
        }
    }

    private func show(_ file: PracticeFile, number: Int) {
        Task {
            do {
                let bytes = try await app.store.practicePDF(moduleID: controller.moduleID, file: file)
                preview = PagePreview(title: file.name, pages: [file.questions[number - 1].page], data: bytes, question: number)
            } catch { controller.error = error.localizedDescription }
        }
    }
}

/// Shows the text while it is being written. Its own view, so arriving text redraws only this topic.
private struct TopicExplanation: View {
    @Environment(AppModel.self) private var app
    let controller: TopicController
    let topic: TopicMap.Topic

    @Environment(\.accessibilityReduceMotion) private var still
    @State private var scan: ExplanationAttachment?
    @State private var fading = false

    var body: some View {
        let detail = topic.detail ?? controller.explaining[topic.id].flatMap { $0 }
        let attachment = controller.attachments[topic.id]
        let writing = topic.detail == nil
        VStack(alignment: .leading, spacing: 14) {
            if let error = controller.explainErrors[topic.id], detail == nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text(error).font(Theme.selectionDetail).foregroundStyle(Theme.bad)
                    Button("Try again") { controller.explain(topic, app: app) }.buttonStyle(LinkButtonStyle())
                }
            } else if let scan, detail == nil || !still {
                ExplanationScan(attachment: scan).id(scan.id).opacity(fading ? 0 : 1)
            } else if let detail {
                let paragraphs = detail.explanation.components(separatedBy: "\n\n")
                ForEach(Array(paragraphs.enumerated()), id: \.offset) { i, text in
                    ExplanationText(text: text, writing: writing && detail.question.isEmpty && i == paragraphs.count - 1)
                }
                if !detail.question.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Example").font(Theme.selectionDetail).foregroundStyle(Theme.quiet)
                        ExplanationText(text: detail.question, writing: writing && detail.answer.isEmpty, emphasized: true)
                        if !detail.answer.isEmpty { ExplanationText(text: detail.answer, writing: writing) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 16).padding(.horizontal, 18)
                        .background(Theme.inset, in: RoundedRectangle(cornerRadius: Radius.m))
                }
            } else {
                Color.clear.frame(height: 113)
            }
        }
        .frame(maxWidth: 720, alignment: .leading)
        .onChange(of: attachment?.id, initial: true) {
            if let attachment { scan = attachment; fading = false }
        }
        .task(id: detail != nil) {
            guard scan != nil, detail != nil else { return }
            if !still {
                withAnimation(.timingCurve(1.0 / 3, 0, 2.0 / 3, 1, duration: 0.2)) { fading = true }
                try? await Task.sleep(for: .milliseconds(200))
            }
            if !Task.isCancelled { scan = nil }
        }
        .onChange(of: controller.explainErrors[topic.id]) { scan = nil }
        .onDisappear { scan = nil }
        .task(id: topic.detail == nil) { controller.explain(topic, app: app) }
    }
}
