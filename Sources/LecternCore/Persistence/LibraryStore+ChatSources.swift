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

    public func chatSourceDetail(_ source: ChatSourceLecture) throws -> ChatSourceDetail {
        try fullSourceContent(source, selection: .init()).detail
    }

    func fullSourceContent(_ source: ChatSourceLecture, selection: ChatSourceFullSelection) throws -> FullChatSourceContent {
        try Task.checkCancellation()
        return try locked {
            let lecture = try readLecture(source.moduleID, source.id)
            guard !lecture.isArchived else {
                throw AIError.configuration("“\(source.name)” is no longer available as a source.")
            }
            let slideText = selection.includeSlides ? try fullSourceSlideText(source, lecture: lecture) : ""
            let activeCards = lecture.cards.filter { !$0.isSuperseded }
            let cards = try activeCards.enumerated().compactMap { offset, card -> FullChatSourceContent.CardEntry? in
                guard card.verdict == .good, selection.includesCard(card.id) else { return nil }
                let number = offset + 1
                let text = try FullChatSourceContent.CardPayload.encode(card, number: number)
                return .init(option: .init(id: card.id, number: number, front: card.front,
                                          tokens: ChatSourceDetail.estimate(text + "\n")), text: text,
                             revisionID: card.currentRevisionID)
            }
            return FullChatSourceContent(source: source, slideText: slideText, cards: cards, slideCount: lecture.pageCount)
        }
    }

    private func fullSourceSlideText(_ source: ChatSourceLecture, lecture: Lecture) throws -> String {
        guard lecture.pageCount > 0 else { return "" }
        let index = SourceSearchIndex(rootURL: rootURL)
        _ = try index.warmLecture(moduleName: source.moduleName, lectureNumber: source.number,
                                  lecture: lecture, pdfURL: sourceURL(moduleID: source.moduleID, lectureID: source.id))
        guard let slides = try index.cachedSlideTexts(moduleID: source.moduleID, lectureID: source.id,
                                                     pdfLayoutRevision: lecture.pdfLayoutRevision, pageCount: lecture.pageCount) else {
            throw AIError.configuration("“\(source.name)” changed while preparing source text. Try again.")
        }
        let notes = Dictionary(uniqueKeysWithValues: lecture.slides.map { ($0.pageIndex + 1, $0.note) })
        return slides.keys.sorted().map { page in
            let note = notes[page] ?? ""
            return "[Slide \(page)]\n\(slides[page] ?? "")" + (note.isEmpty ? "" : "\nNote: \(note)")
        }.joined(separator: "\n\n")
    }
}

struct FullChatSourceContent {
    struct CardPayload: Encodable {
        let number: Int
        let front: String
        let back: String
        let solve: SolveDraft?
        let mathInterpretations: [String: MathInterpretation]?

        static func encode(_ card: Card, number: Int) throws -> String {
            try ChatContextJSON.encode(Self(number: number, front: card.front, back: card.back,
                                            solve: card.solve?.draft,
                                            mathInterpretations: card.mathInterpretations.isEmpty ? nil : card.mathInterpretations))
        }
    }

    struct CardEntry {
        let option: ChatSourceCardOption
        let text: String
        let revisionID: UUID?

        func matches(_ card: Card) throws -> Bool {
            guard option.id == card.id, revisionID == card.currentRevisionID else { return false }
            return try text == CardPayload.encode(card, number: option.number)
        }
    }

    let source: ChatSourceLecture
    let slideText: String
    let cards: [CardEntry]
    let slideCount: Int

    var name: String { "\(source.moduleName) · \(source.name)" }

    var text: String {
        let slides = slideText.isEmpty ? nil : "Slide text and notes:\n\(slideText)"
        let approved = cards.isEmpty ? nil : "Approved flashcards:\n" + cards.map(\.text).joined(separator: "\n")
        return [slides, approved].compactMap { $0 }.joined(separator: "\n\n")
    }

    var detail: ChatSourceDetail {
        ChatSourceDetail(slideCount: slideCount, slideTokens: ChatSourceDetail.estimate(slideText),
                         cards: cards.map(\.option))
    }

    var estimatedTokens: Int {
        detail.estimatedTokens(for: .init(includeSlides: !slideText.isEmpty))
    }

    static func validateBudget(_ sources: [Self]) throws {
        guard sources.reduce(0, { $0 + $1.estimatedTokens }) <= ChatSourceFullSelection.tokenLimit else {
            throw AIError.limit("The selected sources exceed the 40,000-token estimate for Read in full. Untick slides or cards, or switch a lecture back to search.")
        }
    }
}
