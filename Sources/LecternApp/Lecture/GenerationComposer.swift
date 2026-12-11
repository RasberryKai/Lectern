import AppKit
import LecternCore
import SwiftUI
import UniformTypeIdentifiers

struct GenerationComposerDraft {
    var instructions = ""
    var sources = ChatSources()
    var sourceCatalog: [ChatSourceModule] = []
    var files: [GenerationSupportingFile] = []
    var failedFiles: [GenerationAttachmentFailure] = []
}

extension LectureWindowModel {
    var generationPages: [Int] {
        lecture.slides.filter(\.isSelected).map { $0.pageIndex + 1 }
    }

    var canSubmitGeneration: Bool {
        showsGeneratePane && generationPreviewID == nil && !isPickingGenerationSources && !readOnly && runningGenerate == nil && !isStartingGeneration &&
            pendingGenerationFileCount == 0 && (1...100).contains(generationPages.count)
    }

    @discardableResult
    func openGenerationComposer() -> Bool {
        guard !readOnly, lecture.pageCount > 0 else { return false }
        guard runningGenerate == nil, !isStartingGeneration else { return true }
        setMode(.prepare)
        thumbnailsVisible = true
        // Every slide remains available to tick while editing the generation request.
        prepareFilter = .all
        showsGeneratePane = true
        return true
    }

    func chooseGenerationFiles() {
        guard canImportGenerationFiles else { return }
        let panel = NSOpenPanel()
        panel.title = "Attach supporting files"
        panel.message = "Choose images, searchable PDFs, or text files. Images must total at most 10 MiB after resizing."
        panel.prompt = "Attach"
        panel.allowedContentTypes = [.image] + GenerationSupportingFile.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.begin { [weak self] response in
            guard response == .OK, let self else { return }
            self.attachGenerationFiles(panel.urls.map(ChatImageInput.file))
        }
    }

    var canImportGenerationFiles: Bool {
        !readOnly && showsGeneratePane && !isStartingGeneration && generationPreviewID == nil && pendingGenerationFileCount == 0
    }

    @discardableResult
    func attachGenerationFiles(_ inputs: [ChatImageInput]) -> Bool {
        guard canImportGenerationFiles, !inputs.isEmpty else { return false }
        pendingGenerationFileCount = inputs.count
        generationDraft.failedFiles = []
        Task { await importGenerationFiles(inputs) }
        return true
    }

    private func importGenerationFiles(_ inputs: [ChatImageInput]) async {
        defer { pendingGenerationFileCount = 0 }
        let attachedImageBytes = generationDraft.files.reduce(0) { $0 + $1.imageByteCount }
        let (files, errors) = await Task.detached {
            var files: [GenerationSupportingFile] = []
            var errors: [GenerationAttachmentFailure] = []
            var imageBytes = attachedImageBytes
            for input in inputs {
                do {
                    let file = try input.loadForGeneration()
                    guard imageBytes + file.imageByteCount <= GenerationSupportingFile.maximumImageSelectionBytes else {
                        throw AIError.limit("“\(file.name)” exceeds the 10 MiB total for supporting images.")
                    }
                    imageBytes += file.imageByteCount
                    files.append(file)
                } catch {
                    errors.append(.init(name: input.generationFilename, message: error.localizedDescription))
                }
            }
            return (files, errors)
        }.value
        guard !isClosing else { return }
        generationDraft.files.append(contentsOf: files)
        generationDraft.failedFiles = errors
    }

    func removeGenerationSources(in moduleID: UUID) {
        let lectureIDs = Set(generationDraft.sourceCatalog.first { $0.id == moduleID }?.lectures.map(\.id) ?? [])
        generationDraft.sources.wholeModuleIDs.removeAll { $0 == moduleID }
        generationDraft.sources.lectureIDs.removeAll { lectureIDs.contains($0) }
        generationDraft.sources.fullLectures = generationDraft.sources.fullLectures.filter { !lectureIDs.contains($0.key) }
    }
}

struct GenerationComposer: View {
    @Bindable var model: LectureWindowModel
    @State private var rulesTitle: String?
    @State private var moduleCardCount: Int?

    private struct ContextRefresh: Equatable {
        let settingsVisible: Bool
        let otherLectures: [LectureRowSummary]
        let fullSourceIDs: Set<UUID>
    }

    private var contextRefresh: ContextRefresh {
        ContextRefresh(settingsVisible: model.app.showSettings,
                       otherLectures: model.app.lectureRows(in: model.ref.moduleID).filter { $0.id != model.ref.lectureID },
                       fullSourceIDs: Set(model.generationDraft.sources.fullLectures.keys))
    }

