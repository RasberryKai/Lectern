import LecternCore
import SwiftUI
import UniformTypeIdentifiers

struct ModuleView: View {
    @Environment(AppModel.self) private var model
    let moduleID: UUID

    private var allLectures: [LectureRowSummary] { model.lectureRows(in: moduleID) }
    @State private var showArchive = false
    private struct Removal {
        let lecture: LectureRowSummary
        var proposalID: UUID?
    }
    @State private var lectureToRemove: Removal?
    @State private var typeMenuID: UUID?
    @State private var asking = false
    @State private var askingAboutNotes = false
    @State private var notesFocus = 0
    @AppStorage("v2.knowledge.right") private var notesSidebarWidth = 360.0
    @AppStorage("knowledge.moveHintsShown") private var hintsShown = false
    @State private var hintStep = 0
    @State private var freshNoteIDs = Set<UUID>()
    private var showingNotes: Bool { model.notesModuleID == moduleID }
    private func openNotes() {
        model.notesModuleID = moduleID
    }
    private func advanceHint() {
        if hintStep == 2 { askingAboutNotes = true }
        if hintStep < 3 { hintStep += 1 }
        else { hintsShown = true; hintStep = 0 }
    }
    @State private var availableWidth: CGFloat = 0
    @AppStorage("v2.module.right") private var sidebarWidth = 360.0
    private var maximum: CGFloat { max(300, min(680, availableWidth - 560)) }
    private var sidebar: CGFloat { min(sidebarWidth, maximum) }
    private var compact: Bool { availableWidth - (asking ? sidebar : 0) < 640 }

    private var lectures: [LectureRowSummary] { allLectures.filter { !$0.isArchived } }
    private var archivedLectures: [LectureRowSummary] { allLectures.filter(\.isArchived) }
    /// Number of files hovering over the lecture list, 0 when nothing is dragged over it.
    @State private var dropCount = 0
    @State private var otherDropCount = 0
    /// The row under the cursor shows a drop hint. Each PDF creates its own lecture.
    @State private var dropLectureID: UUID?
    @State private var rowFrames: [UUID: CGRect] = [:]
    @State private var emptyRowFrames: [Int: CGRect] = [:]
    @State private var dropSlot: Int?
    @State private var importing = false
    @State private var choosingFiles = false
    @State private var backgroundDropCount = 0
    /// The lecture table needs about 640 points, so practice material moves below it in a narrow window.
    @State private var narrow = false
    private var controller: TopicController { model.topics(moduleID) }

    private var module: Module? { model.module(moduleID) }
    private var progress: ModuleProgress? { model.progress(moduleID) }
    private var archived: Bool { module?.isArchived ?? false }
    private var slots: [LectureSlot] {
        if let progress { return progress.slots }
        guard let module else { return [] }
        let positions = module.resolvedLectureSlots(for: lectures.map(\.id))
        let bySlot = Dictionary(uniqueKeysWithValues: positions.map { ($0.value, $0.key) })
        return (0..<module.plannedLectureCount).map { index in
            LectureSlot(id: .init(moduleID: moduleID, index: index + 1), lectureID: bySlot[index + 1],
                        status: module.slotStatusOverrides[index + 1] ?? .notImported,
                        statusOverride: module.slotStatusOverrides[index + 1])
        }
    }

