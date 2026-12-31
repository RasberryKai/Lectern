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
                var item = ChatSourceLecture(lecture, in: module, number: number)
                item.hasSearchableSlideText = lecture.pageCount == 0 ? false :
                    (try? index.hasSlideText(moduleID: module.id, lectureID: lecture.id,
                                            pdfLayoutRevision: lecture.pdfLayoutRevision, pageCount: lecture.pageCount))
                return item
            }.sorted { $0.number < $1.number }
            return ChatSourceModule(id: module.id, name: module.name, isArchived: module.isArchived,
                                    plannedLectureCount: module.plannedLectureCount, lectures: sources)
        }
    }

    func chatSlideTexts(for lecture: Lecture) throws -> [Int: String] {
        guard lecture.pageCount > 0 else { return [:] }
        // A cache miss is handled by the same PDFKit pass that freezes the images.
        return try locked(openRecords: false) {
            let index = SourceSearchIndex(rootURL: rootURL)
            return try index.cachedSlideTexts(moduleID: lecture.moduleID, lectureID: lecture.id,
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

extension ChatSourceLecture {
    init(_ lecture: Lecture, in module: Module, number: Int) {
        self.init(id: lecture.id, moduleID: module.id, moduleName: module.name, name: lecture.name,
                  number: number, slideCount: lecture.pageCount,
                  approvedCardCount: lecture.cards.count { $0.verdict == .good && $0.isVisibleFlashcard })
    }
}
