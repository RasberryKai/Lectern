import LecternCore
import SwiftUI

extension TopicController {
    var readingID: UUID? {
        if let readingFile { return readingFile.fileID }
        guard imports?.running == moduleID || uploadBatch?.pause != nil else { return nil }
        return uploadBatch?.active?.id
    }

    func addFiles(_ urls: [URL], to destination: ModuleUpload.Destination, app: AppModel, slot: Int? = nil) {
        guard !urls.isEmpty, !app.isArchived(moduleID) else { return }
        Task {
            do {
                let plan = try await FolderPlan.scan(urls, destination: destination, slot: slot)
                if plan.asks { folderPlan = plan }
                else { await submit(plan, app: app) }
            } catch { practiceError = error.localizedDescription }
        }
    }

    func submit(_ plan: FolderPlan, app: AppModel) async {
        let starting = uploadBatch?.inProgress != true
        practiceError = nil
        lectureUploadError = nil
        if generating { stop() }
        do {
            try await app.imports.enqueue(plan.uploads, moduleID: moduleID)
            if starting, let batch = uploadBatch, batch.inProgress {
                filesHidden = false
                startedImport = batch.id
            }
        } catch { practiceError = error.localizedDescription }
    }

    func makeLecture(_ file: PracticeFile, app: AppModel) {
        convert(.toLecture(file), app: app)
    }

    func makeOther(_ lecture: LectureRowSummary, kind: PracticeFile.Kind, app: AppModel) {
        convert(.toOther(lecture.id, lecture.name, kind), app: app)
    }

    private func convert(_ file: ModuleFileInput, app: AppModel) {
        guard !working, !generating, !app.isArchived(moduleID) else { return }
        working = true
        practiceError = nil
        lectureUploadError = nil
        fileTask = Task {
            defer { readingFile = nil; working = false; fileTask = nil }
            do {
                workspace = try await app.runner.convertModuleFile(
                    file, moduleID: moduleID, backend: app.settings.backend, model: app.settings.selectedModel
                ) { state, workspace in
                    await self.showFile(state, workspace: workspace, app: app)
                }
            } catch {
                let message = Task.isCancelled ? "Reading stopped. Completed imports are still available." : error.localizedDescription
                practiceError = message
                if let saved = try? await app.store.workspace(moduleID) { workspace = saved }
            }
            // Reload even after Stop. The last file may have been saved before its AI work finished.
            await Task { try? await app.reloadNow() }.value
        }
    }

    private func showFile(_ state: FileReadingState, workspace: ModuleWorkspace, app: AppModel) async {
        readingFile = state
        self.workspace = workspace
        if state.classification != nil && state.comparison == nil {
            try? await app.reloadNow()
        }
    }
}

struct FileReadingBlock: View {
    let state: FileReadingState
    var body: some View {
        let reading = state.classification == nil
        let comparing = state.hasMap && state.comparison == nil
        let kind: ModuleReadingArtwork.Kind = reading ? (state.landscape ? .slides : .pages) : comparing ? .topics : .notes
        let current = reading ? 0 : comparing || !state.hasMap ? 1 : 2
        let steps = [ModuleReadingStep(title: "Reading \(Format.count(state.pages, "page"))",
                                       result: state.classification, isComplete: !reading)] +
            (state.hasMap ? [ModuleReadingStep(title: "Comparing with your topics", result: state.comparison, isComplete: !comparing)] : []) +
            [ModuleReadingStep(title: "Checking what Lectern knows")]
        ModuleWorkingBlock(kind: kind, title: "Reading " + state.name, detail: "Step \(current + 1) of \(steps.count)",
                           steps: steps, currentStep: current)
    }
}

