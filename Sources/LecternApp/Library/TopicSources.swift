import Foundation
import LecternCore

struct TopicSource: Identifiable {
    enum Group: String, CaseIterable {
        case lectures = "Lectures", other = "Other material", practice = "Practice material"
    }

    struct Page {
        let number: Int
        let skills: [TopicMap.Part]
        var sentence: String?
        var question: Int?
        var metadata = ""

        var label: String { question.map { "Question \($0)" } ?? String(number) }
    }

    let id: UUID
    let name: String
    let group: Group
    let pages: [Page]
    var file: PracticeFile?

    var count: String {
        if group != .practice {
            return pages.count == 1 ? "Page \(pages[0].number)" : "\(pages.count) pages"
        }
        if pages.count == 1 { return pages[0].label }
        var ranges: [ClosedRange<Int>] = []
        for n in pages.compactMap(\.question) {
            if let last = ranges.last, last.upperBound + 1 == n {
                ranges[ranges.count - 1] = last.lowerBound...n
            } else {
                ranges.append(n...n)
            }
        }
        return "Questions " + ranges.map {
            $0.count < 3 ? $0.map(String.init).joined(separator: ", ") : "\($0.lowerBound)–\($0.upperBound)"
        }.joined(separator: ", ")
    }

    var tileDetail: String {
        guard group == .practice, pages.count == 1, !pages[0].metadata.isEmpty else { return count }
        return count + ": " + pages[0].metadata
    }

    static func practice(_ file: PracticeFile, numbers: [Int], skills: [Int: [TopicMap.Part]] = [:]) -> TopicSource? {
        let pages = numbers.compactMap { number -> Page? in
            guard number > 0, number <= file.questions.count else { return nil }
            let question = file.questions[number - 1]
            let metadata = [question.type, question.marks.map { Format.count($0, "mark") } ?? ""]
                .filter { !$0.isEmpty }.joined(separator: ", ")
            return Page(number: question.page, skills: skills[number] ?? [], question: number, metadata: metadata)
        }
        guard !pages.isEmpty else { return nil }
        return TopicSource(id: file.id, name: file.name, group: .practice, pages: pages, file: file)
    }

    static func list(topic: TopicMap.Topic, lectures: [LectureRowSummary], files: [PracticeFile],
                     evidence: [TopicMap.Evidence]) -> [TopicSource] {
        let skills = topic.visibleSkills
        func page(_ id: UUID, _ number: Int, other: Bool) -> Page {
            let uses = skills.filter { skill in
                if other { return skill.supportingPages.contains { $0.fileID == id && $0.page == number } }
                return skill.sources.contains { $0.lectureID == id && $0.page == number }
            }
            let sentence = topic.detail?.sentences?.first { $0.source.lectureID == id && $0.source.page == number }
            return Page(number: number, skills: uses, sentence: sentence?.text)
        }
        var result = topic.lectures.compactMap { lecture -> TopicSource? in
            guard let row = lectures.first(where: { $0.id == lecture.id && !$0.isArchived }) else { return nil }
            return TopicSource(id: row.id, name: row.name, group: .lectures,
                               pages: lecture.pages.map { page(row.id, $0, other: false) })
        }
        let notes = Dictionary(grouping: skills.flatMap(\.supportingPages), by: \.fileID)
        for file in files where file.kind == .other {
            guard let links = notes[file.id] else { continue }
            let pages = Set(links.map(\.page)).sorted().map { page(file.id, $0, other: true) }
            result.append(TopicSource(id: file.id, name: file.name, group: .other, pages: pages, file: file))
        }
        let byID = Dictionary(uniqueKeysWithValues: skills.map { ($0.id, $0) })
        var order: [UUID] = []
        var matches: [UUID: [Int: [TopicMap.Part]]] = [:]
        for link in evidence {
            guard let id = link.partID, let skill = byID[id] else { continue }
            if matches[link.fileID] == nil { order.append(link.fileID) }
            matches[link.fileID, default: [:]][link.question, default: []].append(skill)
        }
        for id in order {
            guard let file = files.first(where: { $0.id == id && $0.kind != .other }), let questions = matches[id],
                  let source = practice(file, numbers: questions.keys.sorted(), skills: questions) else { continue }
            result.append(source)
        }
        return result
    }
}

struct PagePreview: Identifiable {
    let id = UUID()
    let moduleID: UUID
    let sources: [TopicSource]
    var sourceIndex: Int
    var pageIndex = 0

    var source: TopicSource { sources[sourceIndex] }
    var page: TopicSource.Page { source.pages[pageIndex] }
    var position: Int { sources.prefix(sourceIndex).reduce(pageIndex + 1) { $0 + $1.pages.count } }
    var total: Int { sources.reduce(0) { $0 + $1.pages.count } }

    mutating func jump(_ index: Int, memory: [UUID: Int]) {
        guard sources.indices.contains(index) else { return }
        sourceIndex = index
        let remembered = memory[source.id] ?? 0
        pageIndex = source.pages.indices.contains(remembered) ? remembered : 0
    }

    mutating func step(_ delta: Int) {
        if source.pages.indices.contains(pageIndex + delta) {
            pageIndex += delta
        } else if sources.indices.contains(sourceIndex + delta) {
            sourceIndex += delta
            pageIndex = delta > 0 ? 0 : source.pages.count - 1
        }
    }

    var links: [(source: Int, pages: [Int])] {
        let ids = Set(page.skills.map(\.id))
        return sources.indices.compactMap { index in
            let source = sources[index]
            guard source.group == .practice else { return nil }
            let pages = source.pages.indices.filter { i in source.pages[i].skills.contains { ids.contains($0.id) } }
            return pages.isEmpty ? nil : (index, pages)
        }
    }
}
