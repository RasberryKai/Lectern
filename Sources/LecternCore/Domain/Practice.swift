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
        // Supporting steps can be completed without assessing a topic skill.
        package var unassessed: Bool? = nil

        package var hasWork: Bool {
            answers.contains { answer in
                switch answer {
                case .text(let raw): !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                case .choice(let values, let none): none || !values.isEmpty
                case .grid(let rows): rows.joined().contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                case .order(let items): !items.isEmpty
                }
            }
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
        case partVersion, sourceParts
        case sessionID, taskID, sourceScope = "scope", moduleSession, finished, skills, responses
    }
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
    public var tasks: [PracticeTask] = []
    public private(set) var attempts: [PracticeAttempt] = []

    /// Replay in first-save order. A later task can change this session's outcome,
    /// even at the 0/2 bounds. Never apply two deltas for the same skill and session.
    public var goodSessions: [UUID: Int] { skillHistory.mapValues(\.wins) }

    struct SkillHistory {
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
        let sessions = Dictionary(grouping: attempts, by: \.sessionID)
        var seen = Set<UUID>()
        var history = [UUID: SkillHistory]()
        for attempt in attempts where seen.insert(attempt.sessionID).inserted {
            let group = sessions[attempt.sessionID] ?? []
            let results = Self.results(group)
            var last = [UUID: UUID]()
            var finished = [UUID: Date]()
            for task in group {
                for (skill, response) in zip(task.skills, task.responses) where response.unassessed != true {
                    if response.verdict == results[skill] { last[skill] = task.taskID }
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
        return history
    }

    public static func results(_ attempts: [PracticeAttempt]) -> [UUID: PracticeVerdict] {
        var results = [UUID: PracticeVerdict]()
        for attempt in attempts {
            for (id, response) in zip(attempt.skills, attempt.responses) where response.unassessed != true {
                if results[id] == .missed || response.verdict == .missed { results[id] = .missed }
                else if results[id] == .partly || response.verdict == .partly { results[id] = .partly }
                else { results[id] = .gotIt }
            }
        }
        return results
    }

    mutating func append(_ attempt: PracticeAttempt, material: [PracticeTask]? = nil) throws {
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
    private var taskIDs = [UUID: Set<UUID>]()

    public init(workspace: ModuleWorkspace, material: [PracticeTask]? = nil, linked: PracticeCatalog? = nil) {
        guard let map = workspace.map else { return }
        let record = workspace.practice ?? PracticeRecord()
        let counts = record.goodSessions
        var bySkill = linked?.bySkill ?? [:]
        for task in material ?? (linked == nil ? record.tasks : []) {
            for part in task.parts { bySkill[part.skillID, default: []].insert(task.id) }
        }
        for topic in map.topics where !topic.hidden {
            let skills = topic.visibleSkills.map(\.id).filter { bySkill[$0] != nil }
            guard !skills.isEmpty else { continue }
            taskIDs[topic.id] = Set(skills.flatMap { bySkill[$0] ?? [] })
            let wins = skills.map { counts[$0, default: 0] }
            levels[topic.id] = wins.allSatisfy { $0 >= 2 } ? .solid : wins.contains(1) || wins.contains(2) ? .shaky : .notYet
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
                                    pilot: PracticePilot? = nil, skippedVariants: Set<UUID> = []) throws -> ModuleWorkspace {
        try changeWorkspace(moduleID, expected: revision) { workspace, _ in
            var record = workspace.practice ?? PracticeRecord()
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
                try record.append(attempt, material: pilot.material(in: workspace))
            } else if let variant = workspace.variants?.first(where: { $0.id == attempt.taskID }) {
                let current = VariantScope(module: try moduleUnlocked(moduleID), workspace: workspace,
                                           catalog: PracticeCatalog(workspace), topicID: variant.topicID, skillID: variant.skillID,
                                           presented: Set(variant.inventory).union(skippedVariants))
                guard attempt.scope == .topic(variant.topicID), attempt.responses.contains(where: \.hasWork),
                      attempt.responses.allSatisfy({ !$0.hasWork || $0.verdict != .partly }),
                      current?.pending == variant || record.attempts.contains(attempt) else { throw LectureError.staleSnapshot }
                for ref in variant.references {
                    if let digest = ref.lectureDigest {
                        guard try !readLecture(moduleID, ref.fileID).isArchived,
                              try LibraryLayout.assetHash(sourceURL(moduleID: moduleID, lectureID: ref.fileID)) == digest
                        else { throw LectureError.staleSnapshot }
                    }
                }
                try record.append(attempt, material: [variant.task])
            } else {
                guard attempt.scope != .module else { throw LectureError.staleSnapshot }
                try record.append(attempt)
            }
            workspace.practice = record
        }
    }
}
