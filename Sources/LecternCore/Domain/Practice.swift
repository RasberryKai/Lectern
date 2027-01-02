import Foundation

/// Prepared material only. Source selection and session planning belong to the caller.
public struct PracticeTask: Codable, Equatable, Identifiable, Sendable {
    public struct Formula: Codable, Equatable, Sendable {
        public var label, denominator: String
        public var numeratorExamples: [String]
    }

    public enum Field: Codable, Equatable, Sendable {
        case solve(SolveCaseContent)
        case matching(rows: [String], columns: [String], key: [Int])
        case formula([Formula])
        case written
    }

    public struct Part: Codable, Equatable, Sendable {
        public var skillID: UUID
        public var name, prompt, hint, solution: String
        public var field: Field
        public var given: String?
        package var rubrics: [PracticeRubric]? = nil
        var generatedKey: VariantAnswer? = nil
    }

    public var id = UUID()
    public var source, title, facts: String
    public var table: [[String]] = []
    public var parts: [Part]
    public var requiresOriginal: Bool?
    var overlay: PartOverlay? = nil
}

public enum PracticeVerdict: String, Codable, CaseIterable, Sendable {
    case gotIt = "Got it", missed = "Missed", partly = "Partly"
}

public enum PracticeScope: Codable, Equatable, Sendable {
    case topic(UUID), theme(UUID), module
}

public struct PracticeAttempt: Codable, Equatable, Sendable {
    public struct Response: Codable, Equatable, Sendable {
        public let answers: [SolveAnswer]
        public let verdict: PracticeVerdict
        public let helped: Bool
        // Earlier dev releases marked skipped slots and prerequisite-only ratings this way.
        package var unassessed: Bool? = nil
        // A successful retry is visible in the run, but earns no extra mastery.
        package var retried: Bool? = nil
        package private(set) var observations: [PracticeObservation]?

        package init(answers: [SolveAnswer], helped: Bool, observations: [PracticeObservation]) {
            let scored = observations.compactMap(\.verdict)
            let summary = scored.first.flatMap { first in scored.allSatisfy { $0 == first } ? first : nil }
            self.init(answers: answers, verdict: summary ?? .partly, helped: helped)
            self.observations = observations
        }

        public init(answers: [SolveAnswer], verdict: PracticeVerdict, helped: Bool) {
            self.answers = answers
            self.verdict = verdict
            self.helped = helped
        }
    }

    public let sessionID, taskID: UUID
    // Older builds can still read this as an attempt on the owning topic.
    // The additive flag distinguishes a mixed module session on current builds.
    private let sourceScope: PracticeScope
    private let moduleSession: Bool?
    public var scope: PracticeScope { moduleSession == true ? .module : sourceScope }
    var owner: UUID? { if case .topic(let id) = sourceScope { id } else { nil } }
    private enum CodingKeys: String, CodingKey {
        case partVersion, sourceParts, estimates
        case sessionID, taskID, sourceScope = "scope", moduleSession, finished, skills, responses
    }
    // nil identifies history saved by the original session-based scorer.
    // An empty assessment records a hold, including a failed provider call.
    package var estimates: [UUID: Int]?
    package var attemptID: String { "\(sessionID)/\(taskID)" }
    let partVersion: UUID?
    let sourceParts: [Int]?
    public let finished: Date
    public let skills: [UUID]
    public let responses: [Response]

    public init(sessionID: UUID, scope: PracticeScope, task: PracticeTask, responses: [Response],
                finished: Date = Date(), ownerTopic: UUID? = nil) {
        self.sessionID = sessionID
        sourceScope = scope == .module ? ownerTopic.map(PracticeScope.topic) ?? scope : scope
        moduleSession = scope == .module ? true : nil
        taskID = task.id
        self.finished = finished
        partVersion = task.overlay?.version
        sourceParts = task.overlay == nil ? nil : task.visibleParts
        skills = task.visibleParts.map { task.parts[$0].skillID }
        self.responses = responses
    }

