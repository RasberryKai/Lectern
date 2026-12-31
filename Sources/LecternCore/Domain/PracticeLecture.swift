import Foundation
import PDFKit

extension ModuleWorkspace {
    package func citations(_ skill: TopicMap.Part, module: Module) -> [TopicMap.Page] {
        var seen = Set<TopicMap.Page>()
        return Array(skill.sources.filter { page in
            page.page > 0 && module.lectureSlots[page.lectureID] != nil &&
            !excluded.contains(page.lectureID) && map?.readings[page.lectureID]?.digest.isEmpty == false &&
            seen.insert(page).inserted
        }.prefix(6))
    }

    // A closed vocabulary preserves question form without copying answers or instructions.
    func styleExamples(for skill: UUID) -> [String] {
        var examples = [String]()
        for link in map?.evidence ?? [] where link.partID == skill {
            guard let file = files.first(where: { $0.id == link.fileID }),
                  file.kind == .exam || file.kind == .exercises, file.validIndex,
                  (1...file.questions.count).contains(link.question) else { continue }
            let question = file.questions[link.question - 1]
            let words = Set(question.text.lowercased().prefix(800).split { !$0.isLetter }.map(String.init))
            let verbs = ["calculate","find","explain","compare","justify","prove","derive","estimate","interpret","identify"].filter(words.contains)
            let form = question.text.contains("(b)") ? "multipart" : "single prompt"
            let marks = question.marks.flatMap { (1...100).contains($0) ? "\($0) marks" : nil }
            examples.append(([form] + verbs + [marks].compactMap { $0 }).joined(separator: ", "))
            if examples.count == 3 { break }
        }
        return examples
    }
}

extension LibraryStore {
    func citedText(_ scope: VariantScope) throws -> (sources: [String], lectures: [String]) {
        var labels = [String]()
        var titles = [UUID: String]()
        var result = [String]()
        var docs = [UUID: PDFDocument]()
        for ref in scope.references {
            guard let digest = ref.lectureDigest else { continue }
            try Task.checkCancellation()
            let id = ref.fileID
            if docs[id] == nil {
                let lecture = try loadEditableLecture(moduleID: scope.moduleID, lectureID: id)
                let url = sourceURL(moduleID: scope.moduleID, lectureID: id)
                guard lecture.moduleID == scope.moduleID, !lecture.isArchived,
                      try LibraryLayout.assetHash(url) == digest,
                      let doc = PDFDocument(url: url) else { throw VariantFailure.noSource }
                titles[id] = String(lecture.name.prefix(128))
                docs[id] = doc
            }
            guard let doc = docs[id], (1...doc.pageCount).contains(ref.page) else { throw VariantFailure.noSource }
            let text = doc.page(at: ref.page - 1)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let title = titles[id], let slot = scope.lectureSlots[id] else { throw VariantFailure.noSource }
            labels.append("Lecture slot \(slot), \(title), slide \(ref.page)")
            result.append(String(text.prefix(2200)))
        }
        if !result.isEmpty && !result.contains(where: { $0.filter(\.isLetter).count >= 12 }) {
            throw VariantFailure.noSource
        }
        return (result, labels)
    }
}
