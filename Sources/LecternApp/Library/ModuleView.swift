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
    @State private var asking = false
    @AppStorage("knowledge.moveHintsShown") private var hintsShown = false
    @State private var hintStep = 0
    @State private var freshNoteIDs = Set<UUID>()
    private var showingNotes: Bool { model.notesModuleID == moduleID }
    private func openNotes() {
        model.notesModuleID = moduleID
        asking = true
    }
    private func advanceHint() {
        if hintStep < 3 { hintStep += 1 }
        else { hintsShown = true; hintStep = 0 }
    }
    @State private var availableWidth: CGFloat = 0
    @AppStorage("v2.module.right") private var sidebarWidth = 360.0
    private var maximum: CGFloat { max(300, min(680, availableWidth - 560)) }
    private var sidebar: CGFloat { min(sidebarWidth, maximum) }
    private var compact: Bool { asking && availableWidth - sidebar < 740 }

    private var lectures: [LectureRowSummary] { allLectures.filter { !$0.isArchived } }
    private var archivedLectures: [LectureRowSummary] { allLectures.filter(\.isArchived) }
    @State private var showAll = false
    /// Number of files hovering over the lecture list, 0 when nothing is dragged over it.
    @State private var dropCount = 0
    /// The lecture under the cursor while dropping: the files are added to it instead of becoming a new lecture.
    @State private var dropLectureID: UUID?
    @State private var rowFrames: [UUID: CGRect] = [:]
    @State private var emptyRowFrames: [Int: CGRect] = [:]
    @State private var dropSlot: Int?
    @State private var importing = false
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
        HStack(spacing: 0) {
            if showingNotes {
                ModuleNotesView(moduleID: moduleID, messageDraft: controller.askDraft, freshNoteIDs: freshNoteIDs,
                                onBack: { model.notesModuleID = nil; hintStep = 0 }, onAsk: { asking.toggle() })
                    .overlay(alignment: .topLeading) {
                        if hintStep == 1 || hintStep == 2 {
                            ModuleMoveHint(step: hintStep - 1, onNext: advanceHint)
                                .padding(.top, hintStep == 1 ? 155 : 225).padding(.leading, 48)
                        }
                    }
            } else { overview }
            if asking && !archived {
                PaneDivider(side: .right, width: sidebar, maximum: maximum, defaultWidth: 360) {
                    sidebarWidth = max(300, $0)
                } focusChanged: { _ in
                } collapse: { asking = false }
                .ignoresSafeArea(.container, edges: .top)
                // The traffic lights sit over the library sidebar. Only the right pane
                // should extend into the hidden title bar, leaving the overview in place.
                TopicAskPanel(controller: controller, map: controller.workspace.conversation, topicID: nil,
                              overview: true, requestRemoval: requestRemoval)
                    .frame(width: sidebar)
                    .overlay(alignment: .bottom) {
                        if hintStep == 3 {
                            ModuleMoveHint(step: 2, onNext: advanceHint).padding(.bottom, 110)
                        }
                    }
                    .ignoresSafeArea(.container, edges: .top)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
        .task {
            controller.sync(model, rows: allLectures)
            if showingNotes { asking = true }
        }
        .onChange(of: model.notesModuleID) { _, id in if id == moduleID { asking = true } }
        .onChange(of: module?.activeNotes.map(\.id)) { old, new in
            freshNoteIDs = Set(new ?? []).subtracting(old ?? [])
        }
        .sheet(isPresented: Binding(get: { module?.needsInstructionMove == true }, set: { _ in })) {
            ModuleInstructionMoveSheet(moduleID: moduleID, instructions: module?.instructions ?? "") {
                openNotes()
                if !hintsShown { hintStep = 1 }
            }.interactiveDismissDisabled()
        }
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
                        Divider()
                        let links = narrow ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
                        links {
                            TopicMapLine(controller: controller, count: lectures.filter { $0.pageCount > 0 }.count)
                            Divider()
                            knowledgeLink
                        }
                    }.panel(padding: 0).clipShape(RoundedRectangle(cornerRadius: Radius.l))
                    let columns = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 24))
                                         : AnyLayout(HStackLayout(alignment: .top, spacing: 24))
                    columns {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                Text("Lectures").font(Theme.heading(20)).fixedSize()
                                Spacer()
                            }
                            if !slots.isEmpty { numberedSlots }
                            table
                            lectureArchive
                        }
                        PracticeMaterialBox(moduleID: moduleID, controller: controller, archived: archived)
                            .frame(width: narrow ? nil : 316)
                    }
                }
                .onGeometryChange(for: Bool.self) { $0.size.width < 980 } action: { narrow = $0 }
                .padding(.horizontal, compact ? 20 : 40).padding(.vertical, 32)
                .frame(maxWidth: .infinity, alignment: .leading)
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

    private var numberedSlots: some View {
        GeometryReader { geometry in
            let count = CGFloat(max(1, slots.count))
            let slotWidth = min(96, max(34, (geometry.size.width - (count - 1) * 6) / count))
            ScrollView(.horizontal) {
                LazyHStack(spacing: 6) {
                    ForEach(slots) { slot in
                        let status = slot.status.cardMakingStatus
                        Button {
                            if let id = slot.lectureID {
                                if let lecture = progress?.lectures.first(where: { $0.id == id }) {
                                    LectureDestination.open(lecture, in: moduleID, model: model)
                                } else { model.openLecture(LectureRef(moduleID: moduleID, lectureID: id), mode: nil) }
                            } else { openSlot(slot) }
                        } label: {
                            Text(String(format: "%02d", slot.id.index)).font(Theme.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(slotTextColor(status))
                                .padding(.leading, 8).padding(.bottom, 6)
                                .frame(width: slotWidth, height: 44, alignment: .bottomLeading)
                                .background(status == .notImported ? Theme.surface : Theme.stage(status),
                                            in: RoundedRectangle(cornerRadius: Radius.s))
                                .overlay(RoundedRectangle(cornerRadius: Radius.s).strokeBorder(status == .notImported ? Theme.borderStrong : .clear))
                        }
                        .buttonStyle(.plain).disabled(archived && slot.lectureID == nil)
                        .help(slotHelp(slot)).accessibilityLabel(slotHelp(slot))
                        .contextMenu {
                            if let lecture = allLectures.first(where: { $0.id == slot.lectureID }) {
                                LecturePDFExportMenu(lecture: lecture)
                                if !archived {
                                    Divider()
                                    Button("Remove Lecture…", role: .destructive) { lectureToRemove = Removal(lecture: lecture) }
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
        .frame(height: 48)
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
        let allSlots = slots
        let lastOccupied = allSlots.last { $0.lectureID != nil || $0.statusOverride != nil }?.id.index ?? 0
        // A new module shows only the drop row. The numbered slots above still open any planned lecture.
        let empty = lastOccupied == 0
        let visibleCount = empty ? 0 : showAll ? allSlots.count : min(allSlots.count, lastOccupied + 2)
        return LazyVStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Lecture").frame(maxWidth: .infinity, alignment: .leading)
                if !compact {
                    Text("Slides").frame(width: 52, alignment: .leading)
                    Text("Cards").frame(width: 128, alignment: .leading)
                }
                Text("Progress").frame(width: 176, alignment: .leading)
                Color.clear.frame(width: 80, height: 1)
            }
            .eyebrow()
            .padding(.horizontal, 20).padding(.vertical, 12)
            Divider().overlay(Theme.border)
            ForEach(allSlots.prefix(visibleCount)) { slot in
                if let lectureID = slot.lectureID, let lecture = lectures.first(where: { $0.id == lectureID }) {
                    LectureRow(slotNumber: slot.id.index, lecture: lecture, compact: compact,
                               progress: progress?.lectures.first { $0.lectureID == lecture.id }, archived: archived,
                               dropCount: dropLectureID == lecture.id ? dropCount : 0) { mode in
                        model.openLecture(LectureRef(moduleID: moduleID, lectureID: lecture.id), mode: mode)
                    } remove: {
                        lectureToRemove = Removal(lecture: lecture)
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
            if dropCount > 0 && dropLectureID == nil && dropSlot == nil {
                dropTarget
            } else if !empty && visibleCount < allSlots.count || showAll && lastOccupied + 2 < allSlots.count {
                HStack {
                    Text(showAll ? "All planned lectures" : "\(String(format: "%02d", visibleCount + 1)) to \(allSlots.count) planned · drop PDFs anywhere on the list")
                        .font(Theme.small).foregroundStyle(Theme.quiet)
                    Spacer()
                    Button(showAll ? "Show fewer" : "Show all") { showAll.toggle() }.buttonStyle(LinkButtonStyle())
                }.padding(.horizontal, 20).padding(.vertical, 12)
            }
            if !archived {
                HStack {
                    Text("Drop PDFs here to add lectures").font(Theme.body).foregroundStyle(Theme.quiet)
                    Spacer()
                    Button("Choose files") {
                        Task { importing = true; await model.chooseAndImportPDFs(into: moduleID); importing = false }
                    }.buttonStyle(QuietButtonStyle(color: Theme.accentText)).disabled(importing)
                }.padding(.horizontal, 20).frame(height: 46)
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.l))
        .overlay(RoundedRectangle(cornerRadius: Radius.l).strokeBorder(Theme.border, lineWidth: 1))
        .coordinateSpace(.named("lectureTable"))
        .onDrop(of: [.fileURL], delegate: PDFDropDelegate(count: $dropCount, lectureID: $dropLectureID, slot: $dropSlot, enabled: !archived,
                                                          lectureAt: lectureAccepting, slotAt: { point in
            emptyRowFrames.first { $0.value.contains(point) }?.key
        }) { urls, lectureID, slot in
            if let lectureID { Task { await model.openPDFEditor(for: LectureRef(moduleID: moduleID, lectureID: lectureID), adding: urls) } }
            else { Task { await model.importPDFs(urls, into: moduleID, slot: slot) } }
        })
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

    /// The next slot as a dashed drop target while files hover over the list.
    private var dropTarget: some View {
        let slot = String(format: "%02d", progress?.slots.first { $0.lectureID == nil && $0.status != .done }?.id.index ?? ((module?.plannedLectureCount ?? 0) + 1))
        let what = dropCount == 1 ? "Drop to import as lecture \(slot)" : "Drop to import \(dropCount) PDFs as lecture \(slot)"
        return HStack(spacing: 12) {
            Image(systemName: "arrow.down.to.line").font(.system(size: 15, weight: .medium))
            Text(slot).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink)
            Text(what).font(.system(size: 13, weight: .semibold)).frame(maxWidth: .infinity, alignment: .leading)
            if dropCount > 1 { Text("You set the order next").font(Theme.small) }
        }
        .foregroundStyle(Theme.accentText)
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(Theme.goodWash, in: RoundedRectangle(cornerRadius: Radius.m))
        .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4])))
        .padding(.horizontal, 10).padding(.vertical, 8)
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
            Button("Import") { Task { await model.chooseAndImportPDFs(into: moduleID, slot: slot.id.index) } }
                .buttonStyle(SecondaryButtonStyle(size: .sm)).disabled(archived || importing)
                .frame(width: 80, alignment: .trailing)
                .accessibilityLabel("Import PDF for lecture \(slot.id.index)")
            Button("Open") { openSlot(slot) }
                .buttonStyle(SecondaryButtonStyle(size: .sm)).disabled(archived || importing)
                .frame(width: 80, alignment: .trailing)
        }
        .font(Theme.body)
        .padding(.horizontal, 20).frame(height: 46)
        .background(dropSlot == slot.id.index && dropCount > 0 ? Theme.goodWash : Color.clear)
    }


}

/// File drops on the lecture list. Reports how many files hover so the next slot can say
/// "Drop to import 3 PDFs as lecture 05"; one PDF imports directly, several open the import sheet.
struct PDFDropDelegate: DropDelegate {
    @Binding var count: Int
    /// Set while the cursor is over a lecture that can take more pages.
    @Binding var lectureID: UUID?
    @Binding var slot: Int?
    let enabled: Bool
    let lectureAt: (CGPoint) -> UUID?
    let slotAt: (CGPoint) -> Int?
    /// The dropped files, and the lecture to add them to (nil: a new lecture).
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

    static func urls(from providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []
        for provider in providers {
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
            }
            if let url { urls.append(url) }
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
    /// Files hovering over this row, 0 when none.
    var dropCount: Int = 0
    let open: (LectureMode?) -> Void
    let remove: () -> Void

    private var ref: LectureRef { LectureRef(moduleID: lecture.moduleID, lectureID: lecture.id) }

    private var lectureName: String { Format.lectureName(lecture.name, slotNumber: slotNumber) }

    var body: some View {
        HStack(spacing: 12) {
            Button { open(nil) } label: {
                LectureRowTitle(name: lectureName)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !compact {
                Text(lecture.pageCount > 0 ? "\(lecture.pageCount)" : "No slides")
                    .foregroundStyle(Theme.quiet).frame(width: 52, alignment: .leading)
                Text(Format.moduleLectureCardCount(lecture)).frame(width: 128, alignment: .leading)
            }
            status.frame(width: 176, alignment: .leading)
            rowAction.frame(width: 80, alignment: .trailing)
        }
        .font(Theme.body)
        .padding(.horizontal, 20).frame(height: 46)
        .contentShape(Rectangle())
        .overlay { if dropCount > 0 { dropTarget } }
        .contextMenu {
            Button("Open in Prepare") { open(.prepare) }.disabled(lecture.pageCount == 0)
            Button("Open in Review") { open(.review) }
            Button("Rename presentation…") {
                model.renamingLecture = LectureRef(moduleID: lecture.moduleID, lectureID: lecture.id)
            }.disabled(archived)
            Button("Move lecture…") { model.movingLecture = ref }.disabled(archived)
            Button("Edit PDFs…") { Task { await model.openPDFEditor(for: ref) } }
                .disabled(archived)
            if !archived, let progress {
                Menu("Lecture status") {
                    LectureStatusOptions(current: progress.statusOverride?.cardMakingStatus) { status in
                        Task { await model.setLectureStatus(status, for: ref) }
                    }
                }
            }
            Divider()
            LecturePDFExportMenu(lecture: lecture)
            Button("Export Lecture Backup…") { exportBackup() }
            Divider()
            Button("Remove Lecture…", role: .destructive, action: remove).disabled(archived)
        }
    }

    private var dropTarget: some View {
        HStack(spacing: 12) {
            Image(systemName: "plus.rectangle.on.rectangle").font(.system(size: 15, weight: .medium))
            Text("Drop to add \(Format.count(dropCount, "PDF")) to \(lectureName)")
                .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("You set the order next").font(Theme.small)
        }
        .foregroundStyle(Theme.accentText)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.goodWash, in: RoundedRectangle(cornerRadius: Radius.m))
        .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4])))
        .padding(.horizontal, 10).padding(.vertical, 4)
    }

    @ViewBuilder private var rowAction: some View {
        let button = Button(progress.map { LectureDestination.label($0.status) } ?? "Open") {
            if let progress { LectureDestination.open(progress, in: lecture.moduleID, model: model) }
            else { open(nil) }
        }
        button.buttonStyle(SecondaryButtonStyle(size: .sm))
    }

    @ViewBuilder private var status: some View {
        let count = lecture.runningGenerationIDs.filter { !model.unpersistedJobFailures.contains($0) }.count
        if count > 0 {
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
