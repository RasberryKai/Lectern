import LecternCore
import SwiftUI

@Observable final class TopicController {
    struct AskFailure: Identifiable {
        let id = UUID()
        let topic: UUID?
        let revision: Int
        let attachmentIDs: [UUID]
        let reviewOnly: Bool
        var overviewSources: ChatSources? = nil
        var answer: ChatQuestion.Answer? = nil
        let question: String
        let message: String
        let stopped: Bool
    }

    let moduleID: UUID
    private(set) var catalog = PracticeCatalog(ModuleWorkspace())
    private(set) var modulePractice = ModulePractice(catalog: PracticeCatalog(ModuleWorkspace()), record: nil)
    var workspace = ModuleWorkspace() {
        didSet {
            if workspace.revision != oldValue.revision || (workspace.map == nil) != (oldValue.map == nil) {
                catalog = PracticeCatalog(workspace)
                modulePractice = ModulePractice(catalog: catalog, record: workspace.practice, settings: workspace.practiceSettings)
            }
        }
    }
    var error: String?
    private(set) var scan: TopicScan?
    var reading: String { generating && scan?.sorting == nil ? scan?.lecture?.name ?? "" : "" }
    var done = 0
    var total = 0
    var generating = false
    var working = false
    var readingFile: FileReadingState?
    weak var imports: ImportQueue?
    var uploadBatch: ImportBatch? { imports?.batches[moduleID] }
    var filesHidden = false
    var folderPlan: FolderPlan?
    var startedImport: UUID?
    var lectureUploadError: String?
    var fileTask: Task<Void, Never>?
    /// Keep imports attached to their module when the student navigates away.
    struct PracticeBatch {
        let items: [PracticeImportItem]
        var existingIDs: [Int: UUID] = [:]
        var saved = 0
        var skipped = 0
        var failed = 0
        var readingSince: Date?
        var stopping = false
        var checked = false
        var done: Int { saved + skipped + failed }
        var pending: ArraySlice<PracticeImportItem> { items.dropFirst(done) }
        func started(at index: Int) -> Date? {
            index == done && !stopping ? readingSince : nil
        }
        func label(at index: Int) -> String {
            if stopping { return "Stopping…" }
            return started(at: index) != nil ? "Reading…" : "Queued"
        }
    }
    private(set) var practiceBatch: PracticeBatch?
    var practiceError: String?
    // Avoid flashing a second copy on retry while the runner verifies each digest.
    private var retryIDs: [URL: UUID] = [:]
    private var practiceTask: Task<Void, Never>?
    private(set) var reclassifying: UUID?
    private(set) var reclassifyingSince: Date?
    /// Topics being explained, with the text written so far. Independent of `working` and `generating`.
    private(set) var explaining: [UUID: TopicMap.Explanation?] = [:]
    private(set) var attachments: [UUID: ExplanationAttachment] = [:]
    private var explanationRuns: [UUID: UUID] = [:]
    private(set) var explainErrors: [UUID: String] = [:]
    /// Ask AI outlives the sidebar, so closing it keeps the draft, the running question and a failure.
    var askDraft = ""
    private(set) var answering: ChatQuestion.Answer?
    // Map attachments are session-only. Keep each hidden draft with its
    // question when switching chats, without persisting the upload bytes.
    private struct QuestionDraft {
        let text: String
        let files: [MapAttachment]
        let sources: ChatSources?
    }
    private var questionDrafts: [UUID: QuestionDraft] = [:]
    var askFiles: [MapAttachment] = []
    private(set) var moduleProposal: ModuleProposal?
    var draftSources: ChatSources?
    var sources: ChatSources { draftSources ?? workspace.conversation.linkedSources ?? ChatSources() }
    var moduleChangeError: String?

    func cancelModuleChange(_ id: UUID) {
        guard let proposal = moduleProposal, proposal.id == id else { return }
        let index = workspace.conversation.messages.count
        cancelledTurns[index, default: []].append(proposal.question)
        sentFiles[index] = nil
        moduleProposal = nil
    }

