import AppKit
import LecternCore
import SwiftUI
import UniformTypeIdentifiers

/// General fields use a draft. Study overrides and archive actions are saved independently.
struct ModuleSettingsSheet: View {
    private enum Section { case general, study, export }
    private enum ExportStatus: Equatable { case exporting, saved(URL), failed(String) }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let moduleID: UUID
    var onClose: (() -> Void)? = nil

    @State private var loaded = false
    @State private var name = ""
    @State private var instructions = ""
    @State private var originalInstructions = ""
    @State private var planned = 0
    @State private var minimum = 0
    @State private var hasExam = false
    @State private var examDate = Date()
    @State private var archived = false
    @State private var error: String?
    @State private var saving = false
    @State private var runningJobCount = 0
    @State private var confirmCancelJobs = false
    @State private var section: Section = .general
    @State private var studyDraft: StudyOverrides?
    @State private var initialStudy = StudyOverrides()
    @State private var look = ModuleLook(name: "")
    @State private var exportContents: ModuleExportContents = .lectures
    @State private var exportStatus: ExportStatus?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 20) {
                    Text("Module settings").font(Theme.heading(32)).tracking(-1)
                    Spacer()
                    if loaded {
                        SegmentedControl(options: [(Section.general, "General"), (Section.study, "Study"), (Section.export, "Export")],
                                         selection: $section, size: .md, fillsWidth: true, label: "Module settings section")
                            .frame(width: 330)
                    }
                }
                if !loaded {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                } else {
                    switch section {
                    case .general: form
                    case .study:
                        if let draft = Binding($studyDraft) {
                            ModuleStudySettings(moduleID: moduleID, archived: archived, draft: draft,
                                                initial: $initialStudy, autosave: model.moduleStudyAutosave(for: moduleID))
                        } else {
                            ErrorBanner(message: error ?? "This module’s study settings couldn't be loaded.")
                        }
                        Divider()
                        HStack {
                            Text("Changes here save by themselves.").font(Theme.body).foregroundStyle(Theme.quiet)
                            Spacer()
                            Button("Back", action: close).buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)
                        }
                    case .export: exportForm
                    }
                }
            }
            .padding(.horizontal, 36).padding(.vertical, 32)
            .frame(maxWidth: 1040, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.l))
            .overlay(RoundedRectangle(cornerRadius: Radius.l).strokeBorder(Theme.border))
            .frame(maxWidth: .infinity)
            .padding(32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .disabled(saving || exportStatus == .exporting)
        .interactiveDismissDisabled(saving || exportStatus == .exporting)
        .task { await load() }
        .confirmationDialog("AI is still working on \(Format.count(runningJobCount, "job")) in this module",
                            isPresented: $confirmCancelJobs) {
            Button("Cancel jobs and archive", role: .destructive) { Task { await archive(cancellingJobs: true) } }
            Button("Keep working", role: .cancel) {}
        } message: {
            Text("Archiving never discards work silently. Cancel the running jobs first, or wait until they finish.")
        }
    }

    @ViewBuilder private var form: some View {
        let date = hasExam ? try? ExamDate(date: examDate, timeZone: .current) : nil
        ModuleHeader(name: name, exam: Format.examLine(date, now: model.studyNow), look: look)
            .clipShape(RoundedRectangle(cornerRadius: Radius.l))
            .overlay(RoundedRectangle(cornerRadius: Radius.l).strokeBorder(Theme.border))
        HStack(alignment: .top, spacing: 44) {
            VStack(alignment: .leading, spacing: 22) {
                generalFields
            }
            ModuleAppearancePicker(look: $look).frame(width: 448).disabled(archived)
        }

        Divider().overlay(Theme.border)
        if let error { ErrorBanner(message: error) }
        HStack(spacing: 10) {
            if archived {
                Button("Unarchive module") { Task { await unarchive() } }.buttonStyle(LinkButtonStyle())
            } else {
                Button("Archive module") { Task { await startArchive() } }.buttonStyle(LinkButtonStyle(color: Theme.quiet))
            }
            Spacer()
            Button(archived ? "Close" : "Cancel", action: close)
                .buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)
            if !archived {
                Button(saving ? "Saving…" : "Save") { Task { await save() } }
                    .buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                    .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.top, 8)
    }

    @ViewBuilder private var generalFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Name").font(Theme.heading(14, weight: .semibold))
            TextField("Module name", text: $name)
                .textFieldStyle(.plain).lecternField(size: .lg)
                .accessibilityLabel("Module name")
        }
        .disabled(archived)

        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Lectures planned").font(Theme.heading(14, weight: .semibold))
                HStack(spacing: 8) {
                    Button { planned = max(minimum, planned - 1) } label: {
                        Image(systemName: "minus").frame(width: 16, height: 26)
                    }
                    .buttonStyle(SecondaryButtonStyle()).disabled(planned <= minimum)
                    .accessibilityLabel("One fewer")
                    TextField("", value: $planned, format: .number)
                        .multilineTextAlignment(.center).textFieldStyle(.plain)
                        .lecternField(size: .lg).frame(width: 76)
                        .accessibilityLabel("Lectures planned")
                        .onSubmit { planned = min(max(planned, minimum), Module.maximumPlannedLectureCount) }
                    Button { planned = min(Module.maximumPlannedLectureCount, planned + 1) } label: {
                        Image(systemName: "plus").frame(width: 16, height: 26)
                    }
                    .buttonStyle(SecondaryButtonStyle()).disabled(planned >= Module.maximumPlannedLectureCount)
                    .accessibilityLabel("One more")
                }
                Text("At least \(minimum), the highest imported lecture number.")
                    .font(Theme.small).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 5) {
                    Text("Exam date").font(Theme.heading(14, weight: .semibold))
                    Text("optional").font(Theme.body).foregroundStyle(Theme.quiet)
                }
                if hasExam {
                    HStack {
                        DatePicker("Exam date", selection: $examDate, displayedComponents: .date)
                            .labelsHidden().datePickerStyle(.field)
                        Spacer(minLength: 0)
                        Button("Clear") { hasExam = false }.buttonStyle(LinkButtonStyle(color: Theme.quiet))
                    }
                    .frame(minHeight: 20).lecternField(size: .lg)
                } else {
                    Button { hasExam = true } label: {
                        Label("Add exam date", systemImage: "calendar")
                            .frame(maxWidth: .infinity, minHeight: 26)
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
                Text("Sets the pace: lectures per week to finish in time.")
                    .font(Theme.small).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(archived)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 5) {
                Text("Module instructions").font(Theme.heading(14, weight: .semibold))
                Text("optional").font(Theme.body).foregroundStyle(Theme.quiet)
            }
            TextEditor(text: $instructions)
                .font(Theme.body).scrollContentBackground(.hidden)
                .lecternField(size: .lg, height: 120)
                .accessibilityLabel("Module instructions").disabled(archived)
            Text("Added after your global card rules, before slide notes.")
                .font(Theme.small).foregroundStyle(Theme.quiet)
        }
    }

    @ViewBuilder private var exportForm: some View {
        let module = model.module(moduleID)
        let hasLectures = module?.lectureIDs.isEmpty == false

        if hasLectures {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Lecture ZIP").font(Theme.heading(20))
                    Text("Your lecture PDFs in one ZIP file, including archived lectures.")
                        .font(Theme.body).foregroundStyle(Theme.quiet)
                    Picker("Include in export", selection: $exportContents) {
                        Text("Lectures only").tag(ModuleExportContents.lectures)
                        Text("Lectures and notes").tag(ModuleExportContents.lecturesAndNotes)
                        Text("Lectures, notes and flashcards").tag(ModuleExportContents.lecturesNotesAndFlashcards)
                    }.pickerStyle(.radioGroup).labelsHidden().tint(Theme.accent)
                    Text("Notes go in the PDFs. If there are approved flashcards, the last option adds an Anki text file.")
                        .font(Theme.small).foregroundStyle(Theme.quiet)
                    Button("Export ZIP…") { Task { await exportModule(anki: false) } }.buttonStyle(SecondaryButtonStyle())
                }.frame(maxWidth: .infinity, alignment: .leading).panel()
                VStack(alignment: .leading, spacing: 14) {
                    Text("Anki deck").font(Theme.heading(20))
                    Text("Approved cards from each active lecture as an .apkg file. Each lecture gets its own subdeck. Study progress is not included.")
                        .font(Theme.body).foregroundStyle(Theme.quiet)
                    Spacer()
                    Button("Export Anki…") { Task { await exportModule(anki: true) } }.buttonStyle(SecondaryButtonStyle())
                }.frame(maxWidth: .infinity, alignment: .leading).panel()
            }.fixedSize(horizontal: false, vertical: true)
        } else if module != nil {
            Text("Import a lecture to export this module.")
                .font(Theme.body).foregroundStyle(Theme.quiet)
        } else {
            ErrorBanner(message: error ?? "This module couldn't be loaded.")
        }

        Divider().overlay(Theme.border)
        switch exportStatus {
        case .exporting:
            ProgressView("Exporting module…").controlSize(.small)
        case .saved(let url):
            HStack {
                Label("Saved \(url.lastPathComponent)", systemImage: "checkmark.circle")
                    .font(Theme.small).foregroundStyle(Theme.good).textSelection(.enabled)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    .buttonStyle(LinkButtonStyle())
            }
        case .failed(let message):
            ErrorBanner(message: message)
        case nil:
            EmptyView()
        }

        HStack(spacing: 10) {
            Spacer()
            Button("Back", action: close)
                .buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)

        }
    }

    private func exportModule(anki: Bool) async {
        guard exportStatus != .exporting, let module = model.module(moduleID), !module.lectureIDs.isEmpty else { return }
        let contents = exportContents
        let panel = NSSavePanel()
        let suffix = anki ? "apkg" : "zip"
        if let type = UTType(filenameExtension: suffix) { panel.allowedContentTypes = [type] }
        let filename = module.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        panel.nameFieldStringValue = "\(filename).\(suffix)"
        panel.prompt = "Export"
        let response = if let window = NSApp.keyWindow {
            await panel.beginSheetModal(for: window)
        } else {
            await panel.begin()
        }
        guard response == .OK, let url = panel.url else { return }

        exportStatus = .exporting
        do {
            if anki {
                try await model.exportAnkiPackage(moduleID: moduleID, to: url)
            } else {
                try await model.exportModule(moduleID: moduleID, contents: contents, to: url)
            }
            exportStatus = .saved(url)
        } catch is CancellationError {
            exportStatus = nil
        } catch {
            exportStatus = .failed(error.localizedDescription)
        }
    }

    private func close() {
        guard model.hasPendingModuleStudySettings(for: moduleID) else {
            dismissSettings()
            return
        }
        Task {
            saving = true
            defer { saving = false }
            if await flushStudy() { dismissSettings() }
        }
    }

    private func dismissSettings() {
        if let onClose { onClose() } else { dismiss() }
    }

    private func flushStudy() async -> Bool {
        do {
            try await model.flushModuleStudySettings(for: moduleID)
            return true
        } catch {
            section = .study
            return false
        }
    }

    private func load() async {
        do {
            let module = try await model.store.loadModule(moduleID: moduleID)
            look = module.look
            name = module.name
            instructions = module.instructions
            originalInstructions = module.instructions
            minimum = module.lectureSlots.values.max() ?? 0
            planned = module.plannedLectureCount
            archived = module.isArchived
            if let exam = module.examDate { hasExam = true; examDate = exam.date(in: .current) }
            try await model.flushModuleStudySettings(for: moduleID)
            initialStudy = try await model.store.studyOverrides(moduleID: moduleID)
            model.beginModuleStudyDraft(for: moduleID, initial: initialStudy)
            studyDraft = initialStudy
            loaded = true
        } catch { self.error = error.localizedDescription; loaded = true }
    }

    private func save() async {
        saving = true; defer { saving = false }
        guard await flushStudy() else { return }
        do {
            let exam = hasExam ? try ExamDate(date: examDate, timeZone: .current) : nil
            try await model.store.updateModuleSettings(moduleID: moduleID, name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                                       plannedLectureCount: planned, examDate: exam,
                                                       instructions: instructions == originalInstructions ? nil : instructions,
                                                       expectedInstructions: originalInstructions, look: look)
            try await model.reloadNow()
            dismissSettings()
        } catch {
            // An import may have raced this draft; show the new minimum.
            if let module = try? await model.store.loadModule(moduleID: moduleID) {
                minimum = module.lectureSlots.values.max() ?? 0
                planned = max(planned, minimum)
            }
            self.error = error.localizedDescription
        }
    }

    private func startArchive() async {
        do {
            runningJobCount = try await model.runningJobs(in: moduleID).count
            if runningJobCount > 0 { confirmCancelJobs = true } else { await archive(cancellingJobs: false) }
        } catch { self.error = error.localizedDescription }
    }

    private func archive(cancellingJobs: Bool) async {
        guard await flushStudy() else { return }
        do {
            try await model.archive(moduleID: moduleID, cancellingJobs: cancellingJobs)
            archived = true
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func unarchive() async {
        do {
            try await model.unarchive(moduleID: moduleID)
            archived = false
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