    var body: some View {
        let context = generationContext
        let refresh = contextRefresh
        GenerateCardsPane(
            instructions: $model.generationDraft.instructions,
            showSources: $model.isPickingGenerationSources,
            slideCount: model.generationPages.count,
            canGenerate: model.canSubmitGeneration,
            isStarting: model.isStartingGeneration,
            provider: "\(model.settings.backend.displayName) · \(model.settings.selectedModel)",
            contextSummary: context.map(\.summary).joined(separator: ", "),
            contextDetails: context.map(\.detail),
            sources: sourceChips,
            files: model.generationDraft.files,
            failures: model.generationDraft.failedFiles,
            pendingFileCount: model.pendingGenerationFileCount,
            canAttach: model.canImportGenerationFiles,
            previewID: $model.generationPreviewID,
            onClose: { model.showsGeneratePane = false },
            onAttachFiles: { model.chooseGenerationFiles() },
            onReceiveFiles: { model.attachGenerationFiles($0) },
            onRemoveFile: { id in model.generationDraft.files.removeAll { $0.id == id } },
            onDismissFailure: { id in model.generationDraft.failedFiles.removeAll { $0.id == id } },
            onChangeProvider: { model.app.showSettings = true },
            onGenerate: { Task { await model.submitGeneration() } }
        ) {
            ChatSourcesPicker(model: model, isPresented: $model.isPickingGenerationSources, catalog: $model.generationDraft.sourceCatalog,
                              initialSelection: model.generationDraft.sources,
                              onSupportingSelection: { model.generationDraft.sources = $0 })
        }
        .task(id: refresh) {
            guard !refresh.settingsVisible else { return }
            await loadContext(excludingFullSourceIDs: refresh.fullSourceIDs)
        }
    }

    private var sourceChips: [GenerationSourceChip] {
        let draft = model.generationDraft
        return ChatSourceLabel.groups(draft.sources, catalog: draft.sourceCatalog, currentLectureID: model.ref.lectureID)
            .map { group in
                GenerationSourceChip(id: group.id, title: "\(group.moduleName) \(group.range)") {
                    model.removeGenerationSources(in: group.id)
                }
            }
    }

    private var generationContext: [(summary: String, detail: String)] {
        let lecture = model.lecture
        let pages = Set(model.generationPages)
        let drafts = PromptBuilder.chatCardDrafts(lecture: lecture, pages: pages.sorted(), includeReplacementDrafts: true)
        let draftIDs = Set(drafts.map(\.point))
        let pointIDs = Set(lecture.learningPoints.map(\.id))
        let points = (lecture.learningPoints + lecture.threads.flatMap(\.learningPoints).filter { !pointIDs.contains($0.id) })
            .filter { $0.included && !draftIDs.contains($0.id) && $0.pages.contains(where: pages.contains) }
        let notes = pages.filter { !model.noteText(for: $0 - 1).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let moduleInstructions = model.app.module(model.ref.moduleID)?.instructions ?? ""

        var context = [("card rules", rulesTitle.map { "Global rules · \($0)" } ?? "Global card rules")]
        if !moduleInstructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            context.append(("module instructions", "Module instructions · \(model.moduleName)"))
        }
        if let moduleCardCount, moduleCardCount > 0 {
            context.append(("\(Format.count(moduleCardCount, "module card")) as covered",
                            "\(Format.count(moduleCardCount, "existing module card")) marked as already covered"))
        }
        if !drafts.isEmpty {
            context.append((Format.count(drafts.count, "chat card"), "\(Format.count(drafts.count, "chat card draft")) carried into the new set"))
        }
        if !points.isEmpty {
            context.append((Format.count(points.count, "learning point"), "\(Format.count(points.count, "included learning point")) from your chats"))
        }
        if !notes.isEmpty {
            context.append((Format.count(notes.count, "slide note"), "Your notes · \(Format.slides(notes.sorted()))"))
        }
        return context
    }

    private func loadContext(excludingFullSourceIDs: Set<UUID>) async {
        let rules = try? await model.app.store.loadCardRules()
        let count = try? await model.app.store.generationCoveredCardCount(
            moduleID: model.ref.moduleID, excludingLectureID: model.ref.lectureID,
            excludingFullSourceIDs: excludingFullSourceIDs)
        guard !Task.isCancelled else { return }
        rulesTitle = rules.map { selection in
            selection.rules.split(separator: "\n").first { $0.hasPrefix("#") }
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")) } ?? selection.preset.filename
        }
        moduleCardCount = count
    }
}
