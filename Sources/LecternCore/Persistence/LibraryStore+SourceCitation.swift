import Foundation

extension LibraryStore {
    /// Confirms a captured citation still points at the same indexed source content.
    /// This check does not consume the chat's full-read allowance.
    public func isChatSourceReferenceCurrent(_ reference: ChatSourceReference) throws -> Bool {
        try locked {
            let lecture = try readLecture(reference.moduleID, reference.lectureID)
            let index = SourceSearchIndex(rootURL: rootURL)
            if sqlite != nil {
                let module = try moduleUnlocked(lecture.moduleID)
                guard !module.isArchived, !lecture.isArchived else { return false }
                _ = try index.warmLecture(moduleName: module.name, lectureNumber: module.lectureSlots[lecture.id] ?? 1,
                                          lecture: lecture, pdfURL: sourceURL(moduleID: lecture.moduleID, lectureID: lecture.id))
            }
            guard let metadata = try index.metadata(for: lecture.id, moduleID: lecture.moduleID),
                  metadata.moduleID == reference.moduleID,
                  metadata.pageCount == lecture.pageCount,
                  metadata.pdfLayoutRevision == reference.pdfLayoutRevision else { return false }

            guard try index.matchesFrozenPDF(reference.pdfIdentity, moduleID: lecture.moduleID, lectureID: lecture.id) else {
                return false
            }

            switch reference.kind {
            case .slide:
                guard let page = reference.page, page > 0, page <= lecture.pageCount,
                      let document = try index.slide(moduleID: lecture.moduleID, lectureID: lecture.id, page: page) else { return false }
                return document.moduleID == reference.moduleID
                    && document.pdfLayoutRevision == reference.pdfLayoutRevision
                    && document.pdfLayoutRevision == lecture.pdfLayoutRevision
            case .card:
                return try index.cardMatches(reference: reference, lecture: lecture)
            }
        }
    }
}
