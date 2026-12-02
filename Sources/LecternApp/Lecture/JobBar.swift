import AppKit
import LecternCore
import SwiftUI

/// Bottom bar for AI work on this lecture: queued/running jobs with stages and Cancel,
/// failed and interrupted jobs with Retry. Editing stays enabled; jobs use snapshots.
struct JobBar: View {
    let model: LectureWindowModel

    var body: some View {
        // In Review a running Generate is shown full-size by GenerationOverlay instead.
        let running = model.runningJobs.filter { $0.kind == .revise || ($0.kind == .generate && model.mode != .review) }
        let attention = model.attentionJobs.filter { $0.kind == .generate || $0.kind == .revise }
        if !running.isEmpty || !attention.isEmpty {
            VStack(spacing: 0) {
                Rectangle().fill(Theme.border).frame(height: 1)
                VStack(spacing: 8) {
                    ForEach(running.prefix(3)) { RunningJobRow(model: model, job: $0) }
                    if running.count > 3 {
                        Text("and \(running.count - 3) more queued").font(Theme.small).foregroundStyle(Theme.quiet)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(attention) { AttentionJobRow(model: model, job: $0) }
                }
                .padding(.horizontal, 22).padding(.vertical, 12)
                .background(Theme.surface)
            }
        }
    }
}

private struct RunningJobRow: View {
    let model: LectureWindowModel
    let job: Job

    private static let stages = ["Queued", "Sending", "Writing", "Checking"]

    var body: some View {
        let stage = model.progress(job.id)?.stage ?? "Queued"
        let index = Self.stages.firstIndex(of: stage) ?? 2
        HStack(spacing: 16) {
            ProgressView(value: Double(index + 1), total: Double(Self.stages.count + 1))
                .progressViewStyle(.linear).tint(Theme.accent).frame(width: 150)
            Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            HStack(spacing: 10) {
                ForEach(Array(["Sent", "Writing", "Checking"].enumerated()), id: \.offset) { offset, name in
                    let step = offset + 1
                    Text(step < index ? "\(name) ✓" : name)
                        .font(Theme.small)
                        .fontWeight(step == index ? .semibold : .regular)
                        .foregroundStyle(step <= index ? Theme.ink : Theme.faint)
                }
                if stage == "Queued" { Text("Waiting for a free slot").font(Theme.small).foregroundStyle(Theme.quiet) }
                else if !Self.stages.contains(stage) { Text(stage).font(Theme.small).foregroundStyle(Theme.quiet) }
            }
            Text("New cards will appear in their own set.")
                .font(Theme.small).foregroundStyle(Theme.quiet).lineLimit(1)
            Spacer(minLength: 8)
            if let warning = model.progress(job.id)?.warning {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.amber).help(warning)
            }
            Button("Cancel") { Task { await model.cancel(job.id) } }.buttonStyle(SecondaryButtonStyle())
        }
    }

    private var title: String {
        switch job.kind {
        case .generate: "Writing cards from \(Format.count(job.pages.count, "slide"))"
        case .revise:
            if let id = job.targetCardID, let number = model.cardNumbers[id] { "Revising card \(number)" } else { "Revising a card" }
        case .ask: "Answering on \(Format.slides(job.pages))"
        case .chat: "Working on your chat request"
        case .distil: "Picking learning points"
        }
    }
}

private struct AttentionJobRow: View {
    let model: LectureWindowModel
    let job: Job

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: job.state == .interrupted ? "pause.circle" : "exclamationmark.triangle.fill")
                .foregroundStyle(job.state == .interrupted ? Theme.amber : Theme.bad)
            VStack(alignment: .leading, spacing: 2) {
                Text(headline).font(.system(size: 13, weight: .semibold))
                if let error = job.error { Text(error).font(Theme.small).foregroundStyle(Theme.quiet).lineLimit(2).textSelection(.enabled) }
            }
            Spacer()
            Button("Retry") { Task { await model.retry(job.id) } }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(model.readOnly)
                .help("Retries with the exact same snapshot. No automatic paid retries.")
            Button("Dismiss") { model.dismissedJobIDs.insert(job.id) }.buttonStyle(LinkButtonStyle(color: Theme.quiet))
        }
    }

    private var headline: String {
        let what = job.kind == .generate ? "Generating cards from \(Format.count(job.pages.count, "slide"))" : "Revising a card"
        return job.state == .interrupted ? "\(what) was interrupted" : "\(what) failed"
    }
}

// MARK: - Generate sheet