    var body: some View {
        content
        .onChange(of: controller.startedImport) {
            if model.selection == .module(moduleID), !showingNotes { asking = true }
        }
        .sheet(item: Binding(get: { controller.folderPlan }, set: { controller.folderPlan = $0 })) { plan in
            FolderSheet(controller: controller, plan: plan)
        }
        .overlayPreferenceValue(FileTypeAnchors.self) { anchors in
            if let id = typeMenuID, let anchor = anchors[id],
               let file = controller.workspace.files.first(where: { $0.id == id }) {
                GeometryReader { proxy in
                    let button = proxy[anchor]
                    let height = proxy.size.height
                    ZStack(alignment: .topTrailing) {
                        Color.clear.contentShape(Rectangle()).onTapGesture { typeMenuID = nil }
                        FileTypeMenu(current: file.kind) { type in
                            typeMenuID = nil
                            guard let type, type != .material(file.kind) else { return }
                            asking = true
                            controller.selectType(type, for: file, app: model)
                        }
                        .alignmentGuide(.top) { menu in
                            let above = button.minY - 6 - menu.height
                            return -(above >= 0 ? above : max(0, min(button.maxY + 6, height - menu.height)))
                        }
                        .padding(.trailing, proxy.size.width - button.maxX)
                    }
                }
            }
        }
        .onChange(of: controller.working || controller.generating || archived || showingNotes || model.showSettings) {
            typeMenuID = nil
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
        .task {
            controller.sync(model, rows: allLectures, force: controller.workspace.map == nil)
        }
        .onChange(of: module) { old, new in
            if old?.noteUndoCount != new?.noteUndoCount { freshNoteIDs = [] }
            else if old?.activeNotes != new?.activeNotes {
                updateFreshNotes(old: old?.activeNotes, new: new?.activeNotes)
            }
        }
        .sheet(isPresented: Binding(get: { module?.needsInstructionMove == true }, set: { _ in })) {
            ModuleInstructionMoveSheet(moduleID: moduleID, instructions: module?.instructions ?? "") {
                openNotes()
                if !hintsShown { hintStep = 1 }
            }.interactiveDismissDisabled()
        }
    }

    @ViewBuilder private var content: some View {
        if showingNotes {
            let step: Int? = (hintStep == 1 || hintStep == 2) ? hintStep - 1 : nil
            ModulePage(moduleID: moduleID, title: "What Lectern knows", onBack: {
                askingAboutNotes = false
                hintStep = 0
                model.notesModuleID = nil
            }, asking: $askingAboutNotes, sidebarWidth: $notesSidebarWidth, screenWidth: availableWidth, spacing: 18) {
                EmptyView()
            } content: {
                ModuleNotesView(moduleID: moduleID, messageDraft: controller.askDraft, freshNoteIDs: freshNoteIDs,
                                hintStep: step, onAdvanceHint: advanceHint, narrow: askingAboutNotes) {
                    askingAboutNotes = true
                    notesFocus += 1
                }.id(moduleID)
            } sidebar: {
                askPanel
            }
        } else {
            HStack(spacing: 0) {
                overview
                if asking && !archived {
                    PaneDivider(side: .right, width: sidebar, maximum: maximum, defaultWidth: 360) {
                        sidebarWidth = max(300, $0)
                    } focusChanged: { _ in } collapse: { asking = false }
                        .ignoresSafeArea(.container, edges: .top)
                    askPanel.frame(width: sidebar).ignoresSafeArea(.container, edges: .top)
                }
            }
        }
    }

    private var askPanel: some View {
        let hintAction: (() -> Void)? = hintStep == 3 ? { advanceHint() } : nil
        return TopicAskPanel(controller: controller, map: controller.workspace.conversation, topicID: nil,
                             overview: true, requestRemoval: { requestRemoval($0) }, advanceMoveHint: hintAction, focusRequest: notesFocus)
    }

    private func updateFreshNotes(old: [ModuleNote]?, new: [ModuleNote]?) {
        let previous: [UUID: ModuleNote] = Dictionary(uniqueKeysWithValues: (old ?? []).map { ($0.id, $0) })
        let changed = (new ?? []).filter { previous[$0.id] != $0 }
        freshNoteIDs = Set(changed.map(\.id))
    }

    private func requestRemoval(_ proposal: ModuleProposal) {
        guard proposal.moduleID == moduleID, let row = lectures.first(where: { $0.id == proposal.lectureID }) else {
            controller.moduleChangeError = "The lecture changed. Check the module and ask again."
            return
        }
        lectureToRemove = Removal(lecture: row, proposalID: proposal.id)
    }

    private var overview: some View {
        VStack(spacing: 0) {
            if archived { ReadOnlyBanner() }
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(spacing: 0) {
                        header
                        if !archived { Divider(); nextStep }
                        Divider()
                        let links = AnyLayout(HStackLayout(spacing: 0))
                        links {
                            TopicMapLine(controller: controller, count: lectures.filter { $0.pageCount > 0 }.count)
                            Divider()
                            knowledgeLink
                        }
                    }.panel(padding: 0).clipShape(RoundedRectangle(cornerRadius: Radius.l))
                    if !asking && !archived { ImportPageBlock(controller: controller) { asking = true } }
                    OmissionList(controller: controller, destination: .automatic)
                    if let batch = controller.uploadBatch {
                        ForEach(batch.rows.filter { $0.destination == .automatic && $0.isLecture == nil }) { item in
                            if !allLectures.contains(where: { $0.id == item.id }) && !controller.workspace.files.contains(where: { $0.id == item.id }) {
                                uploadRow(item)
                            }
                        }
                    }
                    let columns = narrow || asking ? AnyLayout(VStackLayout(alignment: .leading, spacing: 24))
                                         : AnyLayout(HStackLayout(alignment: .top, spacing: 24))
                    columns {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                Text("Lectures").font(Theme.heading(20)).fixedSize()
                                if let progress {
                                    Text("\(progress.cardMakingDoneCount) of \(progress.totals.plannedLectureCount) done" +
                                         (progress.totals.reviewCardCount > 0 ? " · \(progress.totals.reviewCardCount) cards to review" : ""))
                                        .font(Theme.body).foregroundStyle(Theme.quiet).lineLimit(1)
                                }
                                Spacer()
                                if !archived {
                                    Button("Add lectures") { choosingFiles = true }
                                        .buttonStyle(SecondaryButtonStyle()).disabled(importing)
                                }
                            }
                            if !slots.isEmpty { numberedSlots }
                            table
                            if let error = controller.lectureUploadError {
                                Text(error).font(Theme.body).foregroundStyle(Theme.bad)
                            }
                            lectureArchive
                        }
                        .contentShape(Rectangle())
                        .onDrop(of: [.fileURL], delegate: PDFDropDelegate(count: $dropCount, lectureID: .constant(nil), slot: .constant(nil),
                            enabled: !archived,
                            lectureAt: { _ in nil }, slotAt: { _ in nil }) { urls, _, _ in
                            addFiles(urls)
                        })
                        PracticeMaterialBox(moduleID: moduleID, controller: controller, archived: archived,
                                            onFileAction: { asking = true }, showTypes: { typeMenuID = $0 },
                                            otherDropCount: $otherDropCount, lectureDropCount: dropCount)
                            .frame(width: narrow || asking ? nil : 316)
                    }
                }
                .frame(maxWidth: 1160)
                .onGeometryChange(for: Bool.self) { $0.size.width < 948 } action: { narrow = $0 }
                .padding(.horizontal, compact ? 20 : 40).padding(.vertical, 32)
                .frame(maxWidth: .infinity)
            }
        }
        .alert("Remove lecture?", isPresented: Binding(
            get: { lectureToRemove != nil },
            set: { if !$0 { lectureToRemove = nil } }
        ), presenting: lectureToRemove) { target in
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("Remove", role: .destructive) {
                if let id = target.proposalID {
                    controller.applyModuleChange(model, id: id, confirmedRemoval: target.lecture.id)
                } else {
                    Task { await model.removeLecture(LectureRef(moduleID: moduleID, lectureID: target.lecture.id)) }
                }
            }
        } message: { target in
            Text("“\(target.lecture.name)” and its imported slides, flashcards, and notes will be removed from Lectern. This can’t be undone.")
        }
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.pdf, .folder], allowsMultipleSelection: true) { result in
            do { addFiles(try result.get()) }
            catch { controller.lectureUploadError = error.localizedDescription }
        }
        .onDrop(of: [.fileURL], delegate: PDFDropDelegate(count: $backgroundDropCount, lectureID: .constant(nil), slot: .constant(nil),
                                                        enabled: !archived, lectureAt: { _ in nil }, slotAt: { _ in nil }) { urls, _, _ in
            controller.addFiles(urls, to: .automatic, app: model)
        })
    }

    // MARK: Header

    @ViewBuilder private var header: some View {
        if let module {
            ModuleHeader(name: module.name, exam: Format.examLine(module.examDate, now: model.studyNow),
                         look: module.look, pace: compact ? nil : progress?.cardMakingPaceCaption(now: model.studyNow), compact: compact, asking: archived ? nil : $asking) {
                model.settingsModuleID = moduleID
            }
        }
    }

    private var knowledgeLink: some View {
        let count = module?.activeNotes.count ?? 0
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("What Lectern knows").font(Theme.heading(20))
                Text(count == 0 ? "Only your slides so far. You can tell it more about the exam and your cards."
                     : "\(Format.count(count, "note")) about your exam and how you learn.")
                    .font(Theme.body).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button(count == 0 && !archived ? "Tell Lectern" : "Open", action: openNotes)
                .buttonStyle(SecondaryButtonStyle())
        }.padding(.horizontal, 28).padding(.vertical, 20)
    }

    private struct NextStep {
        var title: String
        var reason: String
        var action: () -> Void
    }

    private var recommendation: NextStep {
        let nextLecture = slots.compactMap { slot -> (LectureRowSummary, Int)? in
            guard let row = lectures.first(where: { $0.id == slot.lectureID }), row.pageCount > 0,
                  row.progress.status.cardMakingStatus != .done else { return nil }
            return (row, slot.id.index)
        }.first
        let map = controller.workspace.map
        let topics = map?.topics.filter { !$0.hidden } ?? []
        let practiced = Set(controller.workspace.practice?.goodSessions.keys.map { $0 } ?? [])
        let eligible = topics.filter { topic in
            guard let module else { return false }
            return !controller.catalog.targets(in: .topic(topic.id), workspace: controller.workspace, module: module).isEmpty
        }
        let unpracticedExam = eligible.filter { topic in
            !topic.visibleSkills.contains { practiced.contains($0.id) } && !examQuestions(topic).isEmpty
        }.sorted { lhs, rhs in
            let a = examQuestions(lhs), b = examQuestions(rhs)
            let left = a.reduce(0) { $0 + ($1.question.marks ?? 1) }, right = b.reduce(0) { $0 + ($1.question.marks ?? 1) }
            return left == right ? a.count > b.count : left > right
        }.first
        let lectureExam = nextLecture.map { row, _ in
            topics.filter { $0.lectures.contains { $0.id == row.id } }.flatMap { examQuestions($0) }
        } ?? []
        if let topic = unpracticedExam, nextLecture == nil || lectureExam.isEmpty {
            let evidence = examQuestions(topic)
            let source = evidence.first?.file.name ?? "an old exam"
            let marks = evidence.filter { $0.file.id == evidence.first?.file.id }.compactMap { $0.question.marks }
            let knownMarks = !marks.isEmpty && marks.count == evidence.filter { $0.file.id == evidence.first?.file.id }.count
            let why = knownMarks ? "Questions on it carry \(marks.reduce(0, +)) marks in \(source), and you haven’t practised it yet."
                                 : "It came up in \(source), and you haven’t practised it yet."
            return NextStep(title: "Practise \(topic.title)", reason: why) {
                model.pendingPracticeTopicID = topic.id
                model.topicModuleID = moduleID
            }
        }
        if let (lecture, slot) = nextLecture {
            let name = Format.lectureName(lecture.name, slotNumber: slot)
            let review = lecture.progress.status.cardMakingStatus == .toReview
            let reason = lectureReason(lecture, reviewing: review)
            let exam = lectureExam.first.map { " It came up in \($0.file.name)." } ?? ""
            return NextStep(title: review ? "Review lecture \(name)" : "Learn lecture \(name)", reason: reason + exam) {
                model.openLecture(LectureRef(moduleID: moduleID, lectureID: lecture.id), mode: review ? .review : .prepare)
            }
        }
        let mastery = PracticeProgress(workspace: controller.workspace, linked: controller.catalog)
        if let topic = eligible.first(where: { mastery.levels[$0.id] != .solid }) {
            return NextStep(title: "Practise \(topic.title)", reason: "Practise this topic to make it solid.") {
                model.pendingPracticeTopicID = topic.id
                model.topicModuleID = moduleID
            }
        }
        if lectures.isEmpty || slots.contains(where: { $0.lectureID == nil && $0.status != .done }) {
            return NextStep(title: "Add your next lecture", reason: "Lectern reads the file, updates your topics and tells you what to do next.") {
                asking = true; choosingFiles = true
            }
        }
        return NextStep(title: "Keep your topics solid", reason: "Your lectures are ready. Practise what you’ve learned.") {
            model.topicModuleID = moduleID
        }
    }

    private func lectureReason(_ lecture: LectureRowSummary, reviewing: Bool) -> String {
        if reviewing {
            return lecture.progress.reviewCardCount > 0 ? "\(Format.count(lecture.progress.reviewCardCount, "card")) ready to review." : "Review this lecture’s cards."
        }
        if lecture.activeCardCount == 0 { return "You have no cards for it yet." }
        guard let reason = lecture.progress.preparationReasons.first else { return "Continue preparing this lecture." }
        switch reason {
        case .selectSlides: return "Select the slides you want to learn."
        case .generateMissingCoverage(let pages): return "\(Format.count(pages.count, "selected slide")) still need cards."
        case .generateMoreCards: return "Some selected slides need more cards."
        case .waitingForJobs: return "Cards are still being written."
        case .addCards: return "Add cards for this lecture."
        }
    }

    private func examQuestions(_ topic: TopicMap.Topic) -> [(file: PracticeFile, question: PracticeFile.Question)] {
        let skills = Set(topic.visibleSkills.map(\.id))
        var seen = Set<String>()
        return (controller.workspace.map?.evidence ?? []).compactMap { item in
            guard let id = item.partID, skills.contains(id),
                  let file = controller.workspace.files.first(where: { $0.id == item.fileID && $0.kind == .exam }),
                  file.questions.indices.contains(item.question - 1),
                  seen.insert("\(file.id):\(item.question)").inserted else { return nil }
            return (file, file.questions[item.question - 1])
        }
    }

    private var nextStep: some View {
        let step = recommendation
        return HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 4) {
                Text(step.title).font(Theme.heading(20)).foregroundStyle(Theme.ink)
                Text(step.reason).font(.system(size: 13.5)).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button("Start", action: step.action).buttonStyle(PrimaryButtonStyle(size: .lg)).disabled(controller.working)
        }.padding(.horizontal, 28).padding(.top, 20).padding(.bottom, 22)
    }

    private var numberedSlots: some View {
        GeometryReader { geometry in
            let count = CGFloat(max(1, slots.count))
            let many = count > 20
            let gap = many ? 3.0 : 6.0
            let slotWidth = min(96, max(many ? 5 : 34, (geometry.size.width - (count - 1) * gap) / count))
            ScrollView(.horizontal) {
                LazyHStack(spacing: gap) {
                    ForEach(slots) { slot in
                        let status = slot.status.cardMakingStatus
                        Button {
                            if let id = slot.lectureID {
                                if let lecture = progress?.lectures.first(where: { $0.id == id }) {
                                    LectureDestination.open(lecture, in: moduleID, model: model)
                                } else { model.openLecture(LectureRef(moduleID: moduleID, lectureID: id), mode: nil) }
                            } else { openSlot(slot) }
                        } label: {
                            Text(many ? "" : String(format: "%02d", slot.id.index)).font(Theme.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(slotTextColor(status))
                                .padding(.leading, many ? 0 : 8).padding(.bottom, many ? 0 : 6)
                                .frame(width: slotWidth, height: 44, alignment: .bottomLeading)
                                .background(status == .notImported ? Theme.surface : Theme.stage(status),
                                            in: RoundedRectangle(cornerRadius: Radius.s))
                                .overlay(RoundedRectangle(cornerRadius: Radius.s).strokeBorder(status == .notImported ? Theme.borderStrong : .clear))
                        }
                        .buttonStyle(.plain).disabled(archived && slot.lectureID == nil)
                        .contentShape(Rectangle())
                        .onDrop(of: [.fileURL], delegate: PDFDropDelegate(count: $dropCount, lectureID: .constant(nil), slot: .constant(nil),
                                                                        enabled: !archived, lectureAt: { _ in nil },
                                                                        slotAt: { _ in slot.lectureID == nil ? slot.id.index : nil }) { urls, _, destination in
                            addFiles(urls, slot: destination)
                        })
                        .help(slotHelp(slot)).accessibilityLabel(slotHelp(slot))
                        .contextMenu {
                            if let lecture = allLectures.first(where: { $0.id == slot.lectureID }) {
                                LecturePDFExportMenu(lecture: lecture)
                                if !archived {
                                    Divider()
                                    Button("Remove Lecture…", role: .destructive) { lectureToRemove = Removal(lecture: lecture) }
                                        .disabled(controller.uploadBatch?.pending.contains { $0.id == lecture.id } == true)
                                }
                            }
                            if !archived {
                                LectureStatusOptions(current: slot.statusOverride?.cardMakingStatus) { status in
                                    Task {
                                        if let lectureID = slot.lectureID {
                                            await model.setLectureStatus(status, for: LectureRef(moduleID: moduleID, lectureID: lectureID))
                                        } else { await model.setEmptySlotStatus(status, for: slot.id) }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .frame(height: 44)
        .accessibilityLabel("Lecture slots")
    }

    private func slotTextColor(_ status: LectureProgressStatus) -> Color {
        switch status {
        case .done, .toExport: Theme.onAccent
        case .toReview: Theme.onStageToReview
        case .preparing: Theme.onStagePreparing
        case .notImported: Theme.quiet
        }
    }

    private func slotHelp(_ slot: LectureSlot) -> String {
        let name = "Lecture \(String(format: "%02d", slot.id.index))"
        return "\(name) · \(Format.statusLabel(slot.status.cardMakingStatus))\(slot.statusOverride == nil ? "" : " · Manual")"
    }

    // MARK: Table

    private var table: some View {
        // Lectures already have real slots by the time the import is visible.
        // Keep the drop target in place while dragging across the table.
        let visible = slots.filter { $0.lectureID != nil || $0.statusOverride != nil }
        return LazyVStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Lecture").frame(maxWidth: .infinity, alignment: .leading)
                if !compact {
                    Text("Slides").frame(width: 48, alignment: .leading)
                    Text("Cards").frame(width: 92, alignment: .leading)
                }
                Text("Progress").frame(width: 148, alignment: .leading)
                Color.clear.frame(width: 76, height: 1)
            }
            .eyebrow()
            .padding(.horizontal, 20).frame(height: 36)
            Divider().overlay(Theme.border)
            ForEach(visible) { slot in
                if let lectureID = slot.lectureID, let lecture = lectures.first(where: { $0.id == lectureID }) {
                    LectureRow(slotNumber: slot.id.index, lecture: lecture, compact: compact,
                               progress: progress?.lectures.first { $0.lectureID == lecture.id }, archived: archived,
                               reading: controller.readingFile?.fileID == lecture.id, controller: controller) { mode in
                        model.openLecture(LectureRef(moduleID: moduleID, lectureID: lecture.id), mode: mode)
                    } remove: {
                        lectureToRemove = Removal(lecture: lecture)
                    } changeType: { kind in
                        asking = true
                        controller.makeOther(lecture, kind: kind, app: model)
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("lectureTable")) } action: { rowFrames[lecture.id] = $0 }
                    .onDisappear { rowFrames[lecture.id] = nil }
                    Divider().overlay(Theme.border)
                } else if slot.lectureID == nil {
                    emptySlotRow(slot)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("lectureTable")) } action: { emptyRowFrames[slot.id.index] = $0 }
                        .onDisappear { emptyRowFrames[slot.id.index] = nil }
                    Divider().overlay(Theme.border)
                }
            }
            if dropCount > 0 || otherDropCount > 0 {
                let numbers = freeNumbers(module, from: dropSlot, count: dropCount)
                let title = PDFDropDelegate.folderTitle(count: dropCount) ?? (dropCount == 1 ? "Drop to add lecture " + numbers :
                    "Drop to add " + Format.count(dropCount, "lecture") + ", " + numbers)
                ImportDropBox(active: dropCount > 0, title: dropCount > 0 ? title : "Lectures",
                              detail: "You go through them and make cards")
                    .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 10)
            } else if !archived {
                OmissionList(controller: controller, destination: .lecture)
                Text("Drop lectures here, one PDF each or a whole folder").font(Theme.body).foregroundStyle(Theme.quiet)
                    .padding(.horizontal, 20).frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.l))
        .overlay(RoundedRectangle(cornerRadius: Radius.l).strokeBorder(Theme.border, lineWidth: 1))
        .contentShape(Rectangle())
        .coordinateSpace(.named("lectureTable"))
        .onDrop(of: [.fileURL], delegate: PDFDropDelegate(count: $dropCount, lectureID: $dropLectureID, slot: $dropSlot, enabled: !archived,
                                                          lectureAt: lectureAccepting, slotAt: { point in
            emptyRowFrames.first { $0.value.contains(point) }?.key
        }) { urls, _, slot in
            addFiles(urls, slot: slot)
        })
    }

    private func uploadRow(_ item: ImportBatch.Item) -> some View {
        let active = controller.readingID == item.id
        return HStack(spacing: 12) {
            LectureRowTitle(name: item.name).frame(maxWidth: .infinity, alignment: .leading)
            if let error = item.failure { Text("Not read").font(Theme.small).foregroundStyle(Theme.bad).help(error) }
            else if active && controller.uploadBatch?.pause == nil {
                ProgressBar(value: model.imports.fraction, total: 1, tone: .ai, importing: true).frame(maxWidth: 150)
            } else { Text(active ? "Paused" : "Queued").font(Theme.small).foregroundStyle(Theme.quiet) }
            ImportRowAction(controller: controller, item: item, hovering: true)
        }.padding(.horizontal, 20).frame(height: 46)
    }

    private func addFiles(_ urls: [URL], slot: Int? = nil) {
        guard !archived, !urls.isEmpty else { return }
        controller.addFiles(urls, to: .lecture, app: model, slot: slot)
    }

    /// An imported lecture row under `point` that can take PDFs.
    private func lectureAccepting(_ point: CGPoint) -> UUID? {
        lectures.first { rowFrames[$0.id]?.contains(point) == true }?.id
    }

    @ViewBuilder private var lectureArchive: some View {
        if !archivedLectures.isEmpty {
            DisclosureGroup(isExpanded: $showArchive) {
                ForEach(archivedLectures) { lecture in
                    HStack {
                        Text(lecture.name)
                        Spacer()
                        Button("Restore") { restoreLegacyLecture(lecture) }
                            .buttonStyle(LinkButtonStyle())
                            .disabled(archived)
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                    .contextMenu { LecturePDFExportMenu(lecture: lecture) }
                }
            } label: {
                Text("Previously archived lectures (\(archivedLectures.count))")
            }
        }
    }

    private func restoreLegacyLecture(_ lecture: LectureRowSummary) {
        Task {
            await model.perform {
                try await model.store.setLectureArchived(moduleID: moduleID, lectureID: lecture.id, archived: false)
                try await model.reloadNow()
            }
        }
    }

    private func openSlot(_ slot: LectureSlot) {
        guard !archived, !importing else { return }
        importing = true
        Task {
            defer { importing = false }
            do {
                let lecture = try await model.store.createLecture(Lecture(moduleID: moduleID, name: ""), slot: slot.id.index)
                try await model.reloadNow()
                model.openLecture(LectureRef(moduleID: moduleID, lectureID: lecture.id), mode: .review)
            } catch { model.errorMessage = error.localizedDescription }
        }
    }

    private func emptySlotRow(_ slot: LectureSlot) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Text(String(format: "%02d", slot.id.index)).font(.system(size: 13, weight: .semibold))
                Text("Not imported").italic().foregroundStyle(Theme.quiet)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(slot.statusOverride.map { "\(Format.statusLabel($0.cardMakingStatus)) · Manual" } ?? "Drop a PDF on this row")
                .font(Theme.small).foregroundStyle(Theme.quiet)
            Button("Open") { openSlot(slot) }
                .buttonStyle(SecondaryButtonStyle(size: .sm)).disabled(archived || importing)
                .frame(width: 76, alignment: .trailing)
        }
        .font(Theme.body)
        .padding(.horizontal, 20).frame(height: 46)
        .background(dropSlot == slot.id.index && dropCount > 0 ? Theme.goodWash : Color.clear)
    }


}

/// Preserve provider order and the empty slot selected at drop time.
struct PDFDropDelegate: DropDelegate {
    @Binding var count: Int
    /// Used for the hover highlight on an occupied row.
    @Binding var lectureID: UUID?
    @Binding var slot: Int?
    let enabled: Bool
    let lectureAt: (CGPoint) -> UUID?
    let slotAt: (CGPoint) -> Int?
    /// The dropped files, hovered lecture, and empty target slot.
    let perform: ([URL], UUID?, Int?) -> Void

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL]) }
    func dropEntered(info: DropInfo) {
        guard enabled else { return }
        count = info.itemProviders(for: [.fileURL]).count
        lectureID = lectureAt(info.location)
        slot = slotAt(info.location)
    }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        if enabled {
            let hovered = lectureAt(info.location)
            if hovered != lectureID { lectureID = hovered }
            let hoveredSlot = slotAt(info.location)
            if hoveredSlot != slot { slot = hoveredSlot }
        }
        return DropProposal(operation: enabled ? .copy : .forbidden)
    }
    func dropExited(info: DropInfo) { count = 0; lectureID = nil; slot = nil }

    func performDrop(info: DropInfo) -> Bool {
        let target = lectureAt(info.location)
        let targetSlot = slotAt(info.location)
        count = 0; lectureID = nil; slot = nil
        guard enabled else { return false }
        let providers = info.itemProviders(for: [.fileURL])
        Task {
            let urls = await Self.urls(from: providers)
            if !urls.isEmpty { perform(urls, target, targetSlot) }
        }
        return true
    }

    @MainActor static func folderTitle(count: Int) -> String? {
        guard count == 1, let url = (NSPasteboard(name: .drag).readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL])?.first, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
        return "Drop to add the folder “\(url.lastPathComponent)”"
    }

    static func urls(from providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []
        for provider in providers {
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
            }
            if let url, url.isFileURL {
                urls.append(url)
            } else {
                let data: Data? = await withCheckedContinuation { continuation in
                    _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                        continuation.resume(returning: data)
                    }
                }
                if let data, let file = URL(dataRepresentation: data, relativeTo: nil), file.isFileURL {
                    urls.append(file)
                }
            }
        }
        return urls
    }
}