    func applyModuleChange(_ app: AppModel, id: UUID, confirmedRemoval: UUID? = nil) {
        guard let proposal = moduleProposal, proposal.id == id, proposal.moduleID == moduleID,
              !working, !generating, proposal.removesLecture == (confirmedRemoval != nil) else { return }
        moduleProposal = nil
        moduleChangeError = nil
        working = true
        Task {
            defer { working = false; resume(app) }
            do {
                workspace = try await app.applyModuleChange(proposal, confirmedRemoval: confirmedRemoval)
            } catch {
                if let latest = try? await app.store.workspace(moduleID) { workspace = latest }
                moduleChangeError = error.localizedDescription
                if askDraft.isEmpty { askDraft = proposal.question }
            }
        }
    }
    private(set) var cancelledTurns: [Int: [String]] = [:]
    private(set) var sentFiles: [Int: [MapAttachment]] = [:]

    private func rememberAttachments(_ files: [MapAttachment]) {
        let index = workspace.conversation.messages.count
        sentFiles[index] = files.isEmpty ? nil : files
        // Only the current conversation can preview uploads. Bound retained previews.
        var bytes = 0
        for key in sentFiles.keys.sorted(by: >) {
            bytes += sentFiles[key, default: []].reduce(0) { $0 + $1.metadata.byteCount }
            if bytes > 32 * 1024 * 1024 { sentFiles[key] = nil }
        }
    }
    var pendingHide: PendingHide?
    private(set) var pendingAskFileCount = 0
    var importingAskFiles: Bool { pendingAskFileCount > 0 }
    var askFileError: String?
    private var fileSession = UUID()

    func importAskFiles(_ inputs: [ChatImageInput]) async {
        guard !working, !importingAskFiles, !inputs.isEmpty else { return }
        let session = fileSession
        pendingAskFileCount = inputs.count
        askFileError = nil
        defer { pendingAskFileCount = 0 }
        do {
            let existing = askFiles
            let files = try await Task.detached(priority: .userInitiated) {
                var result = existing
                for input in inputs {
                    let item = try input.normalized()
                    result.append(try MapAttachment(data: item.data, filename: item.filename, mediaType: item.mediaType))
                    try ChatAttachment.validateSelection(result.map(\.metadata))
                }
                return result
            }.value
            if session == fileSession { askFiles = files }
        } catch { if session == fileSession { askFileError = error.localizedDescription } }
    }

    private func clearAskContext() {
        fileSession = UUID()
        cancelledTurns = [:]
        sentFiles = [:]
        askFiles = []
        askFileError = nil
        moduleProposal = nil
        moduleChangeError = nil
        draftSources = nil
        askDraft = ""
        pendingHide = nil
    }

    private(set) var asking: String?
    private(set) var askStep = TopicMapAskStep.searching
    private(set) var moduleActivity = ModuleWorkProgress()
    private(set) var stoppingAsk = false
    private(set) var askFailure: AskFailure?
    private var askTask: Task<Void, Never>?
    private var task: Task<Void, Never>?
    private var refreshPending = false
    private var signature: [String]?

    init(moduleID: UUID) { self.moduleID = moduleID }

    func sync(_ app: AppModel, rows: [LectureRowSummary], force: Bool = false) {
        let next = rows.filter { !$0.isArchived }.map { "\($0.id):\($0.pageCount):\($0.pdfRevision?.uuidString ?? "")" }
        guard (force || next != signature), !app.isArchived(moduleID) else { return }
        signature = next
        Task {
            guard let value = try? await app.store.workspace(moduleID), value.revision >= workspace.revision else { return }
            workspace = value
            guard value.batch?.inProgress != true, fileTask == nil, app.topicRecoveryComplete else { return }
            // Relaunch must not retry an all-failed import through map generation.
            if let batch = value.batch, batch.completed.isEmpty, batch.rows.contains(where: { $0.failure != nil }) { return }
            if workspace.map != nil { generate(app) }
            else if app.selection == .module(moduleID) && !workspace.canRestoreMap && rows.contains(where: { !$0.isArchived && $0.pageCount > 0 }) {
                generate(app, selection: workspace.excluded)
            }
        }
    }

    func changed(_ value: ModuleWorkspace, app: AppModel) {
        if value.revision >= workspace.revision { workspace = value }
        if workspace.map != nil || generating { generate(app) }
    }