    public var verdict: PracticeVerdict {
        let responses = self.responses.filter { $0.unassessed != true || $0.hasWork }
        let first = responses.first?.verdict
        return responses.allSatisfy { $0.verdict == first } ? first ?? .partly : .partly
    }
}

public enum PracticeLevel: Int, Sendable {
    case notYet, shaky, solid

    public var label: String {
        switch self {
        case .notYet: "Not yet"
        case .shaky: "Shaky"
        case .solid: "Solid"
        }
    }
}

/// Only worksheet and generated practice. Flashcard scheduling is independent.
/// History and settings stay intact so the archived intervals can be restored.
package enum PracticeScheduling: Sendable {
    case disabled, spaced
    package static let current: Self = .disabled
}

public struct PracticeRecord: Codable, Equatable, Sendable {
    var followUps: [PracticeReturn]?
    public var tasks: [PracticeTask] = []
    public private(set) var attempts: [PracticeAttempt] = []

    /// Compatibility projection for the map and queue. These are level indices.
    public var goodSessions: [UUID: Int] { skillHistory.mapValues(\.wins) }

    struct SkillHistory {
        var score: Int? = nil
        let wins: Int
        let verdict: PracticeVerdict
        let lastTask: UUID
        let finished: Date

        var retained: Bool { verdict == .gotIt && wins >= 2 }
        func reviewDate(scheduling: PracticeScheduling = .current) -> Date? {
            guard scheduling == .spaced else { return nil }
            let days = switch verdict {
            case .missed: 0
            case .partly: 1
            case .gotIt: retained ? 14 : 3
            }
            return finished.addingTimeInterval(Double(days) * 86400)
        }
    }

    var skillHistory: [UUID: SkillHistory] {
        let legacy = attempts.filter { $0.estimates == nil }
        let sessions = Dictionary(grouping: legacy, by: \.sessionID)
        var seen = Set<UUID>()
        var history = [UUID: SkillHistory]()
        for attempt in legacy where seen.insert(attempt.sessionID).inserted {
            let group = sessions[attempt.sessionID] ?? []
            let results = Self.results(group)
            var last = [UUID: UUID]()
            var finished = [UUID: Date]()
            for task in group {
                for (skill, verdict) in task.independent {
                    if verdict == results[skill] { last[skill] = task.taskID }
                    finished[skill] = task.finished
                }
            }
            for (id, verdict) in results {
                guard let task = last[id], let date = finished[id] else { continue }
                let step = verdict == .missed ? -1 : verdict == .gotIt ? 1 : 0
                let wins = min(2, max(0, (history[id]?.wins ?? 0) + step))
                history[id] = SkillHistory(wins: wins, verdict: verdict, lastTask: task, finished: date)
            }
        }
        for attempt in attempts {
            guard let scores = attempt.estimates else { continue }
            let results = Self.results([attempt])
            for (id, score) in scores where (0...100).contains(score) {
                guard let verdict = results[id] else { continue }
                history[id] = SkillHistory(score: score, wins: PracticeLevel(score: score).rawValue,
                                           verdict: verdict, lastTask: attempt.taskID, finished: attempt.finished)
            }
        }
        return history
    }

    public static func results(_ attempts: [PracticeAttempt]) -> [UUID: PracticeVerdict] {
        var results = [UUID: PracticeVerdict]()
        for attempt in attempts {
            for (id, verdict) in attempt.independent {
                if results[id] == .missed || verdict == .missed { results[id] = .missed }
                else if results[id] == .partly || verdict == .partly { results[id] = .partly }
                else { results[id] = .gotIt }
            }
        }
        return results
    }

