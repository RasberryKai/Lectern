import Foundation

extension LibraryStore {
    public func chatSourceCatalog() throws -> [ChatSourceModule] {
        let snapshot = try locked {
            try modulesUnlocked().map { module in (module, try lectureListUnlocked(in: module)) }
        }
        let index = SourceSearchIndex(rootURL: rootURL)
        return snapshot.map { module, allLectures in
            let lectures = allLectures.filter { !$0.isArchived }
            let slots = module.resolvedLectureSlots(for: lectures.map(\.id))
            let sources = lectures.compactMap { lecture -> ChatSourceLecture? in
                guard let number = slots[lecture.id] else { return nil }
                return ChatSourceLecture(
                    id: lecture.id, moduleID: module.id, moduleName: module.name, name: lecture.name,
                    number: number, slideCount: lecture.pageCount,
                    approvedCardCount: lecture.cards.filter { $0.verdict == .good && !$0.isSuperseded }.count,
                    hasSearchableSlideText: lecture.pageCount == 0 ? false :
                        (try? index.hasSlideText(moduleID: module.id, lectureID: lecture.id,
                                                pdfLayoutRevision: lecture.pdfLayoutRevision, pageCount: lecture.pageCount))
                )
            }.sorted { $0.number < $1.number }
            return ChatSourceModule(id: module.id, name: module.name, isArchived: module.isArchived,
                                    plannedLectureCount: module.plannedLectureCount, lectures: sources)
        }
    }

    func chatSlideTexts(for lecture: Lecture) throws -> [Int: String] {
        guard lecture.pageCount > 0 else { return [:] }
        return try locked {
            let latest = try readLecture(lecture.moduleID, lecture.id)
            guard latest.pdfLayoutRevision == lecture.pdfLayoutRevision, latest.pageCount == lecture.pageCount else {
                throw LectureError.staleSnapshot
            }
            let index = SourceSearchIndex(rootURL: rootURL)
            if let texts = try index.cachedSlideTexts(moduleID: lecture.moduleID, lectureID: lecture.id,
                                                      pdfLayoutRevision: lecture.pdfLayoutRevision, pageCount: lecture.pageCount) {
                return texts
            }
            let module = try moduleUnlocked(lecture.moduleID)
            _ = try index.warmLecture(moduleName: module.name, lectureNumber: module.lectureSlots[lecture.id] ?? 1,
                                      lecture: latest, pdfURL: sourceURL(moduleID: module.id, lectureID: lecture.id))
            return try index.cachedSlideTexts(moduleID: module.id, lectureID: lecture.id,
                                              pdfLayoutRevision: lecture.pdfLayoutRevision, pageCount: lecture.pageCount) ?? [:]
        }
    }

    public func prepareChatSources(_ lectures: [ChatSourceLecture]) throws {
        let index = SourceSearchIndex(rootURL: rootURL)
        for source in lectures {
            try Task.checkCancellation()
            try locked {
                let lecture = try readLecture(source.moduleID, source.id)
                _ = try index.warmLecture(moduleName: source.moduleName, lectureNumber: source.number,
                                          lecture: lecture, pdfURL: sourceURL(moduleID: source.moduleID, lectureID: source.id))
            }
        }
    }
}
