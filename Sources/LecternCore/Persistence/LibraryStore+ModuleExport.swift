import Foundation

public enum ModuleExportContents: CaseIterable, Sendable {
    case lectures
    case lecturesAndNotes
    case lecturesNotesAndFlashcards

    public var includesNotes: Bool { self != .lectures }
    public var includesFlashcards: Bool { self == .lecturesNotesAndFlashcards }
}

extension LibraryStore {
    /// Export a portable ZIP without marking flashcards as exported.
    @concurrent public nonisolated func exportModule(moduleID: UUID, contents: ModuleExportContents, to destination: URL) async throws {
        let files = FileManager.default
        let staging = try makeZIPStagingDirectory(for: destination)
        defer { try? files.removeItem(at: staging) }
        let payload = staging.appendingPathComponent("Module", isDirectory: true)
        let lecturesFolder = payload.appendingPathComponent("Lectures", isDirectory: true)
        let sources = staging.appendingPathComponent("Sources", isDirectory: true)
        try files.createDirectory(at: lecturesFolder, withIntermediateDirectories: true)
        try files.createDirectory(at: sources, withIntermediateDirectories: false)

        let snapshot = try await snapshotModuleExport(moduleID: moduleID, contents: contents,
                                                      lecturesFolder: lecturesFolder, sources: sources)
        let cards = try AnkiExporter.export(lectures: snapshot.cardLectures, moduleName: snapshot.name,
                                            changedOnly: false, includingArchived: true)
        guard snapshot.pdfCount > 0 || !cards.entries.isEmpty else {
            let message = contents.includesFlashcards
                ? "This module has no lecture PDFs or approved flashcards to export."
                : "This module has no lecture PDFs. Choose the flashcards option to export any approved cards."
            throw LibraryError.invalid(message)
        }

        for pdf in snapshot.annotatedPDFs {
            do {
                _ = try await PDFExporter().export(pdf.plan, to: pdf.destination)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw Self.moduleExportLectureError(pdf.name, error: error)
            }
        }
        if !cards.entries.isEmpty {
            try cards.text.write(to: payload.appendingPathComponent("Flashcards - Anki.txt"), atomically: true, encoding: .utf8)
            try AnkiExporter.setupInstructions.write(to: payload.appendingPathComponent("Anki Import Instructions.txt"),
                                                     atomically: true, encoding: .utf8)
        }
        try publishZIP(of: payload, in: staging, to: destination, keepParent: false)
    }

    private struct ModuleExportSnapshot: Sendable {
        var name: String
        var pdfCount = 0
        var annotatedPDFs: [(name: String, plan: PDFExportPlan, destination: URL)] = []
        var cardLectures: [Lecture] = []
    }

    private func snapshotModuleExport(moduleID: UUID, contents: ModuleExportContents,
                                      lecturesFolder: URL, sources: URL) throws -> ModuleExportSnapshot {
        try locked {
            let module = try moduleUnlocked(moduleID)
            let lectures = try lectureListUnlocked(in: module)
            let archivedFolder = lecturesFolder.appendingPathComponent("Archived", isDirectory: true)
            var snapshot = ModuleExportSnapshot(name: module.name)
            var archivedPDFCount = 0

            for lecture in lectures where lecture.pageCount > 0 {
                try Task.checkCancellation()
                let folder: URL
                let number: Int
                if lecture.isArchived {
                    if archivedPDFCount == 0 {
                        try FileManager.default.createDirectory(at: archivedFolder, withIntermediateDirectories: false)
                    }
                    archivedPDFCount += 1
                    folder = archivedFolder
                    number = archivedPDFCount
                } else {
                    guard let slot = module.lectureSlots[lecture.id] else {
                        throw LibraryError.invalid("A lecture is missing its module slot.")
                    }
                    folder = lecturesFolder
                    number = slot
                }

                let filename = Self.moduleExportPDFFilename(number: number, name: lecture.name)
                let destination = folder.appendingPathComponent(filename)
                let source = sourceURL(moduleID: moduleID, lectureID: lecture.id)
                let copy = sources.appendingPathComponent(lecture.id.uuidString).appendingPathExtension("pdf")
                let plan = lecturePDFExportPlan(lecture, source: copy, includeNotes: contents.includesNotes)
                do {
                    if plan.notesByPageIndex.isEmpty {
                        try FileManager.default.copyItem(at: source, to: destination)
                    } else {
                        try FileManager.default.copyItem(at: source, to: copy)
                        snapshot.annotatedPDFs.append((lecture.name, plan, destination))
                    }
                } catch {
                    throw Self.moduleExportLectureError(lecture.name, error: error)
                }
                snapshot.pdfCount += 1
            }
            if contents.includesFlashcards { snapshot.cardLectures = lectures }
            return snapshot
        }
    }

    private static func moduleExportLectureError(_ name: String, error: any Error) -> LibraryError {
        .unavailable("Couldn’t export “\(name)”. \(error.localizedDescription)")
    }

    private static func moduleExportPDFFilename(number: Int, name: String) -> String {
        let unsafe = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:\"<>|?*"))
        let clean = name.components(separatedBy: unsafe).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let shortened = String(decoding: clean.utf8.prefix(180), as: UTF8.self)
        let title = shortened.isEmpty ? "Lecture" : shortened
        return "\(String(format: "%02d", number)) - \(title).pdf"
    }
}