struct LectureRowTitle: View {
    let name: String

    var body: some View {
        Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
    }
}

private struct LectureRow: View {
    @Environment(AppModel.self) private var model
    let slotNumber: Int
    let lecture: LectureRowSummary
    let compact: Bool
    let progress: LectureProgress?
    let archived: Bool
    var reading = false
    let controller: TopicController
    @State private var hovering = false
    private var batchItem: ImportBatch.Item? {
        controller.uploadBatch?.rows.first { $0.id == lecture.id && $0.stage != .done }
    }
    let open: (LectureMode?) -> Void
    let remove: () -> Void
    let changeType: (PracticeFile.Kind) -> Void

    private var ref: LectureRef { LectureRef(moduleID: lecture.moduleID, lectureID: lecture.id) }

    private var cardCount: String {
        if lecture.activeCardCount == 0 { return "No cards yet" }
        let remaining = lecture.activeCardCount - lecture.approvedCardCount
        return remaining > 0 ? "\(remaining) to review" : Format.count(lecture.activeCardCount, "card")
    }

    var body: some View {
        HStack(spacing: 12) {
            Button { open(nil) } label: {
                HStack(spacing: 10) {
                    Text(String(format: "%02d", slotNumber)).fontWeight(.semibold).monospacedDigit()
                    if !lecture.name.isEmpty { Text(lecture.name).lineLimit(1) }
                }
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !compact {
                Text(lecture.pageCount > 0 ? "\(lecture.pageCount)" : "No slides")
                    .foregroundStyle(Theme.quiet).frame(width: 48, alignment: .leading)
                Text(cardCount).foregroundStyle(Theme.quiet).frame(width: 92, alignment: .leading)
            }
            status.frame(width: 148, alignment: .leading)
            rowAction.frame(width: 76, alignment: .trailing)
        }
        .font(Theme.body)
        .padding(.horizontal, 20).frame(height: 46)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Open in Prepare") { open(.prepare) }.disabled(lecture.pageCount == 0)
            Button("Open in Review") { open(.review) }
            Button("Rename presentation…") {
                model.renamingLecture = LectureRef(moduleID: lecture.moduleID, lectureID: lecture.id)
            }.disabled(archived)
            Button("Move lecture…") { model.movingLecture = ref }.disabled(archived || batchItem != nil)
            Button("Edit PDFs…") { Task { await model.openPDFEditor(for: ref) } }
                .disabled(archived)
            if !archived, let progress {
                Menu("Lecture status") {
                    LectureStatusOptions(current: progress.statusOverride?.cardMakingStatus) { status in
                        Task { await model.setLectureStatus(status, for: ref) }
                    }
                }
            }
            if !archived && lecture.activeCardCount == 0 {
                Menu("File type") {
                    Label("Lecture", systemImage: "checkmark")
                    Button("Old exam") { changeType(.exam) }
                    Button("Exercises") { changeType(.exercises) }
                    Button("Background") { changeType(.other) }
                }.disabled(reading || batchItem != nil)
            }
            Divider()
            LecturePDFExportMenu(lecture: lecture)
            Button("Export Lecture Backup…") { exportBackup() }
            Divider()
            Button("Remove Lecture…", role: .destructive, action: remove).disabled(archived || (batchItem != nil && batchItem?.failure == nil))
        }
    }

