import Foundation

/// A projection over the immutable original parts. Never compact or renumber the source.
struct PartOverlay: Codable, Equatable, Sendable {
    let anchor: String
    let hidden: [Int]
    let previous: [Int]?
    let version: UUID
}

extension PracticeTask {
    package var visibleParts: [Int] { parts.indices.filter { !(overlay?.hidden.contains($0) ?? false) } }
    package var canUndoParts: Bool { overlay?.previous != nil }
    var anchor: String {
        PromptBuilder.hash((try? PromptBuilder.json([facts] + parts.map(\.prompt))) ?? "")
    }

    func projecting(_ edits: [UUID: PartOverlay]?) -> Self {
        guard let saved = edits?[id], saved.anchor == anchor, saved.hidden.count < parts.count,
              saved.hidden.allSatisfy(parts.indices.contains) else { return self }
        var copy = self
        copy.overlay = saved
        return copy
    }
}

package struct PartProposal: Sendable {
    package let message: String
    package let taskID: UUID
    let revision: Int
    let task: PracticeTask
    let next: PartOverlay

    package init(command: String, task: PracticeTask, revision: Int) throws {
        guard task.parts.count > 1 else {
            throw LibraryError.invalid("This question has no separately editable parts. Whole-question keys stay intact.")
        }
        let input = command.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hidden = task.overlay?.hidden ?? []
        let updated: [Int]
        let undo = input == "undo"
        if undo {
            guard let previous = task.overlay?.previous else { throw LibraryError.invalid("There’s no change to undo.") }
            updated = previous
            message = "Undo the last part change?"
        } else {
            let label: Substring
            let restore: Bool
            if let match = input.wholeMatch(of: /(?:please\s+)?(remove|hide|drop|restore|bring back|exclude|throw out)\s+(?:part\s+)?([a-z])[.!]?/) {
                label = match.2
                restore = ["restore", "bring back"].contains(match.1)
            } else if let match = input.wholeMatch(of: /i don['’]t like part ([a-z])[.,!]\s*throw (?:it|that) out[.!]?/) {
                label = match.1
                restore = false
            } else {
                throw LibraryError.invalid("Use one command, such as Remove Part B, Restore Part B or Undo.")
            }
            let index = Int(label.utf8.first ?? 0) - 97
            guard task.parts.indices.contains(index), hidden.contains(index) == restore else {
                throw LibraryError.invalid("That part is missing or already in the requested state.")
            }
            updated = restore ? hidden.filter { $0 != index } : (hidden + [index]).sorted()
            message = (restore ? "Restore" : "Hide") + " Part " + label.uppercased() + " in this question now and in future sessions?"
        }
        guard updated.count < task.parts.count else { throw LibraryError.invalid("Keep at least one part.") }
        for i in task.parts.indices where !updated.contains(i) {
            let prompt = task.parts[i].prompt.lowercased()
            for j in updated {
                let letter = String(UnicodeScalar(97 + j)!)
                let explicit = #"\(\s*"# + letter + #"\s*\)|\b(?:part|section|answer to|result of)\s+"# + letter + #"\b"#
                if prompt.range(of: explicit, options: .regularExpression) != nil ||
                    (j < i && prompt.contains(/\b(?:previous|above|earlier|hence|therefore|your result|your answer|those results)\b/)) {
                    throw LibraryError.invalid("A remaining part depends on a hidden part. Keep its prerequisite.")
                }
            }
        }
        self.task = task
        self.taskID = task.id
        self.revision = revision
        next = PartOverlay(anchor: task.anchor, hidden: updated, previous: undo ? nil : hidden, version: UUID())
    }
}

extension LibraryStore {
    package func applyParts(_ proposal: PartProposal, moduleID: UUID, pilot: PracticePilot) throws -> ModuleWorkspace {
        try changeWorkspace(moduleID, expected: proposal.revision) { workspace, _ in
            try Task.checkCancellation()
            guard let current = try pilot.material(in: workspace).first(where: { $0.id == proposal.taskID }),
                  current == proposal.task, current.parts.count > 1 else { throw LectureError.staleSnapshot }
            workspace.partEdits = (workspace.partEdits ?? [:]).merging([current.id: proposal.next]) { _, new in new }
        }
    }
}