struct FileReadingReceipt: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let controller: TopicController
    let receipt: FileReceipt
    @State private var landed = false
    @State private var confirming = false
    private var isBatch: Bool { receipt.removed != nil }

    var body: some View {
        if receipt.undone {
            Text("Changes undone").font(Theme.small).foregroundStyle(Theme.quiet)
        } else if receipt.items.isEmpty {
            Text(receipt.failed?.isEmpty == false ? "No file could be read. Try again in the list." : "Import removed")
                .font(Theme.small).foregroundStyle(Theme.quiet)
        } else {
            ChatChangeCard {
                ChatChangeHeader { Text(receipt.title) }
                ChatChangeDivider()
                VStack(alignment: .leading, spacing: 0) {
                    if isBatch {
                        ForEach(Array(summary.enumerated()), id: \.offset) { index, row in
                            if index > 0 { ChatChangeDivider() }
                            line(row.label, row.text).padding(.vertical, 9)
                        }
                    } else {
                        originalRows
                    }
                    if isBatch || !notes.isEmpty || receipt.items.contains(where: { !$0.lecture }) {
                        ChatChangeDivider()
                        HStack(alignment: .top, spacing: 10) {
                            Text("Noted").foregroundStyle(Theme.quiet).frame(width: 74, alignment: .leading)
                            if notes.isEmpty {
                                Text("Nothing new.").frame(maxWidth: .infinity, alignment: .leading)
                            } else { noteRows }
                        }.font(Theme.body).padding(.vertical, 9)
                    }
                    ForEach(Array(exceptions.enumerated()), id: \.offset) { _, row in
                        ChatChangeDivider()
                        line(row.label, row.text).padding(.vertical, 9)
                    }
                }.padding(.horizontal, 12).padding(.vertical, 2)
                ChatChangeDivider()
                HStack(spacing: 12) {
                    if confirming {
                        Text("Remove all \(receipt.items.count) again?").font(Theme.body).foregroundStyle(Theme.quiet)
                        Spacer(minLength: 0)
                        HStack(spacing: 10) {
                            Button("Remove", action: undo).buttonStyle(SecondaryButtonStyle(size: .sm))
                                .disabled(controller.working || controller.generating)
                            Button("Keep") { confirming = false }.buttonStyle(QuietButtonStyle(size: .sm))
                        }
                    } else {
                        actions
                        Spacer(minLength: 0)
                        Button("Undo") {
                            if receipt.items.count > 1 { confirming = true } else { undo() }
                        }.buttonStyle(QuietButtonStyle(size: .sm))
                            .disabled(controller.working || controller.generating)
                    }
                }.padding(.horizontal, 12).padding(.vertical, 5).frame(minHeight: 36)
            }
            .opacity(landed || reduceMotion ? 1 : 0).offset(y: landed || reduceMotion ? 0 : -6)
            .onAppear { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.3)) { landed = true } }
        }
    }

    private var actions: some View {
        ChatChipFlow(horizontalSpacing: 12) {
            if !isBatch, let lecture = receipt.items.first(where: \.lecture) {
                Button("Open lecture") {
                    app.openLecture(LectureRef(moduleID: controller.moduleID, lectureID: lecture.id), mode: nil)
                }.buttonStyle(LinkButtonStyle(size: .sm))
            }
            if isBatch || !notes.isEmpty {
                Button("See all notes") {
                    app.topicModuleID = nil
                    app.notesModuleID = controller.moduleID
                }.buttonStyle(LinkButtonStyle(size: .sm))
            } else if receipt.items.allSatisfy(isBackground), controller.workspace.map != nil {
                Button("Open topic map") { app.topicModuleID = controller.moduleID }
                    .buttonStyle(LinkButtonStyle(size: .sm))
            }
        }
    }

    private var summary: [(label: String, text: String)] {
        var lines: [(String, String)] = []
        let lectures = receipt.items.filter(\.lecture)
        let others = receipt.items.filter { !$0.lecture }
        if let lecture = lectures.first {
            let slots = lectures.compactMap(\.slot).sorted()
            let numbers = slots.map { String(format: "%02d", $0) }
            if lectures.count == 1 {
                lines.append(("Lecture", (numbers.first.map { $0 + " " } ?? "") + lecture.name))
            } else if slots.count != lectures.count {
                lines.append(("Lectures", names(lectures.map(\.name))))
            } else if let start = slots.first, let end = slots.last, end - start + 1 == slots.count {
                lines.append(("Lectures", String(format: "%02d to %02d", start, end)))
            } else {
                lines.append(("Lectures", names(numbers)))
            }
        }
        if !others.isEmpty {
            let files = others.map { item in
                let type = item.classification.hasPrefix("Old exam") ? "old exam" : isBackground(item) ? "background" : "exercises"
                return "\(item.name), \(type)"
            }
            lines.append(("Other files", files.joined(separator: ". ") + "."))
        }
        if let topics = receipt.topics { lines.append(("Topics", topics)) }
        return lines
    }

    private func names(_ list: [String]) -> String {
        guard list.count > 1, let last = list.last else { return list.first ?? "" }
        return list.dropLast().joined(separator: ", ") + " and " + last
    }

    private var exceptions: [(label: String, text: String)] {
        var lines: [(String, String)] = []
        if let failed = receipt.failed, !failed.isEmpty {
            lines.append(("Not read", names(failed) + ". Try again in the list."))
        }
        if let omitted = receipt.leftOut, !omitted.isEmpty {
            let reasons = omitted.map { item in
                let reason = item.reason.prefix(1).lowercased() + item.reason.dropFirst()
                return "\(item.name): \(reason)" + (reason.hasSuffix(".") ? "" : ".")
            }
            lines.append(("Left out", reasons.joined(separator: " ")))
        }
        if let removed = receipt.removed, removed > 0 {
            lines.append(("Removed", Format.count(removed, "file") + " you took out before they were read."))
        }
        return lines
    }

    /// Keep conversions and receipts saved by older versions readable.
    private var originalRows: some View {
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
    }

    private var notes: [ModuleNote] { receipt.notes?.notes ?? [] }
    private var noteRows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(notes.enumerated()), id: \.element.id) { index, note in
                if index > 0 { ChatChangeDivider().padding(.vertical, 9) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(note.text).font(Theme.body).foregroundStyle(Theme.ink)
                    Text(note.source).font(Theme.small).foregroundStyle(Theme.quiet)
                }.frame(maxWidth: .infinity, alignment: .leading)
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
        confirming = false
        controller.update(app) {
            let value = try await app.store.undoReading(moduleID: controller.moduleID, receipt: receipt)
            try await app.reloadNow()
            return value
        }
    }
}