    @ViewBuilder private var rowAction: some View {
        if reading { Text("Reading").font(Theme.small).foregroundStyle(Theme.quiet) }
        else {
        let button = Button(progress.map { LectureDestination.label($0.status) } ?? "Open") {
            if let progress { LectureDestination.open(progress, in: lecture.moduleID, model: model) }
            else { open(nil) }
        }
        button.buttonStyle(SecondaryButtonStyle(size: .sm))
        }
    }

    @ViewBuilder private var status: some View {
        let count = lecture.runningGenerationIDs.filter { !model.unpersistedJobFailures.contains($0) }.count
        if let item = batchItem {
            HStack(spacing: 6) {
                if item.failure != nil { Text("Not read").font(Theme.small.weight(.medium)).foregroundStyle(Theme.bad) }
                else if item.id == controller.readingID {
                    if controller.uploadBatch?.pause != nil { Text("Paused").font(Theme.small).foregroundStyle(Theme.quiet) }
                    else { ProgressBar(value: model.imports.fraction, total: 1, tone: .ai, importing: true).frame(maxWidth: 150) }
                } else { Text("Queued").font(Theme.small).foregroundStyle(Theme.quiet) }
                ImportRowAction(controller: controller, item: item, hovering: hovering)
            }
        } else if reading {
            ModuleReadingBar().frame(maxWidth: 150)
        } else if count > 0 {
            HStack(spacing: 6) {
                SketchGlyph().accessibilityHidden(true)
                Text(count == 1 ? "Writing cards" : "Writing cards · \(count)").font(Theme.small).foregroundStyle(Theme.quiet)
            }
        } else if let progress {
            let label = Format.statusLabel(progress.status.cardMakingStatus)
            LectureSteps(status: progress.status)
                .help(progress.statusOverride == nil ? label : "\(label) · Manual")
        } else { Text(archived ? "Archived" : "—").foregroundStyle(Theme.quiet) }
    }

