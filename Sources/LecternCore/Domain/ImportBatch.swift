import Foundation

/// A module's ordered import journal. Stored with the workspace so a stage and
/// its output can commit in the same SQLite transaction.
package struct ImportBatch: Identifiable, Codable, Equatable, Sendable {
    package enum Phase: String, Codable, Sendable { case files, notes, topics, finished }
    package enum Pause: Codable, Equatable, Sendable {
        case manual, offline, limit(Date?), signedOut, failed(String), archived, question
    }
    package struct Omission: Codable, Equatable, Sendable {
        package let name, reason: String
        package let destination: ModuleUpload.Destination
    }
    struct Conflict: Codable, Equatable, Sendable {
        let prompt: ChatQuestion
        let noteID: UUID
    }
    package struct Item: Identifiable, Codable, Equatable, Sendable {
        package enum Stage: String, Codable, Sendable { case index, review, guidance, done }
        package let id: UUID
        package let name, digest: String
        package let pages: Int
        package let destination: ModuleUpload.Destination
        package var slot: Int?
        var filename: String?
        package var stage: Stage = .index
        package var failure: String?
        package var isLecture: Bool?
        var notes: [ModuleNote] = []
        var conflict: Conflict?
        var guidance: String?
        package var noteCount: Int { notes.count }
    }

    package var id = UUID()
    package let moduleID: UUID
    var started = Date()
    package var items: [Item] = []
    package var leftOut: [Omission] = []
    package var phase: Phase = .files
    package var pause: Pause?
    package var removed = 0
    package var progress = 0.0
    package var topicIndex = 1
    package var topicCount = 0
    package var dismissed = false
    var originalTopics: Set<UUID>?
    // Keep retryable rows and undismissed notices across later imports. These
    // are not part of the next receipt or its progress denominator.
    var earlierFailures: [Item] = []
    var earlierOmissions: [Omission] = []
    package var rows: [Item] { items + earlierFailures }
    var hiddenOmissions = Set<ModuleUpload.Destination>()
    package var pending: [Item] { items.filter { $0.stage != .done && $0.failure == nil } }
    package var active: Item? { phase == .files ? pending.first : nil }
    package var completed: [Item] { items.filter { $0.stage == .done } }
    package var noteCount: Int { items.reduce(0) { $0 + $1.noteCount } }
    package var inProgress: Bool { phase != .finished }
    package func omissions(for destination: ModuleUpload.Destination) -> [Omission] {
        hiddenOmissions.contains(destination) ? [] : (earlierOmissions + leftOut).filter { $0.destination == destination }
    }

    mutating func join(_ additions: [Item], leftOut rejected: [Omission]) {
        if !inProgress {
            let failed = rows.filter { $0.failure != nil }
            let visible = (earlierOmissions + leftOut).filter { !hiddenOmissions.contains($0.destination) }
            self = ImportBatch(moduleID: moduleID, earlierFailures: failed, earlierOmissions: visible)
        }
        items += additions
        leftOut += rejected
        for rejection in rejected {
            if hiddenOmissions.remove(rejection.destination) != nil {
                earlierOmissions.removeAll { $0.destination == rejection.destination }
            }
        }
        if items.isEmpty || (additions.isEmpty && pending.isEmpty && completed.isEmpty) {
            phase = .finished
            dismissed = true
        } else if !additions.isEmpty {
            phase = .files
            if case .question = pause { pause = nil }
            if case .failed = pause { pause = nil }
        }
    }

    mutating func advanceProgress(_ fraction: Double = 0) {
        let lectures = topicCount > 0 ? topicCount : max(1, items.count { $0.isLecture == true && $0.failure == nil })
        let n = Double(items.count)
        let notes = items.count > 1 ? 0.4 : 0
        let total = n + notes + 0.4 * Double(lectures + 1)
        let work: Double
        switch phase {
        case .files: work = n - Double(pending.count) + (active == nil ? 0 : fraction)
        case .notes: work = n + notes * fraction
        case .topics: work = n + notes + 0.4 * (Double(topicIndex - 1) + fraction)
        case .finished: work = total
        }
        progress = max(progress, min(1, work / total))
    }
}
