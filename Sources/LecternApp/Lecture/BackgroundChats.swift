import LecternCore
import SwiftUI

/// Lives for this app session. No views or provider tasks are kept alive by the indicator.
@Observable final class BackgroundChats {
    struct Run: Identifiable, Equatable {
        let id: UUID
        let owner: LectureRef
        let chat: JobProgress.Conversation
        let step: String

        func elapsed(_ date: Date) -> String {
            let seconds = max(0, Int(date.timeIntervalSince(chat.startedAt)))
            return String(format: "%d:%02d", seconds / 60, seconds % 60)
        }
    }

    private var running: [UUID: Run] = [:]
    private var changes: [LectureRef: [UUID: UUID]] = [:]
    weak var panel: LectureWindowModel?
    @ObservationIgnored weak var review: LectureWindowModel?

    private func visible(_ run: Run) -> Bool {
        panel?.ref == run.owner && panel?.displayedChat.id == run.chat.id
    }

    func receive(_ event: JobProgress) {
        guard let chat = event.conversation else { return }
        let owner = LectureRef(moduleID: event.moduleID, lectureID: event.lectureID)
        guard let hint = ChatWorkHint.current(event) else {
            guard let run = running.removeValue(forKey: event.jobID), event.stage == "Succeeded",
                  !visible(run) else { return }
            for id in event.changedCardIDs where review?.ref != owner || review?.selectedCardID != id {
                changes[owner, default: [:]][id] = run.id
            }
            return
        }
        let step = event.stage == "Checking" ? "Checking cards" : hint.doing
        let run = Run(id: event.jobID, owner: owner, chat: chat, step: step)
        if running[event.jobID] != run { running[event.jobID] = run }
    }

    func hidden(in lecture: LectureRef, preparing: Bool = false) -> [Run] {
        hidden { $0.owner == lecture && !(preparing && $0.chat.createsCards) }
    }

    func hidden(inStudy jobs: Set<UUID>) -> [Run] { hidden { jobs.contains($0.id) } }

    private func hidden(_ includes: (Run) -> Bool) -> [Run] {
        running.values.filter {
            includes($0) && !visible($0)
        }.sorted { ($0.chat.startedAt, $0.id.uuidString) < ($1.chat.startedAt, $1.id.uuidString) }
    }

    func updated(_ card: UUID, in owner: LectureRef) -> Bool { changes[owner]?[card] != nil }

    func seen(_ card: UUID, in owner: LectureRef) {
        if updated(card, in: owner) { changes[owner]?[card] = nil }
    }

    func undo(_ job: UUID, in owner: LectureRef) {
        changes[owner] = changes[owner]?.filter { $0.value != job }
    }
}

extension LectureWindowModel {
    func openBackgroundChat(_ run: BackgroundChats.Run) async {
        guard ref == run.owner, let job = runningJobs.first(where: { $0.id == run.id && $0.threadID == run.chat.id })
        else { return }
        if mode == .coverage { setMode(.review) }
        await openRun(job)
    }
}
