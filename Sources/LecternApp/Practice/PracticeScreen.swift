import LecternCore
import SwiftUI

struct PracticeScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.isEnabled) private var enabled
    @Bindable var session: PracticeSession
    @State private var editingParts = false
    @State private var figures = PracticeFigureCache()
    @State private var preview: PagePreview?
    @State private var memory: [UUID: Int] = [:]
    let controller: TopicController
    let present: (PracticeSession) -> Void
    let restart: ((PracticeScope) -> Void)?
    let close: () -> Void

    @State private var showingSkills = false
    @State private var caseOpen = false
    @State private var skillHeight: CGFloat = 48

    private func prepareExercise() {
        guard app.settingsLoaded, let item = session.current, session.feedback == nil else { return }
        session.prepareReference(item, controller: controller, runner: app.runner,
                                 backend: app.settings.backend, model: app.settings.selectedModel)
    }

    private func drive() {
        guard let round = session.round else { return }
        guard let module = app.module(controller.moduleID) else { round.stop(.failed); return }
        round.drive(session, controller: controller, module: module, runner: app.runner, store: app.store,
                    backend: app.settings.backend, model: app.settings.selectedModel, template: PracticePrompt.generation.effective())
    }

    private var waiting: Bool {
        guard let round = session.round, session.current == nil else { return false }
        return round.stage.waiting || round.stage.interrupted
    }

    var body: some View {
        let run = PracticeRun(session: session)
        let done = session.ended && !waiting
        VStack(spacing: 0) {
            header(run, done: done)
            Group {
                if let item = session.current {
                    working(item).disabled(editingParts)
                        .overlay(alignment: .trailing) {
                            if editingParts {
                                PracticePartsPanel(session: session, controller: controller, item: item,
                                                   close: { editingParts = false })
                                    .id(item.task.id).frame(width: 340).overlay(alignment: .leading) { Divider() }
                            }
                        }
                } else if waiting, let round = session.round {
                    waitingCard(round, run: run)
                } else {
                    ScrollView {
                        PracticeSummary(session: session, progress: PracticeProgress(workspace: controller.workspace, linked: controller.catalog),
                                        controller: controller, more: restart.map { action in { action(session.scope) } }, close: close)
                            .frame(maxWidth: 760).padding(.horizontal, 28).padding(.top, 38).padding(.bottom, 24)
                            .frame(maxWidth: .infinity)
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(Theme.canvasGrid)
        }.foregroundStyle(Theme.ink).font(Theme.body)
            .overlay(alignment: .topTrailing) {
                if showingSkills && !done && !run.rows.isEmpty {
                    ZStack(alignment: .topTrailing) {
                        Color.clear.contentShape(Rectangle()).onTapGesture { showingSkills = false }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Skills this run").font(Theme.heading(15, weight: .semibold))
                            ScrollView { PracticeRunList(run: run) }.scrollBounceBehavior(.basedOnSize)
                                .frame(height: min(400, CGFloat(run.rows.count * 52)))
                        }.padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 8).frame(width: 560)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.l))
                            .overlay(RoundedRectangle(cornerRadius: Radius.l).strokeBorder(Theme.borderStrong))
                            .shadow(color: .black.opacity(0.22), radius: 32, y: 12)
                            // The board's 86-point inset includes 34 points of native title bar.
                            .padding(.trailing, 16).padding(.top, 52)
                    }
                }
            }
            .background(KeyMonitor(allowsShortcutsInReadOnlyText: true) { event, editing in
                guard enabled, preview == nil, !editingParts else { return false }
                if PracticePresentation.handleEscape(event, editing: editing) { return true }
                guard !showingSkills, event.window?.isKeyWindow == true,
                      RunLoop.current.currentMode != .eventTracking else { return false }
                return PracticePresentation.handleExerciseKey(event, editing: editing, session: session,
                    select: select, perform: { action, item in advance(item, action: action) })
            })
            .onChange(of: session.current?.key, initial: true) { prepareExercise() }
            .onChange(of: app.module(controller.moduleID)?.aiNotes) {
                session.refreshPreferences()
                prepareExercise()
                drive()
            }
            .onChange(of: app.settingsLoaded) { prepareExercise() }
            .onChange(of: app.settings) {
                session.cancelGrading()
                session.comparison.clear()
                prepareExercise()
            }
            .onChange(of: controller.workspace.revision) {
                if session.revision != controller.workspace.revision {
                    session.cancelGrading()
                    session.comparison.clear()
                } else { prepareExercise() }
            }
            .onChange(of: session.position, initial: true) { editingParts = false; showingSkills = false; caseOpen = false; drive() }
            .onDisappear { session.round?.stop() }
            .sheet(item: $preview) { item in
                TopicPageWindow(item: item, memory: $memory).frame(minWidth: 820, minHeight: 540)
            }
    }

    private func header(_ run: PracticeRun, done: Bool) -> some View {
        let total = max(1, session.tasks.count + (waiting ? 1 : 0))
        let progress = session.current.map { item in
            Double(session.completedParts) / Double(max(1, item.task.visibleParts.count))
        } ?? 0
        return StudySessionHeader(scopeLabel: session.name, backLabel: "topic map", totalCount: total,
            completedCount: min(total, session.position + 1), isStudying: false, isEditing: session.saving,
            isPaneOpen: false, goBack: { done ? close() : finish() }, togglePane: {}, practice: true,
            endSession: done ? nil : { finish() },
            practiceProgress: done ? 1 : (Double(session.position) + progress) / Double(total),
            practiceDone: done, skillCount: done ? 0 : run.rows.count,
            showSkills: { showingSkills.toggle() }, showingSkills: showingSkills)
    }

    private func waitingCard(_ round: TopicRound, run: PracticeRun) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(round.stage.waiting ? round.stage.label : "Practice paused")
                .font(Theme.heading(20, weight: .semibold)).tracking(-0.2)
            if round.stage.waiting {
                if let name = round.skillName {
                    let miss = run.rows.first(where: { $0.id == round.target })?.marks.last(where: { $0.grade == .missed })
                    let reason = miss.map { $0.part.count == 1 ? ", because you missed it in part \($0.part)." : "." }
                    Text("It’s about \(name)" + (reason ?? "."))
                        .font(Theme.heading(16, weight: .regular))
                }
                CheckingBar(fullWidth: true)
                PracticeTool(title: "Finish here") { finish() }
            } else {
                Text(round.stage.label + " Confirmed answers are saved.")
                    .font(Theme.heading(16, weight: .regular))
                HStack(spacing: 8) {
                    Button("Retry") { round.retry(); drive() }.buttonStyle(PrimaryButtonStyle(size: .lg))
                    Button("Finish here") { finish() }.buttonStyle(SecondaryButtonStyle(size: .lg))
                }.padding(.top, 6)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).panel(padding: 34).frame(maxWidth: 560).padding(.top, 146)
    }

    private func finish() {
        guard !session.saving else { return }
        session.round?.stop()
        guard !session.ended else { return }
        leave(ending: true)
    }

    private func select(_ index: Int, from item: PracticeSession.Item) {
        guard session.isCurrent(item), index != item.index, !session.saving else { return }
        NSApp.keyWindow?.makeFirstResponder(nil)
        session.selectPart(index)
    }

    private func save(_ attempt: PracticeAttempt) async throws {
        try await session.save(attempt, controller: controller, store: app.store,
                               assessor: .init(runner: app.runner, backend: app.settings.backend, model: app.settings.selectedModel))
    }

    private func leave(ending: Bool) {
        guard let item = session.current else { return }
        NSApp.keyWindow?.makeFirstResponder(nil)
        session.cancelGrading()
        Task {
            guard session.isCurrent(item) else { return }
            await session.leaveQuestion(ending: ending, save: save)
        }
    }

    private func show(_ source: TopicSource) {
        preview = PagePreview(moduleID: controller.moduleID, sources: [source], sourceIndex: 0)
    }

    private func working(_ item: PracticeSession.Item) -> some View {
        let file = controller.workspace.files.first { $0.id == item.fileID }
        let figures = file.map { session.visuals(item, file: $0).images } ?? []
        let generatedParts = session.variant != nil && item.task.parts.count > 1
        let stem = item.fileID != nil ? PracticePresentation.context(item.task)
            : (session.variant == nil || generatedParts ? item.task.facts : "")
        let shared = figures.filter { $0.shared && item.task.parts.count > 1 }
        let isCase = (generatedParts && !stem.isEmpty) || !item.task.table.isEmpty || !shared.isEmpty || stem.count > 120 || stem.contains("\n")
        return GeometryReader { proxy in
            let narrow = proxy.size.width < 1040
            let height = max(320, min(690, proxy.size.height - 74 - (narrow && isCase ? (caseOpen ? 214 : 52) : 0)))
            let layout = narrow ? AnyLayout(VStackLayout(spacing: 14)) : AnyLayout(HStackLayout(alignment: .top, spacing: 20))
            layout {
                if isCase {
                    if narrow {
                        DisclosureGroup("Case", isExpanded: $caseOpen) {
                            context(item, file: file, stem: stem, shared: shared, height: 164)
                        }.frame(maxWidth: 720).panel(padding: 10)
                    } else {
                        context(item, file: file, stem: stem, shared: shared, height: height - 52)
                            .panel(padding: 26).frame(width: 372)
                    }
                }
                VStack(spacing: 14) {
                    card(item, lead: isCase ? "" : stem, file: file, images: figures.filter { !shared.contains($0) })
                        .frame(height: height).panel(padding: 0).clipShape(RoundedRectangle(cornerRadius: Radius.l))
                    tools(item, file: file)
                }.frame(maxWidth: 720)
            }.padding(.horizontal, 28).padding(.top, 26)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }.id(item.task.id)
    }

    private func context(_ item: PracticeSession.Item, file: PracticeFile?, stem: String,
                         shared: [PracticeFigure], height: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PracticeText(item.task.title, emphasized: true).font(Theme.heading(20, weight: .semibold))
                if !stem.isEmpty { PracticeText(stem).font(Theme.heading(16, weight: .regular)).lineSpacing(6) }
                VStack(spacing: 0) {
                    ForEach(item.task.table.indices, id: \.self) { i in
                        if i > 0 { Rectangle().fill(Theme.border).frame(height: 1) }
                        HStack {
                            ForEach(item.task.table[i].indices, id: \.self) { j in
                                if j > 0 { Spacer() }
                                PracticeText(item.task.table[i][j]).font(Theme.heading(15, weight: j == 0 ? .regular : .medium)).monospacedDigit()
                            }
                        }.padding(.vertical, 10)
                    }
                }
                images(shared, file: file)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.scrollBounceBehavior(.basedOnSize).frame(maxHeight: height)
    }

    @ViewBuilder private func images(_ list: [PracticeFigure], file: PracticeFile?) -> some View {
        if let file {
            ForEach(list, id: \.self) { figure in
                PracticeFigureView(figure: figure, file: file, module: controller.moduleID, cache: figures) {
                    show(TopicSource(id: file.id, name: file.name, group: .practice,
                                     pages: [.init(number: figure.page, skills: [])], file: file))
                }.frame(maxWidth: 367, maxHeight: 180)
            }
        }
    }

    private var rule: some View { Rectangle().fill(Theme.border).frame(height: 1).padding(.horizontal, -26) }

    private func card(_ item: PracticeSession.Item, lead: String, file: PracticeFile?, images parts: [PracticeFigure]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            let multipart = item.task.visibleParts.count > 1
            if multipart {
                PracticePartsStrip(session: session, item: item) { select($0, from: item) }
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else if item.task.parts.count == 1 {
                Text(verbatim: item.task.source + (item.fileID != nil ? " · " + item.task.title : ""))
                    .foregroundStyle(Theme.quiet).lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
            }
            GeometryReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        VStack(alignment: .leading, spacing: 12) {
                            if !lead.isEmpty {
                                PracticeText(lead, ink: multipart ? Theme.ink : Theme.quiet)
                                    .font(Theme.heading(multipart ? 19 : 17, weight: .medium))
                                    .foregroundStyle(multipart ? Theme.ink : Theme.quiet)
                            }
                            let prompt = PracticePresentation.prompt(item.part.prompt)
                            let equation = PracticeEquation.display(prompt).trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("\\(")
                            PracticeText(prompt, emphasized: !equation)
                                .font(Theme.heading(equation ? (multipart ? 22 : 30) : (multipart ? 18 : 20),
                                                    weight: equation ? .regular : .semibold)).lineSpacing(4)
                            if item.part.locallyKeyed, case .solve(let content) = item.part.field,
                               content.fields.first?.choice?.multiple == true {
                                Text("Select all that apply.").font(Theme.heading(14, weight: .regular)).foregroundStyle(Theme.quiet)
                            }
                            if let given = item.part.given { PracticeText(given) }
                            images(parts, file: file)
                        }.frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                        rule
                        PracticeFields(session: session, item: item)
                            .disabled(session.previouslyConfirmed || session.checking || session.feedback != nil || session.saving)
                        if let result = session.result {
                            rule
                            PracticeReview(session: session, item: item, result: result)
                        }
                    }.frame(minHeight: proxy.size.height, alignment: .topLeading)
                        .padding(.horizontal, 26)
                }.scrollIndicators(.hidden).id(item.key)
            }.padding(.horizontal, -26)
            if let error = session.error { Text(error).foregroundStyle(Theme.bad) }
            if let result = session.result, result != .unassessed || session.linked(item).count > 1 {
                // Let wrapped topic names and feedback determine the height. Only long
                // lists need a separate scroll area, leaving room for the answer above.
                ScrollView {
                    PracticeSkillChoices(session: session, item: item)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { skillHeight = $0 }
                }.scrollBounceBehavior(.basedOnSize).frame(height: min(188, skillHeight))
            }
            rule
            PracticeActions(session: session, item: item, check: { check(item, retry: $0) },
                            skip: { leave(ending: false) }, primary: {
                                if let action = session.primaryAction(for: item) { advance(item, action: action) }
                            }, advance: { advance(item) })
        }.padding(26)
    }

    private func tools(_ item: PracticeSession.Item, file: PracticeFile?) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 18) {
                if item.fileID != nil || (session.variant != nil && item.task.parts.count == 1) {
                    PracticeTool(title: "Edit exercise") { editingParts = true }
                        .disabled(session.saving || session.hasPendingChecks)
                }
                if let file, let pages = item.pages, let source = TopicSource.practice(file, numbers: [pages.question]) {
                    PracticeTool(title: "Source page") { show(source) }
                    if session.result != nil, let page = pages.solution {
                        PracticeTool(title: "Solution page") {
                            show(TopicSource(id: file.id, name: file.name, group: .practice,
                                             pages: [.init(number: page, skills: [])], file: file))
                        }
                    }
                } else if let variant = session.variant {
                    ForEach(variant.references, id: \.taskID) { ref in
                        if let source = controller.workspace.files.first(where: { $0.id == ref.fileID }),
                           let topic = TopicSource.practice(source, numbers: [ref.number]) {
                            PracticeTool(title: "Source page") { show(topic) }
                        } else if let lecture = app.lectureRows(in: controller.moduleID).first(where: { $0.id == ref.fileID }) {
                            PracticeTool(title: "Source page") {
                                show(TopicSource(id: lecture.id, name: lecture.name, group: .lectures, pages: [.init(number: ref.page, skills: [])]))
                            }
                        }
                    }
                }
            }
            if session.usesAI(item), session.feedback == nil {
                let provider = app.settings.backend.displayName
                let status = session.comparison.state(for: item) == .loading ? "Preparing the model solution… " : ""
                let notice = item.fileID != nil
                    ? "\(provider) may receive the exercise and source pages on open. Check sends your work and skill criteria."
                    : "Check sends the exercise, your work and skill criteria to \(provider)."
                Text(status + notice)
                    .font(Theme.small).foregroundStyle(Theme.quiet).multilineTextAlignment(.center)
            }
        }
    }

    private func check(_ item: PracticeSession.Item, retry: Bool) {
        guard session.isCurrent(item), !session.checking, session.grading == nil, !session.saving else { return }
        NSApp.keyWindow?.makeFirstResponder(nil)
        showingSkills = false
        if retry, let module = app.module(controller.moduleID) {
            session.prepareReference(item, controller: controller, runner: app.runner, backend: app.settings.backend,
                                     model: app.settings.selectedModel, retry: true)
            session.grade(item, controller: controller, module: module, runner: app.runner, backend: app.settings.backend,
                          model: app.settings.selectedModel, template: PracticePrompt.grading.effective(), requireReference: true)
        } else {
            session.checkAnswer(item, controller: controller, module: app.module(controller.moduleID), runner: app.runner,
                                backend: app.settings.backend, model: app.settings.selectedModel, template: PracticePrompt.grading.effective())
        }
    }

    private func advance(_ item: PracticeSession.Item, action: PracticeSession.PrimaryAction? = nil) {
        showingSkills = false
        Task {
            guard session.isCurrent(item) else { return }
            if let action {
                await session.perform(action, for: item, save: save)
            } else {
                await session.advance(save: save)
            }
        }
    }
}
