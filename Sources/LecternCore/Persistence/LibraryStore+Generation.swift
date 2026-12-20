import Foundation

extension LibraryStore {
    func selectedReferences(_ selection: ChatSources, excludingLectureID lectureID: UUID) throws -> [ChatSourceLecture] {
        guard !selection.isEmpty else { return [] }
        let catalog = try chatSourceCatalog()
        let selected = selection.selectedLectures(in: catalog, excluding: lectureID)
        let selectedIDs = Set(selected.map(\.id))
        guard selection.lectureIDs.allSatisfy({ $0 == lectureID || selectedIDs.contains($0) }),
              Set(selection.wholeModuleIDs).isSubset(of: Set(catalog.map(\.id))) else {
            throw AIError.configuration("A supporting lecture or module is no longer available. Update your supporting sources and try again.")
        }
        return selected
    }

    func freezeReferences(_ selected: [ChatSourceLecture], selection: ChatSources,
                          directory: URL, focusOnlyLectureID: UUID? = nil) throws -> SourceSearchService? {
        guard !selected.isEmpty else { return nil }
        try prepareChatSources(selected)
        var notes: [UUID: [Int: String]] = [:]
        for source in selected where source.id != focusOnlyLectureID && selection.fullLectures[source.id]?.includeSlides != false {
            try Task.checkCancellation()
            let lecture = try loadLecture(moduleID: source.moduleID, lectureID: source.id)
            notes[source.id] = Dictionary(uniqueKeysWithValues: lecture.slides.filter { !$0.note.isEmpty }.map { ($0.pageIndex + 1, $0.note) })
        }
        return try SourceSearchService.freeze(index: SourceSearchIndex(rootURL: rootURL), jobDirectory: directory,
            lectures: selected, focusOnlyLectureID: focusOnlyLectureID, restrictions: selection.fullLectures, notes: notes)
    }
}