    private func exportBackup() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(lecture.name).lectern-lecture.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do { try await model.store.exportBackup(moduleID: lecture.moduleID, lectureID: lecture.id, to: url) }
            catch { model.errorMessage = error.localizedDescription }
        }
    }
}

struct LecturePDFExportMenu: View {
    @Environment(AppModel.self) private var model
    let ref: LectureRef
    let name: String
    let pageCount: Int

    init(lecture: Lecture) {
        self.init(moduleID: lecture.moduleID, lectureID: lecture.id, name: lecture.name, pageCount: lecture.pageCount)
    }

    init(lecture: LectureRowSummary) {
        self.init(moduleID: lecture.moduleID, lectureID: lecture.id, name: lecture.name, pageCount: lecture.pageCount)
    }

    private init(moduleID: UUID, lectureID: UUID, name: String, pageCount: Int) {
        ref = LectureRef(moduleID: moduleID, lectureID: lectureID)
        self.name = name
        self.pageCount = pageCount
    }

    var body: some View {
        Menu("Export as PDF") {
            Button("Without Notes…") { Task { await model.exportLecturePDF(ref, named: name, includeNotes: false) } }
            Button("With Notes…") { Task { await model.exportLecturePDF(ref, named: name, includeNotes: true) } }
        }
        .disabled(pageCount == 0)
    }
}

