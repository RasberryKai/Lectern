import LecternCore
import SwiftUI

extension TopicController {
    struct UploadBatch {
        let items: [ModuleUpload]
        var current = 0
        var pending: ArraySlice<ModuleUpload> { items.dropFirst(current) }
        var active: ModuleUpload? { pending.first }
    }

    var readingID: UUID? { readingFile?.fileID ?? uploadBatch?.active?.id }

    func addFiles(_ urls: [URL], to destination: ModuleUpload.Destination, app: AppModel, slot: Int? = nil) {
        guard !urls.isEmpty, !working, !generating, !app.isArchived(moduleID) else { return }
        let occupied = Set((app.module(moduleID)?.lectureSlots ?? [:]).values)
        var next = slot ?? 1
        var seen = Set<URL>()
        let items = urls.filter { seen.insert($0.standardizedFileURL).inserted }.map { url in
            guard destination == .lecture else { return ModuleUpload(url, to: destination) }
            while occupied.contains(next) { next += 1 }
            defer { next += 1 }
            return ModuleUpload(url, to: destination, slot: next)
        }
        uploadBatch = UploadBatch(items: items)
        readFiles(items.map(ModuleFileInput.upload), app: app)
    }

    func makeLecture(_ file: PracticeFile, app: AppModel) {
        readFiles([.toLecture(file)], app: app)
    }

    func makeOther(_ lecture: LectureRowSummary, kind: PracticeFile.Kind, app: AppModel) {
        readFiles([.toOther(lecture.id, lecture.name, kind)], app: app)
    }

    private func readFiles(_ files: [ModuleFileInput], app: AppModel) {
        guard !files.isEmpty, !working, !generating, !app.isArchived(moduleID) else { return }
        working = true
        practiceError = nil
        lectureUploadError = nil
        fileTask = Task {
            defer { readingFile = nil; uploadBatch = nil; working = false; fileTask = nil }
            do {
                workspace = try await app.runner.readModuleFiles(
                    files, moduleID: moduleID, backend: app.settings.backend, model: app.settings.selectedModel,
                    willStart: { index in await self.startFile(index) }
                ) { state, workspace in
                    await self.showFile(state, workspace: workspace, app: app)
                }
            } catch {
                let message = Task.isCancelled ? "Reading stopped. Completed imports are still available." : error.localizedDescription
                if uploadBatch?.active?.destination == .lecture { lectureUploadError = message }
                else { practiceError = message }
                if let saved = try? await app.store.workspace(moduleID) { workspace = saved }
            }
            // Reload even after Stop. The last file may have been saved before its AI work finished.
            await Task { try? await app.reloadNow() }.value
        }
    }

    private func startFile(_ index: Int) {
        readingFile = nil
        uploadBatch?.current = index
    }

    private func showFile(_ state: FileReadingState, workspace: ModuleWorkspace, app: AppModel) async {
        readingFile = state
        self.workspace = workspace
        if state.classification != nil && state.comparison == nil && (state.lectureID != nil || uploadBatch == nil) {
            try? await app.reloadNow()
        }
    }
}

struct FileReadingBlock: View {
    let state: FileReadingState
    let batch: TopicController.UploadBatch?
    var body: some View {
        let reading = state.classification == nil
        let comparing = state.hasMap && state.comparison == nil
        let kind: ModuleReadingArtwork.Kind = reading ? (state.landscape ? .slides : .pages) : comparing ? .topics : .notes
        let current = reading ? 0 : comparing || !state.hasMap ? 1 : 2
        let steps = [ModuleReadingStep(title: "Reading \(Format.count(state.pages, "page"))",
                                       result: state.classification, isComplete: !reading)] +
            (state.hasMap ? [ModuleReadingStep(title: "Comparing with your topics", result: state.comparison, isComplete: !comparing)] : []) +
            [ModuleReadingStep(title: "Checking what Lectern knows")]
        let position = batch.flatMap { $0.items.count > 1 ? "File \($0.current + 1) of \($0.items.count) · " : nil } ?? ""
        ModuleWorkingBlock(kind: kind, title: "Reading " + state.name, detail: position + "Step \(current + 1) of \(steps.count)",
                           steps: steps, currentStep: current)
            .id(state.name + String(current))
    }
}

