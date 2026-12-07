import Foundation

extension LibraryStore {
    public func exportLecturePDF(moduleID: UUID, lectureID: UUID, includeNotes: Bool, to url: URL) async throws {
        try assertExternalDestination(url)
        let fileManager = FileManager.default
        let snapshotDirectory = fileManager.temporaryDirectory.appendingPathComponent("lectern-pdf-export-\(UUID())")
        try fileManager.createDirectory(at: snapshotDirectory, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
        defer { try? fileManager.removeItem(at: snapshotDirectory) }

        // Copy the PDF and read its notes under the same lock so an edit cannot
        // change the page order between reading the notes and rendering them.
        let plan = try locked {
            let lecture = try readLecture(moduleID, lectureID)
            guard lecture.pageCount > 0 else { throw LibraryError.invalid("This lecture has no slides to export.") }

            let source = sourceURL(moduleID: moduleID, lectureID: lectureID)
            let snapshot = snapshotDirectory.appendingPathComponent("source.pdf")
            try FileManager.default.copyItem(at: source, to: snapshot)
            return lecturePDFExportPlan(lecture, source: snapshot, includeNotes: includeNotes)
        }

        if plan.notesByPageIndex.isEmpty {
            try Data(contentsOf: plan.sourceURL, options: .mappedIfSafe).write(to: url, options: .atomic)
        } else {
            _ = try await PDFExporter().export(plan, to: url)
        }
    }

    func lecturePDFExportPlan(_ lecture: Lecture, source: URL, includeNotes: Bool) -> PDFExportPlan {
        let notes = includeNotes ? Dictionary(uniqueKeysWithValues: lecture.slides.compactMap { slide in
            slide.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : (slide.pageIndex, slide.note)
        }) : [:]
        return PDFExportPlan(sourceURL: source, managedProjectsRootURL: rootURL,
                             selectedPageIndices: Array(0..<lecture.pageCount), notesByPageIndex: notes)
    }
}