struct MoveLectureSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let ref: LectureRef
    @State private var module: Module?
    @State private var name = ""
    @State private var destination = ""
    @State private var error: String?
    @State private var saving = false
    @FocusState private var destinationFocused: Bool

    private var slot: Int? { Int(destination.trimmingCharacters(in: .whitespacesAndNewlines)) }
    private var currentSlot: Int? { module?.lectureSlots[ref.lectureID] }
    private var validation: String? {
        guard let module else { return nil }
        guard let slot, (1...Module.maximumPlannedLectureCount).contains(slot) else {
            return "Enter a whole number from 1 to \(Module.maximumPlannedLectureCount)."
        }
        if slot == currentSlot { return "This presentation is already Lecture \(slot)." }
        if module.lectureSlots.values.contains(slot) { return "Lecture \(slot) already has a presentation. Choose an empty slot." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Move lecture").font(Theme.heading(26))
            if let currentSlot {
                Text(Format.lectureTitle(index: currentSlot - 1, name: name))
                    .font(Theme.body).foregroundStyle(Theme.quiet).lineLimit(2)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("New lecture number").font(.system(size: 13, weight: .semibold))
                TextField("e.g. 5", text: $destination)
                    .textFieldStyle(.plain).lecternField(size: .md, focus: $destinationFocused)
                    .accessibilityLabel("New lecture number").onSubmit(save)
            }
            Text("Slides, notes, cards, chats, history and status move together. The old slot becomes empty; other lectures keep their numbers.")
                .font(Theme.body).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
            if let module, let slot, validation == nil {
                if slot > module.plannedLectureCount {
                    Text("The module plan will expand to \(slot) lectures.")
                        .font(Theme.small).foregroundStyle(Theme.quiet)
                }
                if let status = module.slotStatusOverrides[slot] {
                    Text("Replaces Lecture \(slot)'s manual “\(Format.statusLabel(status))” status with this lecture's status.")
                        .font(Theme.small).foregroundStyle(Theme.amber)
                }
            }
            if !destination.isEmpty, let validation {
                Text(validation).font(Theme.small).foregroundStyle(Theme.quiet)
            }
            if let error { ErrorBanner(message: error) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Move", action: save)
                    .buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                    .disabled(module == nil || saving || validation != nil)
            }
        }
        .padding(28).frame(width: 480).background(Theme.surface)
        .disabled(saving).interactiveDismissDisabled(saving)
        .task {
            do {
                module = try await model.store.loadModule(moduleID: ref.moduleID)
                name = try await model.store.loadLecture(moduleID: ref.moduleID, lectureID: ref.lectureID).name
                destinationFocused = true
            } catch { self.error = error.localizedDescription }
        }
    }

    private func save() {
        guard !saving, module != nil, validation == nil, let slot else { return }
        saving = true
        Task {
            do {
                try await model.moveLecture(ref, toSlot: slot)
                dismiss()
            } catch { self.error = error.localizedDescription }
            saving = false
        }
    }
}

struct RenameLectureSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let ref: LectureRef
    @State private var name = ""
    @State private var error: String?
    @State private var saving = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Rename presentation").font(Theme.heading(26))
            TextField("Presentation name", text: $name)
                .textFieldStyle(.plain).lecternField(size: .md, focus: $nameFocused)
                .onSubmit(save)
            if let error { ErrorBanner(message: error) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                    .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(28).frame(width: 440)
        .background(Theme.surface)
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .task {
            do {
                name = try await model.store.loadLecture(moduleID: ref.moduleID, lectureID: ref.lectureID).name
                nameFocused = true
            } catch { self.error = error.localizedDescription }
        }
    }

    private func save() {
        guard !saving, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        saving = true
        Task {
            do {
                try await model.renameLecture(ref, name: name)
                dismiss()
            } catch { self.error = error.localizedDescription }
            saving = false
        }
    }
}