    mutating func append(_ attempt: PracticeAttempt, material: [PracticeTask]? = nil,
                         visible: Set<UUID> = []) throws {
        let previous = attempts.filter { $0.sessionID == attempt.sessionID }
        if let saved = previous.first(where: { $0.taskID == attempt.taskID }) {
            guard saved == attempt else { throw LectureError.staleSnapshot }
            return
        }
        guard let task = (material ?? tasks).first(where: { $0.id == attempt.taskID }),
              !task.visibleParts.isEmpty, task.visibleParts.map({ task.parts[$0].skillID }) == attempt.skills,
              attempt.partVersion == task.overlay?.version,
              attempt.sourceParts == (task.overlay == nil ? nil : task.visibleParts),
              attempt.responses.count == task.visibleParts.count,
              zip(attempt.responses, task.visibleParts).allSatisfy({ $0.valid(for: task.parts[$1], task: task.id, index: $1, visible: visible) }),
              previous.allSatisfy({ $0.scope == attempt.scope }) else { throw LectureError.staleSnapshot }
        attempts.append(attempt)
    }
}

/// Project stable skill IDs onto the current map. Undo and regrouping never rewrite history.
public struct PracticeProgress: Sendable {
    public struct Summary: Sendable {
        public var total = 0, solid = 0, shaky = 0
        public var taskIDs = Set<UUID>()
    }

    public private(set) var levels = [UUID: PracticeLevel]()
    public private(set) var ratings = [UUID: Double]()
    private var taskIDs = [UUID: Set<UUID>]()
    private var history = [UUID: PracticeRecord.SkillHistory]()

    package func mastery(for id: UUID) -> (level: PracticeLevel, label: String) {
        guard let evidence = history[id] else { return (.notYet, "Untested") }
        let level = PracticeLevel(rawValue: evidence.wins) ?? .notYet
        return (level, evidence.score == nil && level == .notYet && evidence.verdict == .missed ? "Missed" : level.label)
    }

    public init(workspace: ModuleWorkspace, material: [PracticeTask]? = nil, linked: PracticeCatalog? = nil) {
        guard let map = workspace.map else { return }
        let record = workspace.practice ?? PracticeRecord()
        history = record.skillHistory
        var bySkill = linked?.bySkill ?? [:]
        for task in material ?? (linked == nil ? record.tasks : []) {
            for part in task.parts { bySkill[part.skillID, default: []].insert(task.id) }
        }
        for topic in map.topics where !topic.hidden {
            let skills = topic.visibleSkills.map(\.id)
            guard !skills.isEmpty else { continue }
            taskIDs[topic.id] = Set(skills.flatMap { bySkill[$0] ?? [] })
            // PracticeRing uses the same empty, half and full levels.
            let filled = skills.reduce(0.0) { $0 + Double(mastery(for: $1).level.rawValue) / 2 }
            let average = filled / Double(skills.count)
            ratings[topic.id] = average
            levels[topic.id] = average == 1 ? .solid : average > 0 ? .shaky : .notYet
        }
    }

    public func summary(_ ids: [UUID]) -> Summary {
        var value = Summary()
        for id in ids {
            value.total += 1
            if levels[id] == .solid { value.solid += 1 }
            if levels[id] == .shaky { value.shaky += 1 }
            value.taskIDs.formUnion(taskIDs[id] ?? [])
        }
        return value
    }
}

