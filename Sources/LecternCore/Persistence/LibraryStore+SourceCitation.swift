import Foundation

extension LibraryStore {
    /// Confirms a captured citation still points at the same indexed source content.
    /// This check does not consume the chat's full-read allowance.
    public func isChatSourceReferenceCurrent(_ reference: ChatSourceReference) throws -> Bool {
        try locked {
            let lecture = try readLecture(reference.moduleID, reference.lectureID)
            let index = SourceSearchIndex(rootURL: rootURL)
            guard let metadata = try index.metadata(for: lecture.id),
                  metadata.moduleID == reference.moduleID,
                  metadata.pageCount == lecture.pageCount,
                  metadata.pdfLayoutRevision == reference.pdfLayoutRevision else { return false }

            if lecture.pageCount > 0 {
                guard let expectedIdentity = reference.pdfIdentity,
                      metadata.pdfIdentity == expectedIdentity,
                      try index.livePDFIdentity(moduleID: lecture.moduleID, lectureID: lecture.id) == expectedIdentity else { return false }
            } else if reference.pdfIdentity != nil {
                return false
            }

            switch reference.kind {
            case .slide:
                guard let page = reference.page, page > 0, page <= lecture.pageCount,
                      let document = try index.slide(lectureID: lecture.id, page: page) else { return false }
                return document.moduleID == reference.moduleID
                    && document.pdfLayoutRevision == reference.pdfLayoutRevision
                    && document.pdfLayoutRevision == lecture.pdfLayoutRevision
            case .card:
                return try index.cardMatches(reference: reference, lecture: lecture)
            }
        }
    }
}