    func importPractice(_ urls: [URL], app: AppModel) {
        guard !urls.isEmpty, !working, !generating, !app.isArchived(moduleID) else { return }
        working = true
        practiceError = nil
        let items = urls.map(PracticeImportItem.init)
        var batch = PracticeBatch(items: items)
        for (index, url) in urls.enumerated() {
            batch.existingIDs[index] = retryIDs.removeValue(forKey: url)
        }
        retryIDs.removeAll()
        practiceBatch = batch
        practiceTask = Task {
            var refresh = true
            defer {
                let saved = practiceBatch?.saved ?? 0
                if practiceError != nil, let batch = practiceBatch {
                    let savedIDs = Set(workspace.files.map(\.id))
                    for (index, item) in items.enumerated() {
                        let id = batch.existingIDs[index] ?? item.id
                        if savedIDs.contains(id) { retryIDs[item.url] = id }
                    }
                }
                formatting = nil
                reclassifyingSince = nil
                let checked = practiceBatch?.checked == true
                practiceBatch = nil
                practiceTask = nil
                working = false
                if refresh && (saved > 0 || checked) && workspace.map != nil { refreshPending = true }
                resume(app)
            }
            do {
                let value = try await app.runner.importPractice(items: items, moduleID: moduleID,
                    backend: app.settings.backend, model: app.settings.selectedModel) { event in
                        await self.recordPractice(event)
                    }
                if value.revision > workspace.revision { workspace = value }
            } catch is CancellationError {
                refresh = false
                practiceError = "Stopped. \(practiceBatch?.saved ?? 0) of \(urls.count) files saved. Add the batch again to finish."
            } catch {
                refresh = (error as? PracticeImportFailure)?.stopped == false
                practiceError = error.localizedDescription
            }
        }
    }

    private func recordPractice(_ event: PracticeImportEvent) {
        switch event {
        case .checking(let id, let value, let current, let total):
            checking(id, value, current, total)
            return
        case .reviewed(let value):
            practiceBatch?.checked = true
            if value.revision >= workspace.revision { workspace = value }
            formatting = nil
            reclassifyingSince = nil
            return
        default: break
        }
        guard let index = practiceBatch?.done else { return }
        practiceBatch?.existingIDs[index] = nil
        practiceBatch?.readingSince = nil
        switch event {
        case .checking, .reviewed: break
        case .reading: practiceBatch?.readingSince = Date()
        case .duplicate(let id, let value):
            practiceBatch?.existingIDs[index] = id
            practiceBatch?.skipped += 1
            if value.revision >= workspace.revision { workspace = value }
        case .failed: practiceBatch?.failed += 1
        case .saved(let value):
            practiceBatch?.saved += 1
            if value.revision >= workspace.revision { workspace = value }
        }
    }

    func stopPractice() {
        practiceBatch?.stopping = true
        practiceTask?.cancel()
    }

    private(set) var formatting: UUID?

    private(set) var checkLabel = "Checking with AI…"
    private func checking(_ id: UUID, _ value: ModuleWorkspace, _ current: Int, _ total: Int) {
        if value.revision >= workspace.revision { workspace = value }
        if formatting != id { reclassifyingSince = Date() }
        formatting = id
        checkLabel = total > 1 ? "AI check \(current) of \(total)" : "Checking with AI…"
    }

    /// Only the sheets linked to the selected topic are eligible for automatic legacy preparation.
    func preparePractice(_ topic: UUID, app: AppModel) async {
        await preparePractice(.topic(topic), app: app)
    }

    func preparePractice(_ scope: PracticeScope, app: AppModel) async {
        guard !working, !generating, !app.isArchived(moduleID) else { return }
        let linked = Set(catalog.sheets(for: scope).map(\.fileID))
        let pending = workspace.files.filter { $0.needsPreparation && linked.contains($0.id) }
        guard !pending.isEmpty else { return }
        working = true
        defer {
            formatting = nil
            reclassifyingSince = nil
            working = false
            practiceTask = nil
            resume(app)
        }
        practiceTask = Task {
            for file in pending {
                guard !Task.isCancelled else { return }
                checking(file.id, workspace, 0, 0)
                do {
                    _ = try await app.runner.reviewExercises(file, moduleID: moduleID, backend: app.settings.backend,
                                                           model: app.settings.selectedModel) { value, current, total in
                        await self.checking(file.id, value, current, total)
                    }
                } catch {
                    practiceError = "AI check incomplete. The indexed questions are still available."
                    return
                }
            }
        }
        await practiceTask?.value
    }

