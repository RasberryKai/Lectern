import LecternCore
import SwiftUI

struct PracticeSummary: View {
    let session: PracticeSession
    let look: ModuleLook?
    let workspace: ModuleWorkspace
    let catalog: PracticeCatalog
    let queue: ModulePractice
    let restart: ((PracticeScope) -> Void)?
    let close: () -> Void
    var retry: (() -> Void)? = nil

    var body: some View {
        let after = session.isModule || session.variant != nil ? PracticeProgress(workspace: workspace, linked: catalog)
                                     : PracticeProgress(workspace: workspace, material: session.sheets.isEmpty ? nil : session.tasks)
        let results = PracticeRecord.results(session.finished)
        let topics = session.topics.filter { $0.visibleSkills.contains { results[$0.id] != nil } }
        let ups = topics.filter { (after.levels[$0.id]?.rawValue ?? 0) > (session.before.levels[$0.id]?.rawValue ?? 0) }
        let heading = session.finished.isEmpty ? "No tasks completed" : title(after, ups.count)
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if let look { ModuleTile(look: look, size: 22) }
                    Text("Session done · \(Format.count(session.finished.count, "task"))").eyebrow()
                }
                Text(session.round?.stage.label ?? heading).font(Theme.heading(22))
                Text(session.round != nil ? detail(after, results) : session.finished.isEmpty ? (session.variant == nil ? "Nothing was saved. You can try these questions again."
                      : "No attempt recorded. Resume this exercise from the skill.") : detail(after, results)).foregroundStyle(Theme.quiet)
            }
            VStack(spacing: 0) {
                ForEach(topics) { topic in
                    if let from = session.before.levels[topic.id], let to = after.levels[topic.id] {
                        Divider()
                        HStack(spacing: 10) {
                            PracticeText(topic.title)
                            Spacer()
                            PracticeRing(level: from, size: 18)
                            Image(systemName: "arrow.right").foregroundStyle(Theme.faint)
                            PracticeRing(level: to, size: 18)
                            Text(to.label).foregroundStyle(Theme.quiet).frame(width: 64)
                        }.padding(.vertical, 11)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                if !session.finished.isEmpty { Text("Your tasks").eyebrow().padding(.bottom, 8) }
                ForEach(session.finished, id: \.taskID) { attempt in
                    if let task = session.tasks.first(where: { $0.id == attempt.taskID }) {
                        let verdict = attempt.verdict
                        Divider()
                        HStack(spacing: 8) {
                            PracticeText(task.title)
                            PracticeText("· \(task.source)", ink: Theme.quiet).foregroundStyle(Theme.quiet)
                            Spacer()
                            if !catalog.completion.finished.contains(task.id) {
                                Text("In progress").font(Theme.body).foregroundStyle(Theme.quiet)
                            }
                            Circle().fill(verdict.color).frame(width: 7, height: 7)
                            Text(verdict.rawValue).font(Theme.body).foregroundStyle(Theme.quiet).frame(width: 56)
                        }.padding(.vertical, 10)
                    }
                }
            }
            if session.isModule {
                ModulePracticeAction(queue: queue, start: restart, recap: true)
            }
            HStack(spacing: 8) {
                Spacer()
                if let round = session.round {
                    if round.stage == .noSource || round.stage == .failed || round.stage == .exhausted {
                        Button("Try again") { retry?() }.buttonStyle(SecondaryButtonStyle())
                    }
                    Button("Practice more") { restart?(session.scope) }.buttonStyle(SecondaryButtonStyle())
                } else if case .topic(let id) = session.scope,
                   let group = workspace.map?.themes.first(where: { $0.topicIDs.contains(id) }), let restart {
                    Button("Practice theme") { restart(.theme(group.id)) }.buttonStyle(SecondaryButtonStyle())
                }
                Button(action: close) {
                    HStack { Text("Back to topic map"); ShortcutKey(text: "↩", primary: true) }
                }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }.padding(.horizontal, 34).padding(.top, 30).padding(.bottom, 24).panel(padding: 0)
    }

    private func title(_ after: PracticeProgress, _ ups: Int) -> String {
        if session.isModule {
            let missed = PracticeRecord.results(session.finished).values.filter { $0 == .missed }.count
            if missed > 0 { return "\(Format.count(missed, "skill")) to revisit" }
            if ups == 0 { return "Module practice complete" }
        }
        guard case .topic(let id) = session.scope else {
            return ups == 0 ? "No topic moved up yet" : "\(Format.count(ups, "topic")) moved up"
        }
        if after.levels[id] == .solid { return "This topic is solid" }
        if ups > 0 { return "This topic moved up" }
        if session.before.levels[id] == .solid && after.levels[id] == .shaky { return "This topic is shaky again" }
        if after.levels[id] == .shaky { return "This topic stays shaky" }
        return session.before.levels[id] == .notYet ? "This topic stays open" : "This topic moved down"
    }

    private func detail(_ after: PracticeProgress, _ results: [UUID: PracticeVerdict]) -> String {
        if session.round != nil { return "Confirmed answers are saved, including parts of unfinished questions. Practice more starts a new round." }
        if session.variant != nil { return "Confirmed skill ratings count toward practice history." }
        if case .topic(let id) = session.scope {
            if after.levels[id] == .solid {
                return session.before.levels[id] == .solid ? "Every skill went well again." : "Every skill went well in two sessions."
            }
            if (session.before.levels[id]?.rawValue ?? 0) > (after.levels[id]?.rawValue ?? 0) {
                let missed = Format.count(results.values.filter { $0 == .missed }.count, "skill")
                return "You missed \(missed). Do it well in another session to make the topic solid again."
            }
        }
        if session.isModule {
            let misses = results.values.filter { $0 == .missed }.count
            if PracticeScheduling.current == .disabled {
                return misses > 0 ? "Practice a topic to work on missed skills." : "Finished exercises stay out of the module queue."
            }
            if misses > 0 { return "Missed skills are due now. You’ll get a different question on the same skill when available." }
            return "Completed skills come back after 3 days, or 14 days once solid. New questions stay available."
        }
        let well = results.values.filter { $0 == .gotIt }.count
        return "\(well) of \(Format.count(results.count, "skill")) went well. A topic is solid once every skill went well in two sessions."
    }
}
