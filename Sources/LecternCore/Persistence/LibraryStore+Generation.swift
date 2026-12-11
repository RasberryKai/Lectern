import Foundation

extension LibraryStore {
    func generationCoveredFronts(moduleID: UUID, excludingLectureID: UUID?,
                                 excludingFullSourceIDs: Set<UUID> = []) throws -> [String] {
        try lectures(in: moduleID).filter { $0.id != excludingLectureID && !excludingFullSourceIDs.contains($0.id) }
            .flatMap(\.cards).filter { $0.verdict != .bad && !$0.isSuperseded }.map(\.front)
    }

    public func generationCoveredCardCount(moduleID: UUID, excludingLectureID: UUID? = nil,
                                           excludingFullSourceIDs: Set<UUID> = []) throws -> Int {
        try generationCoveredFronts(moduleID: moduleID, excludingLectureID: excludingLectureID,
                                    excludingFullSourceIDs: excludingFullSourceIDs).count
    }

    func generationSupportingMaterial(_ selection: ChatSources, excludingLectureID lectureID: UUID) throws
        -> (material: [GenerationSupportingMaterial], fullSourceIDs: Set<UUID>) {
        guard !selection.isEmpty else { return ([], []) }
        let catalog = try chatSourceCatalog()
        let selected = selection.selectedLectures(in: catalog, excluding: lectureID)
        let selectedIDs = Set(selected.map(\.id))
        guard selection.lectureIDs.allSatisfy({ $0 == lectureID || selectedIDs.contains($0) }),
              Set(selection.wholeModuleIDs).isSubset(of: Set(catalog.map(\.id))) else {
            throw AIError.configuration("A supporting lecture or module is no longer available. Update your supporting sources and try again.")
        }
        let index = SourceSearchIndex(rootURL: rootURL)
        var fullSources: [FullChatSourceContent] = []
        let material = try selected.compactMap { source -> GenerationSupportingMaterial? in
            try Task.checkCancellation()
            if let full = selection.fullLectures[source.id] {
                let content = try fullSourceContent(source, selection: full)
                fullSources.append(content)
                return content.text.isEmpty ? nil : .init(kind: .lecture, name: content.name, text: content.text, isFullSource: true)
            }
            return try locked {
                let lecture = try readLecture(source.moduleID, source.id)
                guard !lecture.isArchived else { throw AIError.configuration("“\(source.name)” is no longer available as a supporting source.") }
                let pdfURL = sourceURL(moduleID: source.moduleID, lectureID: source.id)
                _ = try index.warmLecture(moduleName: source.moduleName, lectureNumber: source.number,
                                          lecture: lecture, pdfURL: pdfURL)
                let slides: [Int: String]
                if lecture.pageCount > 0 {
                    guard let frozen = try index.cachedSlideTexts(moduleID: source.moduleID, lectureID: source.id,
                                                                   pdfLayoutRevision: lecture.pdfLayoutRevision,
                                                                   pageCount: lecture.pageCount) else {
                        throw AIError.configuration("“\(source.name)” changed while preparing generation. Try again.")
                    }
                    slides = frozen
                } else {
                    slides = [:]
                }
                let slideText = slides.keys.sorted().compactMap { slides[$0] }.joined(separator: "\n\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let cards = lecture.cards.filter { $0.verdict == .good && !$0.isSuperseded }
                    .map { "Question: \($0.front)\nAnswer: \($0.back)" }.joined(separator: "\n\n")
                guard !slideText.isEmpty || !cards.isEmpty else {
                    throw AIError.configuration("“\(lecture.name)” has no readable slide text or approved flashcards to send.")
                }
                let excerpt = GenerationSupportingMaterial.excerpt
                let text: String
                if cards.isEmpty {
                    text = excerpt(slideText, GenerationSupportingMaterial.characterLimit)
                } else if slideText.isEmpty {
                    text = excerpt(cards, GenerationSupportingMaterial.characterLimit)
                } else {
                    let limit = GenerationSupportingMaterial.characterLimit
                    text = "Lecture text:\n" + excerpt(slideText, limit * 2 / 3)
                        + "\n\nApproved card examples:\n" + excerpt(cards, limit / 3)
                }
                return .init(kind: .lecture, name: "\(source.moduleName) · \(lecture.name)", text: text)
            }
        }
        try FullChatSourceContent.validateBudget(fullSources)
        return (material, Set(fullSources.map { $0.source.id }))
    }
}
