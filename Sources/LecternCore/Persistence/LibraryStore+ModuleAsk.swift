import Foundation

extension LibraryStore {
    func saveModuleAnswer(_ id: UUID, revision: Int, question: String, answer: String,
                          sources: ChatSources) throws -> ModuleWorkspace {
        try changeWorkspace(id, expected: revision) { workspace, _ in
            try Task.checkCancellation()
            workspace.recordAnswer(question, answer, sources: sources)
        }
    }

    func moduleLookup(_ id: UUID, revision: Int, linked: ChatSources) throws -> ModuleLookup {
        try locked {
            let module = try moduleUnlocked(id)
            try requireEditable(module)
            guard try sqlite?.workspace(id).revision == revision else { throw LectureError.staleSnapshot }

            // Resolve IDs under the library lock. An ordinary turn never loads another module.
            var scope = [ChatSourceLecture]()
            var states = [UUID: ModuleLookup.State]()
            let individual = Set(linked.lectureIDs)
            let whole = Set(linked.wholeModuleIDs)
            let others = linked.isEmpty ? [] : try modulesUnlocked().filter {
                $0.id != id && (whole.contains($0.id) || !individual.isDisjoint(with: $0.lectureIDs))
            }
            for owner in [module] + others {
                let slots = owner.lectureSlots.sorted { $0.value < $1.value }
                for (lectureID, number) in slots where owner.id == id || whole.contains(owner.id) || individual.contains(lectureID) {
                    try Task.checkCancellation()
                    let lecture = try readLecture(owner.id, lectureID)
                    guard !lecture.isArchived, lecture.moduleID == owner.id, lecture.id == lectureID else { throw LectureError.staleSnapshot }
                    scope.append(ChatSourceLecture(lecture, in: owner, number: number))
                    if owner.id == id {
                        states[lectureID] = .init(updatedAt: lecture.updatedAt, status: DashboardBuilder.lectureProgress(lecture).status,
                                                  manual: lecture.progressOverride)
                    }
                }
            }
            let selected = Set(scope.filter { $0.moduleID != id }.map(\.id))
            guard Set(scope.map(\.id)).count == scope.count, individual.isSubset(of: selected),
                  whole.isSubset(of: others.map(\.id)), Set(linked.fullLectures.keys).isSubset(of: selected) else {
                throw AIError.configuration("A linked source changed. Check Sources and try again.")
            }
            return try ModuleLookup(module: module, preferences: studyPreferencesUnlocked(),
                overrides: studyOverridesUnlocked(in: id), states: states, lectures: scope, linked: linked, revision: revision)
        }
    }

    func validateProposal(_ proposal: ModuleProposal, module: Module) throws {
        let snapshot = proposal.snapshot
        guard module == snapshot.module, try sqlite?.workspace(module.id).revision == snapshot.revision else {
            throw LectureError.staleSnapshot
        }
        if let id = proposal.lectureID {
            let lecture = try readLecture(module.id, id)
            guard !lecture.isArchived, module.lectureSlots[id] != nil,
                  lecture.updatedAt == snapshot.states[id]?.updatedAt,
                  lecture.name == snapshot.lectures.first(where: { $0.id == id })?.name,
                  lecture.progressOverride == snapshot.states[id]?.manual else { throw LectureError.staleSnapshot }
        } else {
            guard try studyPreferencesUnlocked() == snapshot.preferences,
                  try studyOverridesUnlocked(in: module.id) == snapshot.overrides else { throw LectureError.staleSnapshot }
        }
    }

    /// Apply and the visible receipt commit in the same SQLite transaction.
    package func applyModuleProposal(_ proposal: ModuleProposal) throws -> ModuleWorkspace {
        let id = proposal.moduleID
        return try changeWorkspace(id, expected: proposal.snapshot.revision) { workspace, _ in
            var module = try moduleUnlocked(id)
            try validateProposal(proposal, module: module)
            switch proposal.action {
            case .remove:
                throw LibraryError.invalid("Confirm removal in the module overview.")
            case .settings(let next, let study):
                if next != module {
                    _ = try updateSettingsUnlocked(&module, name: next.name, plannedLectureCount: next.plannedLectureCount,
                        examDate: next.examDate, instructions: next.instructions, expectedInstructions: proposal.snapshot.module.instructions, look: next.look)
                }
                if study != proposal.snapshot.overrides { try saveStudyOverridesUnlocked(moduleID: id, study) }
            case .move(let lecture, let slot):
                _ = try moveLectureUnlocked(&module, lectureID: lecture, toSlot: slot)
            case .rename(let lecture, let name):
                _ = try transactionUnlocked(moduleID: id, lectureID: lecture) { $0.name = name }
            case .status(let lecture, let status):
                _ = try transactionUnlocked(moduleID: id, lectureID: lecture) { $0.progressOverride = status }
            }
            proposal.record(in: &workspace)
        }
    }
}
