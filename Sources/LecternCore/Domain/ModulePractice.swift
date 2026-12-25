import Foundation

/// An immutable snapshot derived from source links and completed attempts.
/// Planning never reads PDFs, starts a model request or writes a schedule.
package struct ModulePractice: Sendable {
    struct Candidate: Sendable {
        let id, skill, file, topic: UUID
        let index: Int
    }

    package struct Plan: Sendable {
        let picks: [Candidate]
        package let reviews: Int
        package let repeating: Bool
        package var count: Int { picks.count }
        package var ids: [UUID] { picks.map(\.id) }
        package func matches(_ id: UUID, sheet: PracticePilot, index: Int) -> Bool {
            picks.contains { $0.id == id && $0.topic == sheet.topicID && $0.file == sheet.fileID && $0.index == index }
        }

        package func includes(_ sheet: PracticePilot) -> Bool {
            picks.contains { $0.file == sheet.fileID && $0.topic == sheet.topicID }
        }
    }

    private struct Review: Sendable {
        let candidate: Candidate
        let due: Date
        let retention: Bool
    }
    private let settings: PracticeSettings
    private let reviews: [Review]
    private let unseen: [Candidate]
    private let repeatOrder: [Candidate]

    package init(catalog: PracticeCatalog, record: PracticeRecord?, settings: PracticeSettings = PracticeSettings()) {
        self.init(catalog: catalog, record: record, settings: settings, scheduling: .current)
    }

    init(catalog: PracticeCatalog, record: PracticeRecord?, settings: PracticeSettings = PracticeSettings(),
         scheduling: PracticeScheduling) {
        self.settings = scheduling == .spaced ? settings : PracticeSettings()
        var last = [UUID: Int]()
        for (index, attempt) in (record?.attempts ?? []).enumerated() { last[attempt.taskID] = index }
        var seen = Set<UUID>()
        var candidates = [Candidate]()
        var groups = [UUID: [Candidate]]()
        var skills = [UUID]()
        for sheet in catalog.sheets(for: .module) {
            for (index, entry) in sheet.entries.enumerated() {
                let id = sheet.taskID(entry)
                guard seen.insert(id).inserted else { continue }
                for skill in entry.skills {
                    let candidate = Candidate(id: id, skill: skill, file: sheet.fileID, topic: sheet.topicID, index: index)
                    if skill == entry.skillID { candidates.append(candidate) }
                    guard scheduling == .spaced else { continue }
                    if groups[skill] == nil { skills.append(skill) }
                    groups[skill, default: []].append(candidate)
                }
            }
        }
        guard scheduling == .spaced else {
            let done = catalog.completion(for: record).finished
            unseen = candidates.filter { !done.contains($0.id) }
            repeatOrder = []
            reviews = []
            return
        }
        unseen = candidates.filter { last[$0.id] == nil }
        repeatOrder = candidates.sorted { last[$0.id, default: -1] < last[$1.id, default: -1] }
        let history = record?.skillHistory ?? [:]
        let sources = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0.file) })
        var scheduled = [Review]()
        for skill in skills {
            guard let result = history[skill], let due = result.reviewDate(scheduling: scheduling),
                  let choices = groups[skill] else { continue }
            // Prefer a new example, then a different sheet, then a different
            // question, then the least recently attempted. Stable source order breaks ties.
            func rank(_ c: Candidate) -> (Int, Int, Int, Int) {
                (last[c.id] == nil ? 0 : 1, c.file == sources[result.lastTask] ? 1 : 0,
                 c.id == result.lastTask ? 1 : 0, last[c.id] ?? -1)
            }
            if let pick = choices.min(by: { rank($0) < rank($1) }) {
                scheduled.append(Review(candidate: pick, due: due, retention: result.retained))
            }
        }
        // One worksheet can review several skills. Queue it once, at the earliest due date.
        var queued = Set<UUID>()
        reviews = scheduled.sorted { $0.due < $1.due }.filter { queued.insert($0.candidate.id).inserted }
    }

    /// The module queue stays local. Only a separate, explicit recap action
    /// starts generation, using the same scope, inventory and quota as a topic.
    package static func challenge(module: Module, workspace: ModuleWorkspace, catalog: PracticeCatalog,
                                  now: Date = Date()) -> VariantScope? {
        var owners: [UUID: UUID] = [:]
        var skills = [UUID]()
        for topic in catalog.topics {
            for skill in topic.visibleSkills where catalog.hasWorksheet(skill.id) || !workspace.citations(skill, module: module).isEmpty {
                skills.append(skill.id)
                owners[skill.id] = topic.id
            }
        }
        let order = PracticeRecord.priority(skills, record: workspace.practice, now: now)
        for id in order {
            if let topic = owners[id],
               let scope = VariantScope(module: module, workspace: workspace, catalog: catalog, topicID: topic, skillID: id) {
                return scope
            }
        }
        return nil
    }

    package func plan(now: Date) -> Plan {
        var rng = SystemRandomNumberGenerator()
        return plan(now: now, using: &rng)
    }

    func plan<R: RandomNumberGenerator>(now: Date, using rng: inout R) -> Plan {
        let due = reviews.prefix { $0.due <= now }
        let reserved = Set(due.map(\.candidate.id))
        // One review per due skill. Round-robin untouched questions across skills.
        var used = Set<UUID>()
        var fresh = unseen.filter { !reserved.contains($0.id) }
        var weak = due.filter { !$0.retention }.map(\.candidate)
        var solid = due.filter(\.retention).map(\.candidate)
        if settings.shuffle {
            weak.shuffle(using: &rng)
            fresh.shuffle(using: &rng)
            solid.shuffle(using: &rng)
        }
        if weak.isEmpty && solid.isEmpty && fresh.isEmpty {
            var picks = Array(repeatOrder.prefix(settings.length))
            if settings.shuffle { picks.shuffle(using: &rng) }
            return Plan(picks: picks, reviews: 0, repeating: !picks.isEmpty)
        }
        var picks = [Candidate]()
        var reviewed = 0
        for slot in 0..<settings.length {
            let kind = slot % 5
            let next: Candidate
            if !solid.isEmpty && (kind == 4 || (weak.isEmpty && fresh.isEmpty)) {
                next = solid.removeFirst()
                reviewed += 1
            } else if !weak.isEmpty && (kind == 0 || kind == 2 || fresh.isEmpty) {
                next = weak.removeFirst()
                reviewed += 1
            } else if !fresh.isEmpty {
                if !fresh.contains(where: { !used.contains($0.skill) }) { used.removeAll() }
                let index = fresh.firstIndex { !used.contains($0.skill) && $0.skill != picks.last?.skill }
                    ?? fresh.firstIndex { !used.contains($0.skill) } ?? 0
                next = fresh.remove(at: index)
            } else { break }
            used.insert(next.skill)
            picks.append(next)
        }
        return Plan(picks: picks, reviews: reviewed, repeating: false)
    }
}
