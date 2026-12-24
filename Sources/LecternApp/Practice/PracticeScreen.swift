import LecternCore
import SwiftUI

struct PracticeScreen: View {
    @Environment(AppModel.self) private var app
    @Bindable var session: PracticeSession
    @State private var checkTask: Task<Void, Never>?
    @State private var editingParts = false
    @State private var figures = PracticeFigureCache()
    @State private var preview: PagePreview?
    @State private var memory: [UUID: Int] = [:]
    let controller: TopicController
    let present: (PracticeSession) -> Void
    let restart: ((PracticeScope) -> Void)?
    let close: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func drive() {
        guard let round = session.round else { return }
        guard let module = app.module(controller.moduleID) else { round.stop(.failed); return }
        round.drive(session, controller: controller, module: module, runner: app.runner, store: app.store,
                    backend: app.settings.backend, model: app.settings.selectedModel, template: PracticePrompt.generation.effective())
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let item = session.current {
                working(item)
                    .disabled(editingParts)
                    .overlay(alignment: .trailing) {
                        if editingParts {
                            PracticePartsPanel(session: session, controller: controller, item: item,
                                               close: { editingParts = false })
                                .id(item.task.id)
                                .frame(width: 340)
                                .overlay(alignment: .leading) { Divider() }
                        }
                    }
            } else if let round = session.round, round.stage.waiting {
                VStack(spacing: 14) {
                    if !reduceMotion { ProgressView().controlSize(.small) }
                    Text(round.stage.label).font(Theme.body)
                    Button("Cancel") { round.stop() }.buttonStyle(SecondaryButtonStyle())
                        .disabled(round.stage == .saving)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    PracticeSummary(controller: controller, present: present, session: session, look: app.module(controller.moduleID)?.look,
                                    workspace: controller.workspace, catalog: controller.catalog,
                                    queue: controller.modulePractice,
                                    restart: session.round != nil || session.isModule || (session.sheets.isEmpty && session.variant == nil) ? restart : nil, close: close, retry: { session.round?.retry(); drive() })
                        .frame(maxWidth: 760).padding(.horizontal, 32).padding(.vertical, 40)
                        .frame(maxWidth: .infinity)
                }
            }
        }.foregroundStyle(Theme.ink).font(Theme.selectionLabel)
            .background(KeyMonitor(allowsShortcutsInReadOnlyText: true) { event, editing in
                guard preview == nil else { return false }
                return PracticePresentation.handleEscape(event, editing: editing)
            })
            .onChange(of: session.position, initial: true) { editingParts = false; drive() }
            .onDisappear {
                checkTask?.cancel()
                session.cancelGrading()
                session.comparison.cancel()
                session.round?.stop()
            }
            .sheet(item: $preview) { item in
                TopicPageWindow(item: item, memory: $memory).frame(minWidth: 820, minHeight: 540)
            }
    }

    private var finishAction: (() -> Void)? {
        if session.ended { return nil }
        return { end() }
    }

    private var header: some View {
        StudySessionHeader(scopeLabel: session.name, backLabel: "topic map", totalCount: session.tasks.count,
                           completedCount: session.ended ? session.finished.count : session.position + 1,
                           isStudying: false, isEditing: session.saving, isPaneOpen: false,
                           goBack: { end() }, togglePane: {}, practice: true,
                           endSession: finishAction)
    }

    private func working(_ item: PracticeSession.Item) -> some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                ScrollView { facts(item) }.frame(width: min(390, proxy.size.width * 0.37))
                    .background(Theme.inset)
                Rectangle().fill(Theme.border).frame(width: 1)
                VStack(spacing: 0) {
                    ScrollView { question(item) }.id(item.index)
                    if session.feedback == nil && session.usesAI(item) {
                        Text("Check sends this exercise, skill criteria, module instructions and your work on this question to \(app.settings.backend.displayName).")
                            .font(Theme.small).foregroundStyle(Theme.quiet)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 34).padding(.vertical, 10)
                    }
                    footer(item)
                }
            }.panel(padding: 0).clipShape(RoundedRectangle(cornerRadius: Radius.l))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }.frame(maxWidth: 1060, maxHeight: 762).padding(.horizontal, 32).padding(.vertical, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .id(item.task.id)
    }

    private func end() {
        guard !session.saving else { return }
        checkTask?.cancel()
        session.cancelGrading()
        session.comparison.cancel()
        session.round?.stop()
        if session.ended || session.finished.isEmpty { close() }
        else { session.end() }
    }

    private func letter(_ index: Int) -> String {
        String("ABCDEFGHIJKLMNOPQRSTUVWXYZ".dropFirst(index).prefix(1))
    }

    private func facts(_ item: PracticeSession.Item) -> some View {
        let task = item.task
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                if let module = app.module(controller.moduleID) { ModuleTile(look: module.look, size: 22) }
                PracticeText(task.source, ink: Theme.quiet, emphasized: true).eyebrow()
            }
            if item.fileID != nil {
                let context = PracticePresentation.context(task)
                if !context.isEmpty {
                    PracticeText(context, emphasized: true)
                        .font(Theme.heading(20, weight: .semibold)).lineSpacing(3)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    PracticeText(task.title, emphasized: true).font(Theme.heading(24))
                    if session.isTheme, let topic = session.topics.first(where: { topic in
                        topic.visibleSkills.contains { $0.id == item.part.skillID }
                    }) { PracticeText(topic.title, ink: Theme.quiet).font(Theme.body).foregroundStyle(Theme.quiet) }
                }
                PracticeText(task.facts).lineSpacing(6)
            }
            if let fileID = item.fileID, let pages = item.pages,
               let file = controller.workspace.files.first(where: { $0.id == fileID }) {
                let visuals = session.visuals(item, file: file)
                if !visuals.pages.isEmpty || PracticePresentation.needsPage(item, comparison: session.comparison.state(for: item)),
                   let source = TopicSource.practice(file, numbers: [pages.question]) {
                    Button("View source page") {
                        let extra = visuals.pages.filter { $0 != source.pages.first?.number }
                        show(TopicSource(id: file.id, name: file.name, group: .practice,
                                         pages: extra.map { .init(number: $0, skills: []) } + source.pages, file: file))
                    }.buttonStyle(LinkButtonStyle(color: Theme.quiet))
                }
                if session.feedback != nil, let page = pages.solution {
                    Button("Open solution · page \(page)") {
                        show(TopicSource(id: file.id, name: file.name, group: .practice,
                                         pages: [.init(number: page, skills: [])], file: file))
                    }.buttonStyle(SecondaryButtonStyle())
                }
            }
            if let variant = session.variant {
                ForEach(variant.references, id: \.taskID) { reference in
                    if reference.lectureDigest != nil,
                       let row = app.lectureRows(in: controller.moduleID).first(where: { $0.id == reference.fileID && !$0.isArchived }) {
                        Button("View \(row.name) · page \(reference.page)") {
                            show(TopicSource(id: row.id, name: row.name, group: .lectures,
                                             pages: [.init(number: reference.page, skills: [])]))
                        }.buttonStyle(LinkButtonStyle(color: Theme.quiet))
                    } else if let file = controller.workspace.files.first(where: { $0.id == reference.fileID }),
                       let source = TopicSource.practice(file, numbers: [reference.number]) {
                        Button("View \(file.name) · page \(reference.page)") { show(source) }
                            .buttonStyle(LinkButtonStyle(color: Theme.quiet))
                    }
                }
            }
            if item.fileID != nil || session.variant != nil {
                Button(item.task.parts.count > 1 ? "Skip question" : "Skip") {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    if session.isCurrent(item) { session.skip() }
                }.buttonStyle(QuietButtonStyle()).disabled(session.saving || session.checking)
                    .help("Discard this answer and move on without recording an attempt.")
            }
            if !task.table.isEmpty {
                VStack(spacing: 0) {
                    ForEach(task.table.indices, id: \.self) { i in
                        if i > 0 { Rectangle().fill(Theme.border).frame(height: 1) }
                        HStack(spacing: 0) {
                            ForEach(task.table[i].indices, id: \.self) { j in
                                PracticeText(task.table[i][j], ink: i == 0 ? Theme.quiet : Theme.ink,
                                             alignment: j == 0 ? .leading : .trailing).monospacedDigit()
                                    .frame(minWidth: j == 0 ? 114 : 0, maxWidth: .infinity,
                                           alignment: j == 0 ? .leading : .trailing)
                            }
                        }.foregroundStyle(i == 0 ? Theme.quiet : Theme.ink)
                            .padding(.horizontal, 12).padding(.vertical, 9)
                    }
                }.panel(padding: 0)
            }
            if item.fileID != nil || session.variant != nil {
                Button("Edit exercise") { editingParts.toggle() }
                    .buttonStyle(SecondaryButtonStyle()).disabled(session.checking || session.saving || session.grading != nil)
                    .keyboardShortcut("a", modifiers: [.command, .shift])
            }
            if task.parts.count > 1 {
                Text("Parts").eyebrow().padding(.top, 8)
                VStack(spacing: 4) {
                    ForEach(task.visibleParts, id: \.self) { index in
                        let current = index == item.index
                        HStack(spacing: 12) {
                            if let response = item.responses[index] {
                                Circle().fill(session.assessment(for: task.id, part: index)?.rating.color ?? response.verdict.color).frame(width: 8, height: 8).padding(5)
                            } else {
                                Circle().strokeBorder(current ? Theme.ink : Theme.borderStrong, lineWidth: 2)
                                    .frame(width: 18, height: 18)
                            }
                            Text(verbatim: "Part " + letter(index)).fontWeight(.semibold)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).padding(.vertical, 11)
                            .background(current ? Theme.surface : .clear, in: RoundedRectangle(cornerRadius: Radius.m))
                            .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(current ? Theme.borderStrong : .clear))
                            .contentShape(Rectangle())
                            .onTapGesture { if session.isCurrent(item) { session.selectPart(index) } }
                            .accessibilityAddTraits(session.sheets.isEmpty ? [] : .isButton)
                            .accessibilityAction { if session.isCurrent(item) { session.selectPart(index) } }
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(26)
    }

    private func show(_ source: TopicSource) {
        preview = PagePreview(moduleID: controller.moduleID, sources: [source], sourceIndex: 0)
    }

    private func question(_ item: PracticeSession.Item) -> some View {
        let part = item.part
        return VStack(alignment: .leading, spacing: 16) {
            let suffix = session.sheets.isEmpty ? " · " + part.name : ""
            PracticeText(item.task.parts.count > 1 ? "Part " + letter(item.index) + suffix : "Your answer",
                         ink: Theme.quiet, emphasized: true)
                .eyebrow()
            let prompt = item.fileID != nil && item.task.parts.count == 1
                ? PracticePresentation.prompt(part.prompt) : part.prompt
            PracticeText(prompt, emphasized: true)
                .font(Theme.heading(20, weight: .semibold)).lineSpacing(3)
            if let given = part.given { PracticeText(given).panel(padding: 10, fill: Theme.inset) }
            if let file = controller.workspace.files.first(where: { $0.id == item.fileID }) {
                ForEach(session.visuals(item, file: file).images, id: \.self) { figure in
                    PracticeFigureView(figure: figure, file: file, module: controller.moduleID, cache: figures) {
                        show(TopicSource(id: file.id, name: file.name, group: .practice,
                                         pages: [.init(number: figure.page, skills: [])], file: file))
                    }
                }
            }
            PracticeFields(session: session, item: item).padding(.top, 6)
                .disabled(session.checking || session.feedback != nil)
            if let feedback = session.feedback {
                if let review = session.review {
                    PracticeReview(session: session, item: item, controller: controller, review: review)
                }
                let title = switch feedback.suggestion {
                case .gotIt: "Right"
                case .partly: "Partly right"
                case .missed: "Not right"
                case nil: session.variant != nil ? "AI-generated worked solution" : session.sheets.isEmpty ? "Compare with the solution" : "Check your work"
                }
                if item.question != nil {
                    if session.grading == nil { comparison(item) }
                } else {
                    note(item.supplied && feedback.suggestion == nil ? "Supplied solution" : title,
                         part.solution, feedback.suggestion.map { $0 == .gotIt ? Theme.good : Theme.bad })
                }
            } else if session.hint {
                note("Hint", part.hint, nil)
            }
            if let error = session.error { ErrorBanner(message: error) }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 34).padding(.vertical, 26)
    }

    @ViewBuilder private func comparison(_ item: PracticeSession.Item) -> some View {
        let state = session.comparison.state(for: item)
        switch state {
        case .ready, .failed:
            note("Check your work", state == .failed
                 ? "Couldn’t get a worked answer. Check your AI settings or compare manually."
                 : "Request a separate worked answer to compare. Only this question and its shared stem go to \(app.settings.backend.displayName).", nil)
            Button(state == .failed ? "Retry AI answer" : "Get AI worked answer") {
                guard session.isCurrent(item), session.feedback != nil, !session.saving else { return }
                session.comparison.request(item, runner: app.runner, backend: app.settings.backend,
                                           model: app.settings.selectedModel)
            }.buttonStyle(SecondaryButtonStyle())
        case .loading:
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text("Getting AI worked answer…").foregroundStyle(Theme.quiet)
                Button("Cancel") { session.comparison.cancel() }.buttonStyle(QuietButtonStyle())
            }
        case .answer(let answer):
            note("AI-generated worked answer", answer, nil)
        case .missingContext:
            note("Check your work", "The question needs more context. Open the original page and compare your work manually.", nil)
        }
    }

    private func note(_ title: String, _ detail: String, _ color: Color?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).eyebrow(color: color ?? Theme.quiet)
            PracticeText(detail).lineSpacing(5)
        }.padding(.leading, 17).padding(.vertical, 2)
            .overlay(alignment: .leading) { Rectangle().fill(color ?? Theme.borderStrong).frame(width: 3) }
    }

    private func footer(_ item: PracticeSession.Item) -> some View {
        HStack(spacing: 14) {
            if session.feedback != nil {
                Button(action: session.revise) { HStack { Text("Revise"); ShortcutKey(text: "R") } }
                    .buttonStyle(QuietButtonStyle()).keyboardShortcut("r", modifiers: [])
                Spacer(minLength: 0)
                if let review = session.review {
                    let count = review.rows.compactMap(\.verdict).count
                    if let rating = review.assessment?.rating {
                        Text(rating.title).font(Theme.small).foregroundStyle(rating.color)
                    } else if count > 0 {
                        Text(Format.count(count, "skill")).font(Theme.small).foregroundStyle(Theme.quiet)
                    }
                } else {
                    PracticeVerdicts(selection: $session.verdict, binary: session.variant != nil || !session.sheets.isEmpty)
                }
                Button { Task { if session.isCurrent(item) { await advance() } } } label: {
                    HStack { Text(session.review?.proposed == true ? "Confirm" : "Continue"); ShortcutKey(text: "↩", primary: true) }
                }.buttonStyle(PrimaryButtonStyle(size: .lg)).keyboardShortcut(.defaultAction)
                    .disabled(session.grading != nil || (session.review == nil && session.verdict == nil))
            } else {
                if session.loading {
                    CheckingBar()
                    Text("Checking…").foregroundStyle(Theme.quiet)
                } else if !item.part.hint.isEmpty {
                    Button { session.hint = true; session.helped = true } label: {
                        HStack { Text("Hint"); ShortcutKey(text: "H") }
                    }.buttonStyle(QuietButtonStyle()).keyboardShortcut("h", modifiers: []).disabled(session.checking)
                }
                Spacer()
                Button {
                    // A native editor can keep consuming verdict shortcuts after it is disabled.
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    guard checkTask == nil else { return }
                    checkTask = Task {
                        defer { checkTask = nil }
                        guard !Task.isCancelled else { return }
                        await session.checkAnswer(item, controller: controller, module: app.module(controller.moduleID),
                                                  runner: app.runner, backend: app.settings.backend,
                                                  model: app.settings.selectedModel, template: PracticePrompt.grading.effective())
                    }
                } label: {
                    HStack { Text("Check"); ShortcutKey(text: "⌘↩", primary: true) }
                }.buttonStyle(PrimaryButtonStyle(size: .lg)).keyboardShortcut(.return, modifiers: .command)
                    .disabled(session.checking)
            }
        }.disabled(session.saving).lineLimit(1).padding(.horizontal, 34).frame(height: 64)
            .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private func advance() async {
        await session.advance { attempt in
            try await session.save(attempt, controller: controller, store: app.store)
        }
    }
}
