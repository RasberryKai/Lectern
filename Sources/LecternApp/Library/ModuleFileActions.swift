import LecternCore
import SwiftUI

extension TopicController {
    func addFiles(_ urls: [URL], app: AppModel, slot: Int? = nil) {
        readFiles(urls.enumerated().map { .upload($0.element, slot: $0.offset == 0 ? slot : nil) }, app: app)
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
        fileTask = Task {
            defer { readingFile = nil; working = false; fileTask = nil }
            do {
                workspace = try await app.runner.readModuleFiles(files, moduleID: moduleID, backend: app.settings.backend,
                                                                  model: app.settings.selectedModel) { state, workspace in
                    await self.showFile(state, workspace: workspace, app: app)
                }
            } catch {
                practiceError = Task.isCancelled ? "Reading stopped. Completed imports are still available." : error.localizedDescription
                if let saved = try? await app.store.workspace(moduleID) { workspace = saved }
            }
            try? await app.reloadNow()
        }
    }

    private func showFile(_ state: FileReadingState, workspace: ModuleWorkspace, app: AppModel) async {
        readingFile = state
        self.workspace = workspace
        if let id = state.lectureID {
            try? await app.reloadNow()
            if !state.hasMap && app.selection == .module(moduleID) {
                app.openLecture(LectureRef(moduleID: moduleID, lectureID: id), mode: nil)
            }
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
            .id(state.name + String(current))
    }
}

struct FileReadingReceipt: View {
    @Environment(AppModel.self) private var app
    let controller: TopicController
    let receipt: FileReceipt

    var body: some View {
        if receipt.undone {
            ChatChangeReceipt(symbol: "arrow.uturn.backward") { Text("Changes undone") }
        } else {
            ChatChangeCard {
                ChatChangeHeader { Label(receipt.title, systemImage: "checkmark").foregroundStyle(Theme.good) }
                ForEach(receipt.items, id: \.id) { item in
                    ChatChangeDivider()
                    VStack(alignment: .leading, spacing: 8) {
                        if receipt.items.count > 1 { Text(item.name).font(Theme.body.weight(.semibold)) }
                        line("Type", item.classification)
                        if let comparison = item.comparison { line("Topics", comparison) }
                        if let guidance = item.guidance, !guidance.isEmpty { line("Practice", guidance) }
                        if item.lecture {
                            Button("Open lecture") {
                                app.openLecture(LectureRef(moduleID: controller.moduleID, lectureID: item.id), mode: nil)
                            }.buttonStyle(LinkButtonStyle(size: .sm))
                        }
                    }.chatChangeSection()
                }
                ChatChangeDivider()
                VStack(alignment: .leading, spacing: 6) {
                    if let notes = receipt.notes?.notes {
                        ForEach(notes.prefix(notes.count > 6 ? 4 : notes.count)) { note in
                            Text(note.text).font(Theme.body)
                            Text(note.source).font(Theme.small).foregroundStyle(Theme.quiet)
                        }
                        if notes.count > 6 { Text("and \(notes.count - 4) more").font(Theme.small) }
                    } else { line("Noted", "Nothing new") }
                }.chatChangeSection()
                ChatChangeButtons {
                    if controller.workspace.map != nil {
                        Button("Open topic map") { app.topicModuleID = controller.moduleID }.buttonStyle(LinkButtonStyle(size: .sm))
                    }
                    if receipt.notes != nil {
                        Button("See all notes") {
                            app.topicModuleID = nil
                            app.notesModuleID = controller.moduleID
                        }.buttonStyle(LinkButtonStyle(size: .sm))
                    }
                    Button("Undo") {
                        controller.update(app) {
                            let value = try await app.store.undoReading(moduleID: controller.moduleID, receipt: receipt)
                            try await app.reloadNow()
                            return value
                        }
                    }.buttonStyle(LinkButtonStyle(size: .sm)).disabled(controller.working || controller.generating)
                }
            }
        }
    }

    private func line(_ label: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label).foregroundStyle(Theme.quiet).frame(width: 74, alignment: .leading)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }.font(Theme.body)
    }
}