    func retryReview(_ file: PracticeFile, app: AppModel) {
        guard !working, !generating, file.kind == .exercises else { return }
        working = true
        practiceError = nil
        checking(file.id, workspace, 0, 0)
        practiceTask = Task {
            defer {
                formatting = nil
                reclassifyingSince = nil
                practiceTask = nil
                working = false
                resume(app)
            }
            do {
                // A stopped import may still need its first topic match.
                _ = try await app.runner.reviewExercises(file, moduleID: moduleID, backend: app.settings.backend,
                                                         model: app.settings.selectedModel) { value, current, total in
                    await self.checking(file.id, value, current, total)
                }
                if workspace.needsMatching(file) { refreshPending = true }
            } catch {
                practiceError = Task.isCancelled || error is CancellationError
                    ? "Check stopped. The indexed questions are safe."
                    : "AI check incomplete. You can still use the indexed questions."
            }
        }
    }

    func changePractice(_ file: PracticeFile, to kind: PracticeFile.Kind?, app: AppModel) {
        guard !working, !generating, file.kind != kind else { return }
        practiceError = nil
        working = true
        reclassifying = file.id
        practiceTask = Task {
            defer {
                reclassifying = nil
                reclassifyingSince = nil
                practiceTask = nil
                working = false
                resume(app)
            }
            do {
                let value: ModuleWorkspace
                if let kind {
                    value = try await app.runner.reclassifyPractice(file, as: kind, moduleID: moduleID,
                        backend: app.settings.backend, model: app.settings.selectedModel) {
                            await MainActor.run { self.reclassifyingSince = Date() }
                        }
                } else {
                    value = try await app.store.setPracticeKind(nil, moduleID: moduleID, fileID: file.id)
                }
                changed(value, app: app)
            } catch is CancellationError {
                practiceError = "Stopped. The material type is unchanged."
            } catch { practiceError = error.localizedDescription }
        }
    }

    func delete(_ app: AppModel) {
        let revision = workspace.revision
        update(app) {
            let result = try await app.store.deleteMap(self.moduleID, revision: revision)
            self.clearAskContext()
            self.askDraft = ""
            self.askFailure = nil
            self.explainErrors = [:]
            self.refreshPending = false
            app.topicModuleID = nil
            return result
        }
    }

    func restore(_ app: AppModel) {
        let revision = workspace.revision
        update(app) {
            let result = try await app.store.restoreMap(self.moduleID, revision: revision)
            self.refreshPending = true
            return result
        }
    }

    func choose(_ app: AppModel, excluding ids: Set<UUID>) {
        guard !working, !generating, !app.isArchived(moduleID) else { return }
        if workspace.map != nil && ids.isSuperset(of: workspace.excluded) {
            let revision = workspace.revision
            update(app) { try await app.store.selectMapLectures(self.moduleID, revision: revision, excluding: ids) }
        } else {
            generate(app, selection: ids)
        }
    }

