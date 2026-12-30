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

/// The same projection drives the proposed change, run popover and final recap.
/// Each skill can move only once, even across multiple tasks in this session.
struct PracticeRun {
    struct Mark {
        let part: String
        let grade: PracticeVerdict
        let retry: Bool
    }

    struct Row: Identifiable {
        let id: UUID
        let name: String
        let before: PracticeLevel
        var marks: [Mark] = []

        var after: PracticeLevel {
            if marks.contains(where: { $0.grade == .missed }) {
                return before == .solid ? .shaky : .notYet
            }
            if marks.contains(where: { $0.retry || $0.grade == .partly }) { return before }
            return before == .notYet ? .shaky : .solid
        }
        var order: Int { after == before ? 2 : after.rawValue < before.rawValue ? 0 : 1 }
    }

    let rows: [Row]

    init(session: PracticeSession, proposing: Bool = false) {
        let skills = session.topics.flatMap(\.visibleSkills)
        var items = [Row]()
        func add(_ id: UUID, _ grade: PracticeVerdict, _ part: String, _ retry: Bool) {
            guard let skill = skills.first(where: { $0.id == id }) else { return }
            if !items.contains(where: { $0.id == id }) {
                items.append(Row(id: id, name: skill.title, before: session.before.mastery(for: id).level))
            }
            if let index = items.firstIndex(where: { $0.id == id }) {
                items[index].marks.append(.init(part: part, grade: grade, retry: retry))
            }
        }
        func collect(_ response: PracticeAttempt.Response, _ task: PracticeTask, _ index: Int) {
            guard response.unassessed != true, !response.helped, response.hasWork else { return }
            let part = Self.part(task, index)
            if let observations = response.observations {
                for row in observations {
                    if let grade = row.verdict { add(row.skillID, grade, part, response.retried == true) }
                }
            } else { add(task.parts[index].skillID, response.verdict, part, response.retried == true) }
        }
        for attempt in session.finished {
            guard let task = session.tasks.first(where: { $0.id == attempt.taskID }) else { continue }
            for (index, response) in zip(task.visibleParts, attempt.responses) { collect(response, task, index) }
        }
        if let item = session.current {
            for index in item.task.visibleParts where !proposing || index != item.index {
                if let response = session.responses[index] { collect(response, item.task, index) }
            }
            for (id, grade) in session.picks(item) where proposing {
                add(id, grade, Self.part(item.task, item.index), session.isRetry(item))
            }
        }
        rows = items.sorted { $0.order < $1.order }
    }

    static func part(_ task: PracticeTask, _ index: Int) -> String {
        if task.source == "AI-generated exercise", task.parts.count == 1 { return "AI" }
        guard task.visibleParts.count > 1 else { return "" }
        return String("ABCDEFGHIJKLMNOPQRSTUVWXYZ".dropFirst(index).prefix(1))
    }

    var title: String {
        let up = rows.filter { $0.order == 1 }.count, down = rows.filter { $0.order == 0 }.count
        if up > 0 { return Format.count(up, "skill") + " up" + (down == 0 ? "" : ", \(down) down") }
        return down == 0 ? "No skill moved" : Format.count(down, "skill") + " down"
    }
}

struct PracticeLevelChange: View {
    let row: PracticeRun.Row
    var proposed = false

    var body: some View {
        let miss = proposed && row.marks.last?.grade == .gotIt ? row.marks.dropLast().first { $0.grade == .missed } : nil
        HStack(spacing: 8) {
            if row.before != row.after && miss == nil {
                PracticeRing(level: row.before, size: 16)
                Text(row.before.label).foregroundStyle(Theme.quiet)
                Image(systemName: row.order == 1 ? "arrow.up" : "arrow.down")
                    .font(Theme.heading(14, weight: .semibold)).foregroundStyle(row.order == 1 ? Theme.good : Theme.bad)
                PracticeRing(level: row.after, size: 16)
                Text(row.after.label).fontWeight(.semibold)
            } else {
                PracticeRing(level: row.after, size: 16)
                Text(miss.map { row.after.label + ($0.part.isEmpty ? ", missed earlier" : ", missed in " + $0.part) }
                     ?? "Stays at \(row.after.label)").foregroundStyle(Theme.quiet)
            }
        }.font(Theme.heading(14, weight: .regular)).fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(row.before.label) to \(row.after.label)")
    }
}