extension LibraryStore {
    public func savePracticeAttempt(_ attempt: PracticeAttempt, moduleID: UUID, revision: Int,
                                    pilot: PracticePilot? = nil, modulePreferences: String? = nil,
                                    skippedVariants: Set<UUID> = []) throws -> ModuleWorkspace {
        // Retrying a completed save must not advance the revision or reapply an estimate.
        let latest = try workspace(moduleID)
        if let saved = latest.practice?.attempts.first(where: { $0.attemptID == attempt.attemptID }) {
            guard latest.revision == revision, saved == attempt else { throw LectureError.staleSnapshot }
            return latest
        }
        return try changeWorkspace(moduleID, expected: revision) { workspace, sqlite in
            try Task.checkCancellation()
            if let modulePreferences,
               try VariantScope.preferenceID(moduleUnlocked(moduleID)) != modulePreferences { throw LectureError.staleSnapshot }
            var record = workspace.practice ?? PracticeRecord()
            let visible = Set((workspace.map?.topics ?? []).filter { !$0.hidden }.flatMap(\.visibleSkills).map(\.id))
            if let pilot {
                switch attempt.scope {
                case .topic(let topic):
                    guard topic == pilot.topicID else { throw LectureError.staleSnapshot }
                case .theme, .module:
                    if attempt.scope == .module, attempt.owner != pilot.topicID { throw LectureError.staleSnapshot }
                    let owner = PracticeCatalog(workspace).sheets(for: attempt.scope).first { sheet in
                        sheet.entries.contains { sheet.taskID($0) == attempt.taskID }
                    }
                    guard owner?.topicID == pilot.topicID, owner?.fileID == pilot.fileID else { throw LectureError.staleSnapshot }
                }
                try record.append(attempt, material: pilot.material(in: workspace), visible: visible)
            } else if let variant = workspace.variants?.first(where: { $0.id == attempt.taskID }) {
                let catalog = PracticeCatalog(workspace)
                let current = VariantScope(module: try moduleUnlocked(moduleID), workspace: workspace,
                                           catalog: catalog, topicID: variant.topicID, skillID: variant.skillID,
                                           presented: Set(variant.inventory).union(skippedVariants),
                                           preferSlides: variant.references.first?.lectureDigest != nil)
                let ownsVariant: Bool
                switch attempt.scope {
                case .topic(let id): ownsVariant = id == variant.topicID
                case .module: ownsVariant = attempt.owner == variant.topicID
                case .theme: ownsVariant = catalog.members(attempt.scope).contains { $0.id == variant.topicID }
                }
                let material = variant.task
                let validGrades = material.parts.count == 1
                    ? attempt.verdict != .partly || attempt.responses.first?.observations != nil
                    : attempt.responses.contains(where: \.hasWork) && attempt.responses.allSatisfy { !$0.hasWork || $0.observations != nil }
                guard ownsVariant, validGrades,
                      current?.pending == variant || record.attempts.contains(attempt) else { throw LectureError.staleSnapshot }
                for ref in variant.references {
                    if let digest = ref.lectureDigest {
                        guard try !readLecture(moduleID, ref.fileID).isArchived,
                              try LibraryLayout.assetHash(sourceURL(moduleID: moduleID, lectureID: ref.fileID)) == digest
                        else { throw LectureError.staleSnapshot }
                    } else {
                        guard let file = workspace.files.first(where: { $0.id == ref.fileID && $0.kind == .exercises }),
                              let pdf = try sqlite.rows("SELECT pdf FROM practice_pdfs WHERE module_id=? AND id=?",
                                                        [.text(moduleID.uuidString), .text(file.id.uuidString)],
                                                        map: { try $0.data(0) }).first,
                              PromptBuilder.hash(pdf) == file.digest else { throw LectureError.staleSnapshot }
                    }
                }
                try record.append(attempt, material: [material], visible: visible)
            } else {
                guard attempt.scope != .module else { throw LectureError.staleSnapshot }
                try record.append(attempt)
            }
            workspace.practice = record
        }
    }
}

extension PracticeRecord {
    package static func priority(_ ids: [UUID], record: PracticeRecord?, now: Date = Date()) -> [UUID] {
        let history = record?.skillHistory ?? [:]
        let returning = record?.nextSkills ?? []
        func rank(_ id: UUID) -> (Int, Int, Date) {
            if returning.contains(id) { return (-1, 0, .distantPast) }
            guard let item = history[id] else { return (1, 0, .distantPast) }
            if let due = item.reviewDate() {
                return (due <= now ? 0 : 2, item.wins, due)
            }
            // Prefer immediate practice on misses, then unseen skills. Preserve source order on ties.
            return (item.verdict == .missed ? 0 : 2, item.wins, .distantPast)
        }
        return ids.sorted { rank($0) < rank($1) }
    }
}