    func generate(_ app: AppModel, selection: Set<UUID>? = nil) {
        guard uploadBatch?.inProgress != true, workspace.map != nil || selection != nil else { return }
        if generating || working { refreshPending = true; return }
        generating = true
        error = nil
        done = 0
        scan = nil
        let excluded = selection ?? workspace.excluded
        total = app.lectureRows(in: moduleID).filter { !$0.isArchived && $0.pageCount > 0 && !excluded.contains($0.id) }.count
        task = Task {
            defer {
                generating = false
                task = nil
                resume(app)
            }
            do {
                let creating = workspace.map == nil
                if creating, let selection {
                    workspace = try await app.store.selectMapLectures(moduleID, revision: workspace.revision, excluding: selection)
                }
                try Task.checkCancellation()
                let result = try await app.runner.generateMap(moduleID, backend: app.settings.backend,
                    model: app.settings.selectedModel, automatic: !creating, excluding: creating ? nil : selection) { step, done, total in
                    await MainActor.run {
                        guard !Task.isCancelled else { return }
                        if let lecture = step.lecture {
                            self.scan = TopicScan(lecture: lecture, topics: step.topics)
                        } else {
                            self.scan = TopicScan(lecture: self.scan?.lecture, started: self.scan?.started ?? .now,
                                                  topics: step.topics, sorting: .now)
                        }
                        self.done = done
                        self.total = total
                    }
                }
                if result.revision >= workspace.revision { workspace = result }
                scan?.finished = .now
            } catch {
                scan = nil
                // Each completed PDF can have advanced the revision even if generation stopped.
                if let saved = try? await app.store.workspace(moduleID), saved.revision >= workspace.revision {
                    workspace = saved
                }
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func stop() { refreshPending = false; scan = nil; task?.cancel() }

    func dismissScan(_ finished: Date) {
        if scan?.finished == finished { scan = nil }
    }

    private func resume(_ app: AppModel) {
        if refreshPending { refreshPending = false; generate(app) }
    }

    func update(_ app: AppModel, operation: @escaping () async throws -> ModuleWorkspace) {
        guard !working && !generating else { return }
        working = true
        error = nil
        Task {
            defer { working = false; resume(app) }
            do { workspace = try await operation() }
            catch { self.error = error.localizedDescription }
        }
    }

    func explain(_ topic: TopicMap.Topic, app: AppModel) {
        let id = topic.id
        guard topic.detail == nil, explaining[id] == nil else { return }
        let run = UUID()
        explanationRuns[id] = run
        explaining[id] = .some(nil)
        explainErrors[id] = nil
        Task {
            defer {
                explanationRuns[id] = nil
                attachments[id] = nil
                explaining[id] = nil
            }
            do {
                let result = try await app.runner.explainTopic(id, in: moduleID, backend: app.settings.backend,
                    model: app.settings.selectedModel, reading: { pages, pdf in
                        await MainActor.run {
                            let rows = app.lectureRows(in: self.moduleID)
                            let names = rows.map { ($0.id, $0.name) } + self.workspace.files.map { ($0.id, $0.name) }
                            self.attachments[id] = ExplanationAttachment(pages: pages, pdf: pdf,
                                names: Dictionary(names, uniquingKeysWith: { a, _ in a }))
                        }
                    }) { draft in
                    Task { @MainActor in
                        guard self.explanationRuns[id] == run else { return }
                        self.show(draft, for: id)
                    }
                }
                workspace.takeExplanation(for: id, from: result)
            } catch { explainErrors[id] = error.localizedDescription }
        }
    }

    private func show(_ draft: TopicMap.Explanation, for id: UUID) {
        guard let shown = explaining[id], draft.length > (shown?.length ?? 0) else { return }
        attachments[id] = nil
        explaining[id] = draft
    }

    func canRetry(_ failure: AskFailure) -> Bool {
        !failure.reviewOnly && failure.revision == workspace.revision &&
            (failure.answer != nil || (failure.attachmentIDs == askFiles.map(\.id) &&
                                       (failure.overviewSources == nil || failure.overviewSources == sources))) &&
            (failure.topic == nil || workspace.map?.topics.contains { $0.id == failure.topic && !$0.hidden } == true)
    }

    func retryAsk(_ app: AppModel, failure: AskFailure) {
        guard failure.id == askFailure?.id, canRetry(failure) else { return }
        ask(app, failure.question, topicID: failure.topic, overview: failure.overviewSources != nil, answer: failure.answer)
    }

    /// Never submit from here. The next explicit Send captures the selection in the panel.
    func reviewAsk(_ failure: AskFailure) {
        guard failure.id == askFailure?.id, !working, !generating, !importingAskFiles,
              askDraft.isEmpty || askDraft == failure.question else { return }
        askDraft = failure.question
        pendingHide = nil
        askFailure = nil
    }

    func ask(_ app: AppModel, _ question: String, topicID: UUID? = nil, overview: Bool = false,
             answer: ChatQuestion.Answer? = nil) {
        let chat = workspace.conversation
        guard chat.pendingQuestion?.id == answer?.questionID || (answer != nil && answer == chat.submittedAnswer) else { return }
        guard !working && !generating && !importingAskFiles else { return }
        // Sending a new message supersedes the preview. A late click must never resolve a newer card.
        if let proposal = moduleProposal { cancelModuleChange(proposal.id) }
        moduleChangeError = nil
        let linked = overview ? (answer == nil ? sources : chat.linkedSources ?? ChatSources()) : nil
        var revision = workspace.revision
        let target = topicID
        let pending = pendingHide
        pendingHide = nil
        let files = answer == nil ? askFiles : []
        if answer == nil {
            rememberAttachments(files)
            askFiles = []
            askFileError = nil
        }
        answering = answer
        working = true
        asking = question
        askStep = .searching
        moduleActivity = ModuleWorkProgress()
        askFailure = nil
        askTask = Task {
            defer {
                working = false
                asking = nil
                answering = nil
                moduleActivity = ModuleWorkProgress()
                stoppingAsk = false
                askTask = nil
                resume(app)
            }
            do {
                if let answer, chat.submittedAnswer == nil {
                    workspace = try await app.store.submitMapAnswer(answer, in: moduleID, revision: revision)
                    revision = workspace.revision
                }
                let result = try await app.runner.askMap(question, in: moduleID, backend: app.settings.backend,
                                                         model: app.settings.selectedModel, revision: revision,
                                                         topicID: target, pending: pending, attachments: files, overviewSources: linked, answer: answer) { step in
                    await MainActor.run {
                        guard self.asking != nil, !self.stoppingAsk else { return }
                        if case .module(let activity) = step { self.moduleActivity.receive(activity) }
                        else { self.askStep = step }
                    }
                }
                switch result {
                case .answer(let value): if value.revision >= workspace.revision { workspace = value }
                case .proposal(let proposal):
                    workspace = try await app.runner.applyMapProposal(proposal, backend: app.settings.backend, model: app.settings.selectedModel)
                case .module(let proposal):
                    if proposal.noteReceipt != nil { workspace = try await app.store.workspace(moduleID) }
                    moduleProposal = proposal
                case .clarify(let hide): pendingHide = hide
                }
            } catch {
                if answer == nil { askFiles = files }
                let stopped = Task.isCancelled
                let stale = (error as? LectureError) == .staleSnapshot
                if stale, let latest = try? await app.store.workspace(moduleID), latest.revision > workspace.revision {
                    workspace = latest
                }
                // A clarification has consumed its one-turn intent. Never replay it as a fresh command.
                let message = stopped ? "No changes were applied." : error.localizedDescription
                askFailure = AskFailure(topic: target, revision: revision, attachmentIDs: files.map(\.id),
                                        reviewOnly: stale || pending != nil, overviewSources: linked, answer: answer, question: question,
                                        message: stale ? "The topic map changed. Check the selected topic before sending again." : message,
                                        stopped: stopped)
            }
        }
    }

    func stopAsking() {
        guard let askTask else { return }
        stoppingAsk = true
        askTask.cancel()
    }

    func dismissAskFailure() {
        if askDraft.isEmpty, let askFailure, askFailure.answer == nil { askDraft = askFailure.question }
        askFailure = nil
    }

    func newChat(_ app: AppModel) { switchChat(app, to: nil) }
    func resumeChat(_ app: AppModel, _ chatID: UUID) { switchChat(app, to: chatID) }

    private func switchChat(_ app: AppModel, to chatID: UUID?) {
        let revision = workspace.revision
        let leaving = workspace.conversation.pendingQuestion?.id
        update(app) {
            let next: ModuleWorkspace
            if let chatID {
                next = try await app.store.resumeMapChat(self.moduleID, chatID: chatID, revision: revision)
            } else {
                next = try await app.store.newMapChat(self.moduleID, revision: revision)
            }
            if let leaving {
                self.questionDrafts[leaving] = QuestionDraft(text: self.askDraft, files: self.askFiles, sources: self.draftSources)
            }
            self.clearAskContext()
            self.askFailure = nil
            if let id = next.conversation.pendingQuestion?.id, let draft = self.questionDrafts.removeValue(forKey: id) {
                self.askDraft = draft.text
                self.askFiles = draft.files
                self.draftSources = draft.sources
            }
            return next
        }
    }

    func deleteChat(_ app: AppModel, _ chatID: UUID) {
        let revision = workspace.revision
        let promptID = workspace.conversation.earlierChats.first { $0.id == chatID }?.questionPrompt?.id
        update(app) {
            let next = try await app.store.deleteMapChat(self.moduleID, chatID: chatID, revision: revision)
            if let promptID { self.questionDrafts.removeValue(forKey: promptID) }
            return next
        }
    }

    func redo(_ app: AppModel) {
        let revision = workspace.revision
        update(app) { try await app.store.redoMapChange(self.moduleID, revision: revision) }
    }

    func acknowledge(_ app: AppModel, undo: Bool) {
        let revision = workspace.revision
        update(app) { try await app.store.acknowledgeMap(self.moduleID, revision: revision, undo: undo) }
    }
}

struct TopicMapLine: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let controller: TopicController
    let count: Int
    private var topics: [TopicMap.Topic] { controller.workspace.map?.topics.filter { !$0.hidden } ?? [] }
    private var summary: PracticeProgress.Summary {
        PracticeProgress(workspace: controller.workspace, linked: controller.catalog).summary(topics.map(\.id))
    }
    private var subtitle: String {
        if let batch = controller.uploadBatch, batch.inProgress {
            guard batch.phase == .topics else { return "Updates after the last file." }
            if batch.topicIndex > batch.topicCount { return "Sorting your topics." }
            let position = "lecture \(batch.topicIndex) of \(batch.topicCount)."
            return (batch.pause == nil ? "Reading " : "Paused at ") + position
        }
        if controller.generating {
            if controller.scan?.sorting != nil { return "Sorting your topics into themes." }
            return controller.reading.isEmpty ? "Updating your topic map." : "Reading \(controller.reading)."
        }
        guard controller.workspace.map != nil else {
            return count == 0 ? "Starts when you add your first lecture." : "Lectern is building your topic map from your lectures."
        }
        let progress = "\(summary.solid) of \(summary.total) topics solid."
        let evidence = controller.workspace.map?.evidence ?? []
        let exams = controller.workspace.files.filter { $0.kind == .exam }
        let ranked = exams.map { file -> (PracticeFile, Int) in
            let skills = Set(evidence.filter { $0.fileID == file.id }.compactMap(\.partID))
            return (file, topics.filter { $0.visibleSkills.contains { skills.contains($0.id) } }.count)
        }.sorted { $0.1 > $1.1 }
        guard let (exam, tested) = ranked.first, tested > 0 else { return progress }
        return progress + " \(tested) came up in \(exam.name)."
    }

    @ViewBuilder private var deletedMessage: some View {
        Text("You deleted the topic map.").font(Theme.body).foregroundStyle(Theme.quiet)
            .fixedSize(horizontal: false, vertical: true)
        Button("Undo") { controller.restore(app) }.buttonStyle(LinkButtonStyle()).disabled(controller.working)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Topic map").font(Theme.heading(20))
                if controller.workspace.canRestoreMap && !controller.generating {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { deletedMessage }
                        VStack(alignment: .leading, spacing: 2) { deletedMessage }
                    }
                    if count == 0 {
                        Text("Add a lecture to generate a new map.").font(Theme.small).foregroundStyle(Theme.quiet)
                    }
                } else {
                    Text(subtitle).font(.system(size: 13.5)).monospacedDigit().foregroundStyle(Theme.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if controller.generating {
                    Text("\(controller.done) of \(controller.total) lectures read").font(Theme.small).foregroundStyle(Theme.quiet)
                    ProgressBar(value: Double(controller.done), total: Double(controller.total), tone: .ai).frame(maxWidth: 240).padding(.top, 8)
                } else if controller.workspace.map != nil {
                    PracticeBar(summary: summary).frame(maxWidth: 240).padding(.top, 8)
                }
                if let error = controller.error {
                    Text(error).font(Theme.small).foregroundStyle(Theme.bad)
                    if !controller.workspace.canRestoreMap {
                        Button("Try again") { controller.generate(app, selection: controller.workspace.map == nil ? controller.workspace.excluded : nil) }
                            .buttonStyle(LinkButtonStyle()).disabled(controller.working)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if controller.generating {
                Button("Stop") { controller.stop() }.buttonStyle(SecondaryButtonStyle())
            } else if controller.workspace.canRestoreMap && count > 0 {
                Button("Regenerate…") { app.choosingTopicLectures = controller.moduleID }
                    .buttonStyle(SecondaryButtonStyle()).disabled(controller.working)
            } else if controller.workspace.map != nil {
                Button("Open") { app.topicModuleID = controller.moduleID }.buttonStyle(SecondaryButtonStyle())
            }
        }.padding(.horizontal, 28).padding(.vertical, 20)
            .disabled(app.isArchived(controller.moduleID))
            .task(id: controller.scan?.finished) {
                guard let end = controller.scan?.finished else { return }
                if !reduceMotion { try? await Task.sleep(for: .seconds(max(0, 0.9 + end.timeIntervalSinceNow))) }
                if !Task.isCancelled { controller.dismissScan(end) }
            }
    }
}

extension TopicController: ChatAttachmentSource {
    func dragURL(for attachment: ChatAttachment) -> URL? { nil }

    func loadAttachmentPreview(_ attachment: ChatAttachment) async throws -> Data {
        if let file = askFiles.first(where: { $0.metadata == attachment }) { return file.data }
        for files in sentFiles.values {
            if let file = files.first(where: { $0.metadata == attachment }) { return file.data }
        }
        throw LibraryError.invalid("This temporary attachment is no longer available.")
    }
}
