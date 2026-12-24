import LecternCore
import SwiftUI

struct SkillMasteryRing: View {
    let progress: PracticeProgress
    let skillID: UUID

    var body: some View {
        let mastery = progress.mastery(for: skillID)
        let description = "Skill mastery · \(mastery.label)"
        PracticeRing(level: mastery.level)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(description)
            .help(description)
    }
}

struct PracticeSummary: View {
    @Environment(AppModel.self) private var app
    @State private var activeVariant: UUID?
    let controller: TopicController
    let present: (PracticeSession) -> Void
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
        let results = PracticeRecord.masteryResults(session.finished)
        let topics = session.topics.filter { $0.visibleSkills.contains { results[$0.id] != nil } }
        let ups = topics.filter { (after.levels[$0.id]?.rawValue ?? 0) > (session.before.levels[$0.id]?.rawValue ?? 0) }
        let heading = session.finished.isEmpty ? "No tasks completed" : title(after, ups.count, results)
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
                            if let rating = after.ratings[topic.id] {
                                Text(rating, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                            }
                            Text(to.label).foregroundStyle(Theme.quiet).frame(width: 64)
                        }.padding(.vertical, 11)
                    }
                }
            }
            if !results.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Skills this session").eyebrow()
                    ForEach(topics.flatMap(\.visibleSkills)) { skill in
                        if let verdict = results[skill.id] {
                            HStack {
                                SkillMasteryRing(progress: after, skillID: skill.id)
                                Text(verbatim: skill.title)
                                Spacer()
                                Text(verdict.rawValue).foregroundStyle(verdict.color)
                            }.accessibilityElement(children: .combine)
                        }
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
                            if let rating = session.answerRating(for: task) {
                                Text(rating.title).foregroundStyle(rating.color)
                            } else if PracticeRecord.results([attempt]).isEmpty {
                                Text("Unassessed").foregroundStyle(Theme.quiet)
                            } else {
                                Circle().fill(verdict.color).frame(width: 7, height: 7)
                                Text(verdict.rawValue).font(Theme.body).foregroundStyle(Theme.quiet).frame(width: 56)
                            }
                        }.padding(.vertical, 10)
                    }
                }
            }
            if session.isModule {
                ModulePracticeAction(queue: queue, start: activeVariant == nil ? restart : nil, recap: true)
                if let module = app.module(controller.moduleID),
                   let scope = ModulePractice.challenge(module: module, workspace: workspace, catalog: catalog) {
                    PracticeVariantAction(controller: controller, scope: scope, busy: restart == nil,
                                          active: $activeVariant, moduleSession: true, present: present)
                        .id(scope.target)
                }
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

    private func title(_ after: PracticeProgress, _ ups: Int, _ results: [UUID: PracticeVerdict]) -> String {
        if session.isModule {
            let missed = results.values.filter { $0 != .gotIt }.count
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
        if results.isEmpty { return "No independent skill evidence. Your ratings haven’t changed." }
        if session.isModule {
            return "Circles show the latest assessed session for each skill. Review dates also use earlier sessions."
        }
        if case .topic(let id) = session.scope, after.levels[id] == .solid {
            return "Every visible skill has a full circle."
        }
        let well = results.values.filter { $0 == .gotIt }.count
        return "\(well) of \(Format.count(results.count, "skill")) went well. The topic percentage averages the visible skill circles."
    }
}
