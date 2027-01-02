import Foundation
import LecternCore
import PDFKit

struct Page: Codable, Hashable, Comparable {
    let slot, page: Int
    var label: String { "\(slot).\(page)" }

    static func < (lhs: Page, rhs: Page) -> Bool { (lhs.slot, lhs.page) < (rhs.slot, rhs.page) }

    func valid(_ course: Manifest.Course) -> Bool {
        guard let lecture = course.lectures.first(where: { $0.slot == slot }) else { return false }
        return (1...lecture.pages).contains(page)
    }
}

struct Rubric: Codable {
    struct Source: Codable {
        let file, sha256, version: String
    }
    enum Support: String, Codable { case confirmed, supplement, unresolved }
    struct Objective: Codable {
        let id, section, objective, source, reference: String
        let support: Support
        let evidence: [Page]
    }

    let version: String
    let sources: [Source]
    let objectives: [Objective]

    static func read(_ course: Manifest.Course, in root: URL) throws -> Rubric {
        let rubric = try load(Self.self, root.appending(path: course.rubric))
        let files = Set(rubric.sources.map(\.file))
        try require(!rubric.version.isEmpty && !rubric.objectives.isEmpty && files.count == rubric.sources.count &&
                    Set(rubric.objectives.map(\.id)).count == rubric.objectives.count, "Missing or duplicate rubric IDs")
        var counts: [String: Int] = [:]
        for source in rubric.sources {
            let bytes = try Data(contentsOf: root.appending(path: source.file))
            try require(!source.version.isEmpty && digest(bytes) == source.sha256 &&
                        !course.lectures.contains { $0.sha256 == source.sha256 }, "Reference mismatch or lecture overlap")
            if source.file.lowercased().hasSuffix(".pdf") {
                guard let pdf = PDFDocument(data: bytes), pdf.pageCount > 0 else {
                    throw LibraryError.invalid("Invalid reference PDF")
                }
                counts[source.file] = pdf.pageCount
            }
        }
        for item in rubric.objectives {
            try require(files.contains(item.source) && [item.id, item.section, item.objective, item.reference].allSatisfy {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            } && (item.support == .confirmed) == !item.evidence.isEmpty &&
                item.evidence.allSatisfy { $0.valid(course) }, "Invalid objective or lecture evidence \(item.id)")
            if let count = counts[item.source] {
                try require((1...count).contains(Int(item.reference) ?? 0), "Invalid sheet page \(item.id)")
            }
        }
        return rubric
    }
}

/// One anonymous pool for both stages of a run. Identical skills receive the same decision,
/// so a second stochastic judge cannot manufacture losses on unchanged skills.
struct Pool: Codable {
    struct Skill: Codable, Hashable {
        let topic, task: String
        let pages: [Page]
    }
    struct Entry: Codable {
        let skill: Skill
        var readingIDs: [String] = []
        var finalIDs: [UUID] = []
    }
    var entries: [Int: Entry] = [:]

    init(_ run: Generation) throws {
        var index: [Skill: Entry] = [:]
        let course = run.plan.course
        for lecture in course.lectures {
            guard let reading = run.readings[lecture.slot] else { throw LibraryError.invalid("Missing lecture") }
            for (position, candidate) in reading.enumerated() {
                let pages = Set(candidate.pages.map { Page(slot: lecture.slot, page: $0) }).sorted()
                let skill = Skill(topic: candidate.concept, task: candidate.task, pages: pages)
                index[skill, default: Entry(skill: skill)].readingIDs.append("\(lecture.slot)-\(position + 1)")
            }
        }
        for topic in run.map.topics {
            for part in topic.parts {
                let pages = try part.sources.map { page in
                    guard let slot = run.slots[page.lectureID] else { throw LibraryError.invalid("Foreign lecture") }
                    return Page(slot: slot, page: page.page)
                }
                let skill = Skill(topic: topic.title, task: part.title, pages: Set(pages).sorted())
                index[skill, default: Entry(skill: skill)].finalIDs.append(part.id)
            }
        }
        let sorted = try index.values.map { (try digest(encoded($0.skill)), $0) }.sorted { $0.0 < $1.0 }
        for (i, pair) in sorted.enumerated() {
            let pages = pair.1.skill.pages
            try require(!pages.isEmpty && pages.allSatisfy { $0.valid(course) }, "Invalid map evidence")
            entries[i + 1] = pair.1
        }
        let ids = entries.values.flatMap(\.finalIDs)
        try require(!ids.isEmpty && Set(ids).count == ids.count, "Empty map or duplicate part ID")
    }

    var blinded: [Int: Skill] { entries.mapValues(\.skill) }

    func counts(final: Bool) -> [Int: Int] {
        entries.mapValues { final ? $0.finalIDs.count : $0.readingIDs.count }.filter { $0.value > 0 }
    }
}
