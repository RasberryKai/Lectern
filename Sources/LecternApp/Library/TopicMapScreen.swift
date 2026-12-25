import LecternCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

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
    @State private var rememberedPages: [UUID: Int] = [:]
    @State private var preview: PagePreview?

    private var files: [PracticeFile] { controller.workspace.files }
    @State private var openTheme: UUID?
    @State private var session: PracticeSession?
    @State private var pilotError: String?
    @State private var opening = false
    @State private var preparation: Task<Void, Never>?
    @State private var activeVariant: UUID?
    @State private var activeSheets: [PracticePilot] = []

    private var practiceTargets: [PracticeCatalog.Target] {
        guard let module = app.module(controller.moduleID) else { return [] }
        return controller.catalog.targets(in: .module, workspace: controller.workspace, module: module)
    }

    private var practiceAction: ((PracticeScope) -> Void)? {
        guard !opening, !busy, !app.isArchived(controller.moduleID) else { return nil }
        return { scope in practiceLinked(scope) }
    }

    private var start: ((PracticeScope) -> Void)? {
        guard QAFixture.isQA, !app.isArchived(controller.moduleID) else { return nil }
        return { scope in
            session = PracticeSession.fixture(scope: scope, workspace: controller.workspace)
        }
    }
    private var topics: [TopicMap.Topic] { map.topics.filter { !$0.hidden }.sorted { $0.pinned && !$1.pinned } }
    private var extra: [TopicMap.Evidence] { map.evidence.filter { $0.partID == nil && file($0)?.kind == .exam } }
    private var busy: Bool { controller.working || controller.generating }
    private func file(_ item: TopicMap.Evidence) -> PracticeFile? { files.first { $0.id == item.fileID } }

    var body: some View {
        if let session {
            PracticeScreen(session: session, controller: controller, present: { next in
                if self.session?.id == session.id { self.session = next }
            }, restart: session.round != nil || session.variant != nil || session.isModule || !session.sheets.isEmpty
                ? { practiceLinked($0, extra: true) } : start) {
                preparation?.cancel()
                self.session = nil
            }.id(session.id)
        } else {
            mapBody
        }
    }

    @ViewBuilder private var mapBody: some View {
        let progress = PracticeProgress(workspace: controller.workspace, linked: controller.catalog)
        // Worked out once per update. Large maps have hundreds of parts.
        let topics = topics, extra = extra
        let topic = topics.first { $0.id == selected } ?? topics.first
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
                if opening, let fileID = controller.formatting, let file = files.first(where: { $0.id == fileID }) {
                    HStack(spacing: 12) {
                        ProgressView().controlSize(.small)
                        Text("\(controller.checkLabel) · \(file.name)").font(Theme.body).lineLimit(1)
                        Button("Use indexed text") { controller.stopPractice() }.buttonStyle(SecondaryButtonStyle())
                    }
                }
                if let error = controller.error { ErrorBanner(message: error) }
                HStack(alignment: .top, spacing: 20) {
                    TopicIndex(topics: topics, groups: map.themes, progress: progress,
                               targets: practiceTargets, practice: practiceAction, practiceController: app.isArchived(controller.moduleID) ? nil : controller,
                               names: Dictionary(uniqueKeysWithValues: app.lectureRows(in: controller.moduleID).map { ($0.id, $0.name) }),
                               current: unmatched && !extra.isEmpty ? nil : topic?.id, extra: extra.count, open: $openTheme) { id in
                        rememberedPages = [:]
                        preparation?.cancel()
                        if opening { controller.stopPractice() }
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
                                ViewThatFits(in: .horizontal) {
                                    HStack(alignment: .top, spacing: 16) {
                                        Text(topic.title).font(Theme.heading(26))
                                            .frame(minWidth: 200, idealWidth: 240, maxWidth: .infinity, alignment: .leading)
                                        controls(topic.id, progress).fixedSize()
                                    }
                                    VStack(alignment: .leading, spacing: 12) {
                                        Text(topic.title).font(Theme.heading(26))
                                        controls(topic.id, progress)
                                    }
                                }.padding(.bottom, 20)
                                topicPage(topic, progress: progress).id(topic.id)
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
                TopicAskPanel(controller: controller, map: map, topicID: unmatched && !extra.isEmpty ? nil : topic?.id).frame(width: width)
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
        .onChange(of: topic?.id) { rememberedPages = [:] }
        .onDisappear {
            preparation?.cancel()
            if opening { controller.stopPractice() }
        }
        .alert("Practice pilot", isPresented: Binding(get: { pilotError != nil }, set: { if !$0 { pilotError = nil } })) {
            Button("OK") { pilotError = nil }
        } message: { Text(pilotError ?? "") }
        .sheet(item: $preview) { item in
            TopicPageWindow(item: item, memory: $rememberedPages)
                .frame(width: screenWidth * 0.94, height: screenHeight * 0.90)
        }
    }

    @ViewBuilder private func controls(_ id: UUID, _ progress: PracticeProgress) -> some View {
        let linked = Set(controller.catalog.sheets(for: .topic(id)).map(\.fileID))
        let eligible = files.filter { $0.kind == .exercises && linked.contains($0.id) }
        let hasSlides = practiceTargets.contains { $0.topic == id && $0.hasSlides }
        if (!eligible.isEmpty || hasSlides) && !app.isArchived(controller.moduleID) {
            let mastery = HStack(spacing: 12) {
                if let level = progress.levels[id] {
                    PracticeRing(level: level)
                    Text(level.label)
                    if let rating = progress.ratings[id] {
                        Text(rating, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                            .help("Average fill of visible skill circles. A skill becomes Solid after two good sessions. Assisted work doesn’t change the level.")
                    }
                }
            }
            let actions = HStack(spacing: 12) {
                Button("Practice topic") { practiceLinked(.topic(id)) }
                    .buttonStyle(PrimaryButtonStyle()).disabled(opening || busy)
                if eligible.isEmpty {
                    Text("AI · cited slides").font(Theme.selectionDetail)
                } else {
                    Menu {
                        Button("Open local answer key…") { choosePilot(id) }
                        Menu("Save pilot template") {
                            ForEach(eligible) { file in
                                Button(file.name) { saveTemplate(id, file: file) }
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel("Local answer key").help("Local answer key").disabled(opening || busy)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { mastery; actions }.fixedSize()
                VStack(alignment: .leading, spacing: 12) { mastery; actions }
            }.font(Theme.selectionLabel).foregroundStyle(Theme.quiet)
        } else if let level = progress.levels[id], QAFixture.isQA {
            HStack(spacing: 16) {
                HStack(spacing: 7) { PracticeRing(level: level); Text(level.label) }
                Text(Format.count(progress.summary([id]).taskIDs.count, "task"))
                Button("Practice topic") { start?(.topic(id)) }
                    .buttonStyle(PrimaryButtonStyle()).disabled(start == nil)
            }.font(Theme.selectionLabel).foregroundStyle(Theme.quiet).fixedSize()
        } else if !app.isArchived(controller.moduleID) {
            Text("Link lecture slides or an Exercises PDF and update the topic map to practice.")
                .font(Theme.selectionDetail).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func practiceLinked(_ scope: PracticeScope, extra: Bool = false) {
        guard !opening, !app.isArchived(controller.moduleID) else { return }
        opening = true
        preparation = Task {
            defer { opening = false; preparation = nil }
            // Module worksheets already have projections or an indexed-text fallback.
            if scope != .module { await controller.preparePractice(scope, app: app) }
            guard !Task.isCancelled else { return }
            do {
                guard let next = try await PracticeSession.openLinked(scope, store: app.store, controller: controller, supplied: activeSheets,
                                                                     topicModule: app.module(controller.moduleID), extra: extra) else {
                    guard !Task.isCancelled else { return }
                    session = nil
                    pilotError = "No usable lecture slides or linked exercises. Update the topic map and retry."
                    return
                }
                guard !Task.isCancelled else { return }
                session = next
            } catch {
                guard !Task.isCancelled else { return }
                session = nil
                pilotError = "Could not open practice. Check the linked sources and reopen the topic map."
            }
        }
    }

    private func saveTemplate(_ id: UUID, file: PracticeFile) {
        guard let pilot = PracticePilot.template(topicID: id, file: file, workspace: controller.workspace) else {
            pilotError = "Choose a sheet with indexed questions linked to this topic."
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Practice pilot.json"
        panel.message = "Keep this template private. Add verified answers locally or leave it unchanged for self-review."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(pilot).write(to: url, options: .atomic)
        } catch { pilotError = "Could not save this template." }
    }

    private func choosePilot(_ id: UUID) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = "Choose the local pilot for this topic. Only open keys you have verified."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        opening = true
        Task {
            defer { opening = false }
            do {
                let data = try Data(contentsOf: url)
                session = try await PracticeSession.openSheet(data, topicID: id,
                                                               store: app.store, controller: controller)
                activeSheets.removeAll { $0.topicID == id && $0.fileID == session?.sheets.first?.fileID }
                activeSheets += session?.sheets ?? []
            } catch {
                pilotError = "Check that the template and answer key match this topic and exercise revision. Save a new template if the source changed."
            }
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

    @ViewBuilder private func practiceSource(_ file: PracticeFile, question number: Int) -> some View {
        if let single = TopicSource.practice(file, numbers: [number]) {
            source(single.name, detail: single.tileDetail) {
                preview = PagePreview(moduleID: controller.moduleID, sources: [single], sourceIndex: 0)
            }
        }
    }

    private func topicPage(_ topic: TopicMap.Topic, progress: PracticeProgress) -> some View {
        let narrow = asking || screenWidth < 1170
        let skills = topic.visibleSkills
        let list = TopicSource.list(topic: topic, lectures: app.lectureRows(in: controller.moduleID),
                                    files: files, evidence: map.evidence)
        let hasSources = !list.isEmpty
        let tiles = VStack(alignment: .leading, spacing: 20) {
            ForEach(TopicSource.Group.allCases, id: \.self) { group in
                let indices = list.indices.filter { list[$0].group == group }
                if !indices.isEmpty {
                    sources(group.rawValue, columns: narrow ? 2 : 1) {
                        ForEach(indices, id: \.self) { index in
                            source(list[index].name, detail: list[index].tileDetail) {
                                preview = PagePreview(moduleID: controller.moduleID, sources: list, sourceIndex: index)
                            }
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
                        HStack(spacing: 10) {
                            if !skill.hidden { SkillMasteryRing(progress: progress, skillID: skill.id) }
                            Text(skill.title).font(Theme.topicBody).lineSpacing(5).strikethrough(skill.hidden)
                                .foregroundStyle(skill.hidden ? Theme.faint : Theme.ink)
                        }.accessibilityElement(children: .combine).padding(.vertical, 11)
                        if controller.catalog.hasWorksheet(skill.id), let module = app.module(controller.moduleID),
                           let scope = VariantScope(module: module, workspace: controller.workspace, catalog: controller.catalog,
                                                    topicID: topic.id, skillID: skill.id) {
                            PracticeVariantAction(controller: controller, scope: scope, busy: opening || busy,
                                                  active: $activeVariant) { next in
                                if session == nil { session = next }
                            }
                                .id(skill.id)
                        }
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
                ExplanationContent(detail: detail, writing: writing)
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

struct ExplanationContent: View {
    @Environment(\.self) private var environment
    let detail: TopicMap.Explanation
    let writing: Bool

    var body: some View {
        field(detail.explanation, caret: writing && detail.question.isEmpty, paragraphs: true)
        if !detail.question.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Example").font(Theme.selectionDetail).foregroundStyle(Theme.quiet)
                field(detail.question, caret: writing && detail.answer.isEmpty, emphasized: true)
                if !detail.answer.isEmpty { field(detail.answer, caret: writing) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 16).padding(.horizontal, 18)
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: Radius.m))
        }
    }

    @ViewBuilder private func field(_ text: String, caret: Bool, emphasized: Bool = false, paragraphs: Bool = false) -> some View {
        let color = Theme.ai.resolve(in: environment)
        let stream = TopicMathStream(text, writing: caret, caret: caret, still: environment.accessibilityReduceMotion,
                                     ink: "color(srgb \(color.red) \(color.green) \(color.blue) / \(color.opacity))")
        if stream.hasMath {
            ExplanationMath(text: text, stream: stream, emphasized: emphasized)
        } else if paragraphs {
            let parts = stream.placeholder.components(separatedBy: "\n\n")
            ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                ExplanationText(text: part, writing: caret && i == parts.count - 1)
            }
        } else {
            ExplanationText(text: stream.placeholder, writing: caret, emphasized: emphasized)
        }
    }
}