struct FileReadingReceipt: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let controller: TopicController
    let receipt: FileReceipt
    @State private var landed = false

    var body: some View {
        if receipt.undone {
            Text("Changes undone").font(Theme.small).foregroundStyle(Theme.quiet)
        } else {
            ChatChangeCard {
                ChatChangeHeader { Text(receipt.title) }
                ChatChangeDivider()
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(receipt.items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { ChatChangeDivider() }
                        if receipt.items.count > 1 {
                            Text(item.name).font(Theme.body.weight(.semibold)).padding(.vertical, 9)
                        }
                        ForEach(Array(contentLines(item).enumerated()), id: \.offset) { offset, row in
                            if offset > 0 { ChatChangeDivider() }
                            line(row.label, row.text).padding(.vertical, 9)
                        }
                    }
                    if !notes.isEmpty || receipt.items.contains(where: { !$0.lecture }) {
                        ChatChangeDivider()
                        HStack(alignment: .top, spacing: 10) {
                            Text("Noted").foregroundStyle(Theme.quiet).frame(width: 74, alignment: .leading)
                            if notes.isEmpty {
                                Text("Nothing new.").frame(maxWidth: .infinity, alignment: .leading)
                            } else { noteRows }
                        }.font(Theme.body).padding(.vertical, 9)
                    }
                }.padding(.horizontal, 12).padding(.vertical, 2)
                ChatChangeDivider()
                HStack(spacing: 12) {
                    ChatChipFlow(horizontalSpacing: 12) {
                        if let lecture = receipt.items.first(where: \.lecture) {
                            Button("Open lecture") {
                                app.openLecture(LectureRef(moduleID: controller.moduleID, lectureID: lecture.id), mode: nil)
                            }.buttonStyle(LinkButtonStyle(size: .sm))
                        }
                        if !notes.isEmpty {
                            Button("See all notes") {
                                app.topicModuleID = nil
                                app.notesModuleID = controller.moduleID
                            }.buttonStyle(LinkButtonStyle(size: .sm))
                        } else if receipt.items.allSatisfy(isBackground), controller.workspace.map != nil {
                            Button("Open topic map") { app.topicModuleID = controller.moduleID }
                                .buttonStyle(LinkButtonStyle(size: .sm))
                        }
                    }
                    Spacer(minLength: 0)
                    Button("Undo", action: undo).buttonStyle(QuietButtonStyle(size: .sm))
                        .disabled(controller.working || controller.generating)
                }.padding(.horizontal, 12).padding(.vertical, 5).frame(minHeight: 36)
            }
            .opacity(landed || reduceMotion ? 1 : 0).offset(y: landed || reduceMotion ? 0 : -6)
            .onAppear { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.3)) { landed = true } }
        }
    }

    private var notes: [ModuleNote] { receipt.notes?.notes ?? [] }
    private var noteRows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(notes.prefix(notes.count > 6 ? 4 : 6).enumerated()), id: \.element.id) { index, note in
                if index > 0 { ChatChangeDivider().padding(.vertical, 9) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(note.text).font(Theme.body).foregroundStyle(Theme.ink)
                    Text(note.source).font(Theme.small).foregroundStyle(Theme.quiet)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if notes.count > 6 {
                ChatChangeDivider().padding(.vertical, 9)
                Text("and \(notes.count - 4) more").font(Theme.small).foregroundStyle(Theme.quiet)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func isBackground(_ item: FileReceipt.Item) -> Bool {
        item.classification.hasPrefix("Background")
    }

    private func contentLines(_ item: FileReceipt.Item) -> [(label: String, text: String)] {
        let comparison = item.comparison?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let guidance = item.guidance?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var rows: [(label: String, text: String)] = []
        if item.lecture {
            if item.wasConverted {
                rows.append(("Type", "Lecture. You can go through it now."))
                let update = [comparison, guidance].filter { !$0.isEmpty }.joined(separator: " ")
                if !update.isEmpty { rows.append(("Updated", update)) }
            } else {
                if comparison.hasPrefix("New topics · ") {
                    rows.append(("New topic", String(comparison.dropFirst("New topics · ".count))))
                } else if !comparison.isEmpty { rows.append(("Updated", comparison)) }
                if !guidance.isEmpty { rows.append(("Updated", guidance)) }
            }
        } else if isBackground(item) {
            rows.append(("Type", "Background. You don’t have to go through it."))
            let topics = [comparison, guidance].filter { !$0.isEmpty }.joined(separator: " ")
            if !topics.isEmpty { rows.append(("Topics", topics)) }
        } else {
            if !comparison.isEmpty { rows.append(("Topics", comparison)) }
            if !guidance.isEmpty { rows.append(("Practice", guidance)) }
        }
        // A first lecture without an existing map can have no comparison or guidance.
        if rows.isEmpty { rows.append(("Type", item.classification)) }
        return rows
    }

    private func line(_ label: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label).foregroundStyle(Theme.quiet).frame(width: 74, alignment: .leading)
            Text(text).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }.font(Theme.body)
    }

    private func undo() {
        controller.update(app) {
            let value = try await app.store.undoReading(moduleID: controller.moduleID, receipt: receipt)
            try await app.reloadNow()
            return value
        }
    }
}