struct GenerateSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let model: LectureWindowModel

    @State private var additionalInstructions = ""
    @FocusState private var instructionsFocused: Bool
    @State private var rulesTitle = "Global rules"
    @State private var moduleCardCount = 0
    @State private var starting = false

    private var lecture: Lecture { model.lecture }
    private var selected: [Int] { lecture.slides.filter(\.isSelected).map { $0.pageIndex + 1 } }
    private var scope: [Int] { selected }
    private var canGenerate: Bool { !scope.isEmpty && scope.count <= 100 && !starting && !model.readOnly }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Generate cards").font(Theme.heading(26))

            Text("Generate from \(Format.count(selected.count, "selected slide")).")
                .font(Theme.body)
            if !lecture.cards.isEmpty {
                Text("This adds a new set in Review. You can switch between sets to compare cards.")
                    .font(Theme.small).foregroundStyle(Theme.quiet)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Additional instructions (optional)").font(.system(size: 13, weight: .semibold))
                TextEditor(text: $additionalInstructions)
                    .font(Theme.body)
                    .scrollContentBackground(.hidden)
                    .frame(height: 86)
                    .padding(4)
                    .background(Theme.inset, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.border))
                    .overlay(alignment: .topLeading) {
                        if additionalInstructions.isEmpty {
                            Text("What should these cards cover or do differently?")
                                .font(Theme.body).foregroundStyle(Theme.faint)
                                .padding(.leading, 9).padding(.top, 8)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .focused($instructionsFocused)
                    .accessibilityLabel("Additional instructions")
                    .accessibilityIdentifier("generationInstructions")
            }

            if !chatDrafts.isEmpty { fromYourChats }

            VStack(alignment: .leading, spacing: 7) {
                Text("Sent with the slides").font(.system(size: 13, weight: .semibold))
                bullet(rulesTitle)
                let instructions = app.module(model.ref.moduleID)?.instructions.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                bullet(instructions.isEmpty ? "No module instructions" : "Module instructions · \(model.moduleName)")
                let notes = scope.filter { !(model.slide($0 - 1)?.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }.count
                bullet("\(Format.count(notes, "slide note"))")
                let otherPoints = chatPoints.filter { point in !chatDrafts.contains { $0.point == point.id } }
                if !otherPoints.isEmpty { bullet("\(Format.count(otherPoints.count, "learning point")) from your chats") }
                bullet("\(Format.count(moduleCardCount, "existing module card")), marked as already covered")
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.inset, in: RoundedRectangle(cornerRadius: 10))

            HStack {
                Image(systemName: app.settings.backend.iconName)
                Text("\(app.settings.backend.displayName) · \(app.settings.selectedModel) · \(app.settings.backend.billingNote)")
                    .font(Theme.body)
                Spacer()
                Button("Change") { dismiss(); app.showSettings = true }.buttonStyle(LinkButtonStyle())
            }

            if scope.count > 100 {
                ErrorBanner(message: "\(scope.count) slides is over the 100-slide limit per request. Deselect slides or generate in parts; Lectern doesn't split or truncate silently.")
            } else if scope.isEmpty {
                Text("No slides are selected.")
                    .font(Theme.small).foregroundStyle(Theme.quiet)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Generate ⇧↩") { Task { await run() } }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!canGenerate)
            }
        }
        .padding(28)
        .frame(width: 540)
        .background(Theme.surface)
        .background(KeyMonitor { event, _ in
            guard Key.isReturn(event), [.shift, .command].contains(Key.modifiers(event)),
                  (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
            if !event.isARepeat { Task { await run() } }
            return true
        })
        .task {
            instructionsFocused = true
            await loadContext()
        }
    }

    private var chatDrafts: [PromptBuilder.ChatCardDraft] { PromptBuilder.chatCardDrafts(lecture: lecture, pages: scope, includeLinkedDrafts: true) }
    private var chatPoints: [LearningPoint] {
        var seen = Set<UUID>()
        return (lecture.learningPoints + lecture.threads.flatMap(\.learningPoints)).filter {
            seen.insert($0.id).inserted && $0.included && $0.pages.contains(where: { scope.contains($0) })
        }
    }
    /// Cards that come from explanations that clicked; Generate preserves each draft.
    private var fromYourChats: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("From your chats · \(Format.count(chatDrafts.count, "card"))").font(.system(size: 13, weight: .semibold))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(chatDrafts.prefix(5).enumerated()), id: \.element.wirePointID) { index, draft in
                    if index > 0 { Divider().overlay(Theme.border) }
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(draft.front).font(Theme.small).lineLimit(2)
                            Text(Format.slides(draft.pages)).font(Theme.caption).foregroundStyle(Theme.faint)
                        }
                        Spacer(minLength: 6)
                        if let label = kindLabel(draft.kind) {
                            Text(label.text).font(.system(size: 10, weight: .semibold)).foregroundStyle(label.tint)
                                .padding(.horizontal, 5).padding(.vertical, 1.5).background(label.wash, in: RoundedRectangle(cornerRadius: 4))
                        }
                    }.padding(.horizontal, 10).padding(.vertical, 7)
                }
                if chatDrafts.count > 5 {
                    Divider().overlay(Theme.border)
                    Text("and \(chatDrafts.count - 5) more").font(Theme.caption).foregroundStyle(Theme.faint).padding(.horizontal, 10).padding(.vertical, 6)
                }
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.border))
            Text("These explanations guide the new set’s wording and coverage.")
                .font(Theme.caption).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
        }
    }
    private func kindLabel(_ raw: String?) -> (text: String, tint: Color, wash: Color)? {
        switch raw.flatMap(LearningPointKind.init(rawValue:)) {
        case .misconception: ("Misconception", Theme.amber, Theme.amberWash)
        case .ownWords: ("Your words", Theme.good, Theme.goodWash)
        case .understood: ("Clicked", Theme.ai, Theme.aiWash)
        case nil: nil
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(Theme.quiet).frame(width: 4, height: 4)
            Text(text).font(Theme.body)
        }
    }

    private func loadContext() async {
        if let rules = try? await app.store.loadRules() {
            let heading = rules.split(separator: "\n").first { $0.hasPrefix("#") }
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")) }
            rulesTitle = "Global rules · \(heading ?? "rules.md")"
        }
        if let lectures = try? await app.store.lectures(in: model.ref.moduleID) {
            moduleCardCount = lectures.filter { $0.id != lecture.id }.flatMap(\.cards).filter { !$0.isSuperseded && $0.verdict != .bad }.count
        }
    }

    private func run() async {
        guard canGenerate else { return }
        let previousJobIDs = Set(model.lecture.jobs.map(\.id))
        starting = true
        await model.generate(additionalInstructions: additionalInstructions)
        starting = false
        let generationStarted = model.lecture.jobs.contains { $0.kind == .generate && !previousJobIDs.contains($0.id) }
        if generationStarted || model.errorMessage == nil { dismiss() }
    }
}