struct PracticeRunList: View {
    let run: PracticeRun
    var body: some View {
        VStack(spacing: 0) {
            ForEach(run.rows) { row in
                if row.id != run.rows.first?.id { Rectangle().fill(Theme.border).frame(height: 1) }
                HStack(spacing: 16) {
                    PracticeText(row.name).font(Theme.heading(14, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    let parts = row.marks.filter { !$0.part.isEmpty }
                    if !parts.isEmpty {
                        ScrollView(.horizontal) {
                            HStack(spacing: 6) {
                                ForEach(parts.indices, id: \.self) { index in
                                    let mark = parts[index]
                                    PracticePartBadge(letter: mark.part, verdict: mark.grade,
                                                      description: "\(mark.part), \(mark.grade.rawValue)")
                                }
                            }
                        }.scrollIndicators(.hidden).frame(width: min(154, CGFloat(parts.count * 32 - 6)), height: 26)
                    }
                    PracticeLevelChange(row: row).frame(width: 176, alignment: .trailing)
                }.padding(.vertical, 12)
            }
        }
    }
}

struct PracticeSummary: View {
    @Environment(AppModel.self) private var app
    let session: PracticeSession
    let progress: PracticeProgress
    let controller: TopicController
    let more: (() -> Void)?
    let close: () -> Void
    @State private var loadingReturns = false
    @State private var returnError: String?
    @State private var changingReturns = Set<UUID>()

    private var returns: [PracticeReturn] { controller.workspace.practice?.returns(for: session.id) ?? [] }

    var body: some View {
        let run = PracticeRun(session: session)
        VStack(alignment: .leading, spacing: 22) {
            Text(run.title).font(Theme.heading(26)).tracking(-0.52)
            if session.round?.stage == .complete, !session.isModule {
                Text("Round complete. A skill becomes Solid after two good sessions.")
                    .font(Theme.body).foregroundStyle(Theme.quiet)
            }
            ForEach(session.topics) { topic in
                let ids = topic.visibleSkills.map(\.id)
                if !ids.isEmpty && (session.topics.count == 1 || run.rows.contains(where: { ids.contains($0.id) })) {
                    let was = ids.filter { session.before.mastery(for: $0).level == .solid }.count
                    let solid = ids.filter { progress.mastery(for: $0).level == .solid }.count
                    VStack(spacing: 10) {
                        HStack(spacing: 10) {
                            PracticeRing(level: progress.levels[topic.id] ?? .notYet, size: 18)
                            Text(verbatim: topic.title).frame(maxWidth: .infinity, alignment: .leading)
                            Text("\(solid) of \(ids.count) skills solid")
                            Text(solid == was ? "as before" : "before: \(was)")
                                .font(Theme.heading(14, weight: .regular)).foregroundStyle(Theme.quiet)
                        }.font(Theme.heading(16, weight: .semibold))
                        PracticeProgressTrack(fraction: Double(solid) / Double(ids.count), recap: true)
                    }
                }
            }
            PracticeRunList(run: run)
            if !returns.isEmpty || loadingReturns || returnError != nil { comesBack }
            HStack(spacing: 8) {
                Spacer()
                if let more { Button("Practice more", action: more).buttonStyle(SecondaryButtonStyle(size: .lg)) }
                Button(action: close) {
                    HStack { Text("Back to topic map"); ShortcutKey(text: "↩", primary: true) }
                }.buttonStyle(PrimaryButtonStyle(size: .lg)).keyboardShortcut(.defaultAction)
            }
        }.padding(.horizontal, 34).padding(.top, 30).padding(.bottom, 24).panel(padding: 0)
            .task(id: session.id) { await loadReturns() }
    }

    private var comesBack: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Comes back").font(Theme.heading(16))
            ForEach(Array(returns.enumerated()), id: \.element.id) { index, item in
                returnRow(item).padding(.vertical, 14)
                    .overlay(alignment: .top) { if index > 0 { Divider() } }
            }
            if loadingReturns {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking what comes back").font(Theme.small).foregroundStyle(Theme.quiet)
                }.padding(.vertical, 10)
            }
            if let returnError {
                Text(returnError).font(Theme.small).foregroundStyle(Theme.bad)
                Button("Try again") { Task { await loadReturns() } }.buttonStyle(LinkButtonStyle(size: .sm)).disabled(loadingReturns)
            }
        }.padding(.top, 20).overlay(alignment: .top) { Divider() }
    }

    private func returnRow(_ item: PracticeReturn) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 20) {
                returnText(item).frame(maxWidth: .infinity, alignment: .leading)
                returnAction(item).fixedSize()
            }
            VStack(alignment: .leading, spacing: 10) {
                returnText(item)
                returnAction(item)
            }
        }
    }

    private func returnText(_ item: PracticeReturn) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.title).font(.system(size: 14, weight: .medium))
                .foregroundStyle(item.skipped ? Theme.faint : Theme.ink)
                .strikethrough(item.skipped)
            Text(item.reason).font(Theme.body).foregroundStyle(item.skipped ? Theme.faint : Theme.quiet)
                .strikethrough(item.skipped)
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func returnAction(_ item: PracticeReturn) -> some View {
        HStack(spacing: 12) {
            if !item.skipped {
                Text(item.cardID == nil ? "New question, next practice" : "Card, today")
                    .font(.system(size: 14)).foregroundStyle(Theme.ink)
            }
            Button(item.skipped ? "Undo" : "Skip it") { toggleReturn(item) }
                .buttonStyle(LinkButtonStyle(color: Theme.quiet))
                .disabled(changingReturns.contains(item.id))
        }
    }

    private func loadReturns() async {
        guard !loadingReturns else { return }
        loadingReturns = true; returnError = nil
        defer { loadingReturns = false }
        do {
            let workspace = try await app.runner.practiceRecap(moduleID: controller.moduleID, sessionID: session.id,
                tasks: session.tasks, backend: app.settings.backend, model: app.settings.selectedModel)
            if workspace.revision >= controller.workspace.revision { controller.workspace = workspace }
            await app.refreshStudy()
        } catch {
            if !Task.isCancelled { returnError = error.localizedDescription }
        }
    }

    private func toggleReturn(_ item: PracticeReturn) {
        guard changingReturns.insert(item.id).inserted else { return }
        Task {
            defer { changingReturns.remove(item.id) }
            do {
                let workspace = try await app.store.skipPracticeReturn(moduleID: controller.moduleID, id: item.id, skipped: !item.skipped)
                if workspace.revision >= controller.workspace.revision { controller.workspace = workspace }
                returnError = nil
                await app.refreshStudy()
            } catch { returnError = error.localizedDescription }
        }
    }
}
