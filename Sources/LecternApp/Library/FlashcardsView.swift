import LecternCore
import SwiftUI

struct FlashcardsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("lectern.flashcards.expandedModules") private var savedExpandedModules = ""
    @State private var showingOptions = false
    /// Distance from the settings button's centre to the trailing edge.
    @State private var settingsButtonInset: CGFloat = 0
    /// The same distance when the popover opened. The button grows with its label and would drag the popover along.
    @State private var popoverInset: CGFloat = 0

    private var expandedModules: Set<UUID> {
        Set(savedExpandedModules.split(separator: ",").compactMap { UUID(uuidString: String($0)) })
    }

    var body: some View {
        ScrollView {
            let catalog = model.studyCatalog
            let now = model.studyNow
            let plan = model.studyPlan
            let expanded = expandedModules
            VStack(alignment: .leading, spacing: 16) {
                header(catalog, plan: plan)
                if let error = model.studyError { ErrorBanner(message: error) }
                if let error = model.customStudyError, !showingOptions {
                    ErrorBanner(message: error) { model.customStudyError = nil }
                }
                overallPace(catalog, now: now)
                ForEach(catalog.decks, id: \.module.id) { deck in
                    FlashcardsDeckView(deck: deck, now: now, isExpanded: expanded.contains(deck.id)) {
                        toggleExpansion(deck.id)
                    }
                }
                if model.studyLoading {
                    ProgressView("Loading flashcards…").frame(maxWidth: .infinity).panel()
                } else if catalog.decks.isEmpty {
                    Text("Approve cards in Review first.")
                        .font(Theme.body).foregroundStyle(Theme.quiet)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .panel()
                }
            }
            .padding(.horizontal, 40).padding(.vertical, 36)
            .frame(maxWidth: 1240, alignment: .leading)
        }
    }

    private func toggleExpansion(_ moduleID: UUID) {
        var expanded = expandedModules
        if expanded.remove(moduleID) == nil { expanded.insert(moduleID) }
        savedExpandedModules = expanded.map(\.uuidString).sorted().joined(separator: ",")
    }

    private func header(_ catalog: StudyCatalog, plan: StudyPlan) -> some View {
        HStack(alignment: .bottom, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                let cards = catalog.decks.reduce(0) { $0 + $1.approvedCount }
                Text("\(Format.count(cards, "card")) · \(Format.count(catalog.decks.count, "module"))").eyebrow()
                Text("Flashcards").modifier(Theme.display)
                    .accessibilityAddTraits(.isHeader)
            }
            .fixedSize()
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                headerActions(catalog, plan: plan, showsWorkload: true)
                headerActions(catalog, plan: plan, showsWorkload: false)
                headerActions(catalog, plan: plan, showsWorkload: false, shortLabel: true)
            }
            .coordinateSpace(.named(Self.actionsSpace))
            .overlay(alignment: .bottomTrailing) {
                Color.clear.frame(width: 2 * popoverInset, height: 1)
                    .allowsHitTesting(false)
                    .popover(isPresented: $showingOptions, arrowEdge: .bottom) { StudySettingsPopover(isPresented: $showingOptions) }
            }
            .padding(.bottom, 5)
        }
        .frame(minHeight: 104, alignment: .bottomLeading)
        .padding(.bottom, 6)
    }

    private static let actionsSpace = "flashcards-actions"

    private func headerActions(_ catalog: StudyCatalog, plan: StudyPlan, showsWorkload: Bool, shortLabel: Bool = false) -> some View {
        let custom = model.customStudy
        return HStack(spacing: 8) {
            if showsWorkload { workload(plan.cards.count) }
            exportButton(catalog.decks.map(\.module))
            StudySettingsButton(custom: custom, shortLabel: shortLabel) {
                popoverInset = settingsButtonInset
                showingOptions = true
            }
                .onGeometryChange(for: CGFloat.self) { proxy in
                    let trailingEdge = proxy.bounds(of: .named(Self.actionsSpace))?.maxX ?? 0
                    return max(0, trailingEdge - proxy.size.width / 2)
                } action: { settingsButtonInset = $0 }
            if !custom.isEmpty {
                Button("Reset") { model.resetCustomStudy() }
                    .buttonStyle(LinkButtonStyle(color: Theme.quiet))
                    .padding(.leading, 2).padding(.trailing, 6)
                    .accessibilityLabel("Reset study settings to defaults")
                    .help("Reset study settings to defaults")
            }
            Button {
                Task { await model.startStudy(scope: .all) }
            } label: {
                StudyStartLabel(title: "Study all", count: plan.startingCount)
            }.buttonStyle(PrimaryButtonStyle()).disabled(model.studyLoading)
        }
        .fixedSize()
    }

    private func workload(_ count: Int) -> some View {
        let minutes = max(1, Int((Double(count) * 16 / 60).rounded()))
        return Text(count == 0 ? "0 today" : "\(count) today · about \(minutes) min")
            .font(Theme.small).foregroundStyle(Theme.quiet).monospacedDigit()
            .padding(.trailing, 5)
    }

    @ViewBuilder private func exportButton(_ modules: [Module]) -> some View {
        if modules.count > 1 {
            Menu {
                ForEach(modules) { module in
                    Button("Export \(module.name)") { model.selection = .flashcardExport(module.id) }
                }
            } label: {
                Image(systemName: "square.and.arrow.up").frame(width: 16, height: 22)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Export to Anki")
            .help("Export to Anki (backup)")
        } else if let module = modules.first {
            Button {
                model.selection = .flashcardExport(module.id)
            } label: {
                Image(systemName: "square.and.arrow.up").frame(width: 16, height: 22)
            }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityLabel("Export to Anki")
            .help("Export to Anki (backup)")
        }
    }

    @ViewBuilder private func overallPace(_ catalog: StudyCatalog, now: Date) -> some View {
        if let cap = catalog.preferences.overallNewLimit {
            let needed = catalog.decks.reduce(0) { $0 + ($1.neededPerDay(now: now) ?? 0) }
            if needed > cap {
                Label("Your overall cap of \(cap) is below the \(needed) a day these exams need.", systemImage: "exclamationmark.triangle")
                    .font(Theme.body).foregroundStyle(Theme.amber)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .panel(padding: 14, fill: Theme.amberWash, stroke: Theme.amber.opacity(0.25))
            }
        }
    }
}

private struct FlashcardsDeckView: View {
    @Environment(AppModel.self) private var model
    let deck: StudyDeck
    let now: Date
    let isExpanded: Bool
    let toggleExpansion: () -> Void
    @State private var selectedLectures: Set<UUID> = []
    @State private var includeFuture = false

    private let progressWidth: CGFloat = 130
    private let todayWidth: CGFloat = 145

    var body: some View {
        let module = deck.module
        let plan = model.studyCatalog.plan(scope: .module(module.id), shuffleSeed: model.studyShuffleSeed, now: now)
        let currentNew = plan.cards.count { $0.memory == nil }
        VStack(spacing: 0) {
            deckHeader(module, plan: plan, new: currentNew)
            if isExpanded {
                Divider()
                if plan.approvedCount > 0 {
                    StudyProgressMeter(value: deck.seenCount, total: plan.approvedCount, unit: "seen")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 22).padding(.vertical, 10)
                    Divider()
                    lectureTable(plan: plan)
                } else {
                    Text("Approve cards in Review first.").font(Theme.small).foregroundStyle(Theme.quiet)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 22).padding(.vertical, 13)
                }
            }
        }
        .panel(padding: 0)
    }

    private func deckHeader(_ module: Module, plan: StudyPlan, new: Int) -> some View {
        HStack(spacing: 12) {
            Button(action: toggleExpansion) {
                HStack(spacing: 10) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.quiet)
                        .frame(width: 30, height: 30)
                        .background(Theme.inset, in: RoundedRectangle(cornerRadius: Radius.m))
                        .accessibilityHidden(true)
                    Text(module.name).font(Theme.heading(23)).lineLimit(1)
                    Text(Format.examLine(module.examDate, now: now))
                        .font(Theme.small).foregroundStyle(Theme.quiet).fixedSize()
                }
                .padding(.leading, 18)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? "Hide lectures in \(module.name)" : "Show lectures in \(module.name)")
            .accessibilityValue(Format.examLine(module.examDate, now: now))
            if let workload = studyCounts(due: plan.dueCount, new: new) {
                Text(workload).font(Theme.body.monospacedDigit()).foregroundStyle(Theme.quiet).fixedSize()
            }
            if plan.startingCount > 0 {
                Button("Study \(plan.startingCount)") {
                    Task { await model.startStudy(scope: .module(module.id)) }
                }.buttonStyle(SecondaryButtonStyle())
            } else if plan.approvedCount == 0 {
                Text("No approved cards").font(Theme.small).foregroundStyle(Theme.quiet)
            } else if plan.dueCount == 0 {
                Text("Done today").font(Theme.small).foregroundStyle(Theme.quiet)
            }
        }.padding(.trailing, 19)
    }

    private func studyCounts(due: Int, new: Int) -> String? {
        let counts = [due > 0 ? "\(due.formatted()) due" : nil, new > 0 ? "\(new.formatted()) new" : nil]
            .compactMap { $0 }
        return counts.isEmpty ? nil : counts.joined(separator: " · ")
    }

    @ViewBuilder private func lectureTable(plan: StudyPlan) -> some View {
        let assets = Dictionary(grouping: deck.approvedCards, by: \.lectureID)
        let lectures = deck.lectures.filter { assets[$0.id] != nil }
        let newByLecture = Dictionary(grouping: plan.cards.filter { $0.memory == nil }, by: \.lectureID)
        HStack(spacing: 13) {
            Color.clear.frame(width: 18, height: 1).accessibilityHidden(true)
            Text("Lecture").frame(maxWidth: .infinity, alignment: .leading)
            Text("Progress").frame(width: progressWidth, alignment: .leading)
            Text("Today").frame(width: todayWidth, alignment: .leading)
        }.eyebrow().padding(.horizontal, 22).padding(.vertical, 9)
        ForEach(lectures) { lecture in
            Divider()
            lectureRow(lecture, cards: assets[lecture.id, default: []], new: newByLecture[lecture.id]?.count ?? 0)
        }
        let selected = lectures.filter { selectedLectures.contains($0.id) }
        if !selected.isEmpty {
            Divider()
            selectedBar(selected)
        }
    }

    private func lectureRow(_ lecture: Lecture, cards: [StudyCard], new: Int) -> some View {
        let seen = cards.count { $0.memory != nil }
        let due = cards.count { $0.memory.map { $0.due <= now } ?? false }
        let workload = studyCounts(due: due, new: new)
        let checked = selectedLectures.contains(lecture.id)
        let title = lectureTitle(lecture)
        return Button {
            if checked { selectedLectures.remove(lecture.id) }
            else { selectedLectures.insert(lecture.id) }
        } label: {
            HStack(spacing: 13) {
                Image(systemName: checked ? "checkmark.square.fill" : "square")
                    .foregroundStyle(checked ? Theme.accentText : Theme.faint)
                    .frame(width: 18)
                Text(title).font(Theme.body.weight(.medium)).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(seen.formatted()) of \(cards.count.formatted()) seen")
                    .foregroundStyle(Theme.quiet)
                    .frame(width: progressWidth, alignment: .leading)
                Text(workload ?? "—")
                    .fontWeight(workload == nil ? .regular : .medium)
                    .foregroundStyle(workload == nil ? Theme.quiet : Theme.ink)
                    .frame(width: todayWidth, alignment: .leading)
            }
            .font(Theme.small.monospacedDigit()).foregroundStyle(Theme.ink)
            .padding(.horizontal, 22).padding(.vertical, 10)
            .background(checked ? Theme.goodWash : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue("\(seen) of \(cards.count) cards seen. \(workload ?? "No cards queued today")")
        .accessibilityAddTraits(checked ? .isSelected : [])
    }

    private func lectureTitle(_ lecture: Lecture) -> String {
        guard let slot = deck.module.lectureSlots[lecture.id] else { return lecture.name }
        return Format.lectureTitle(index: slot - 1, name: lecture.name)
    }

    private func selectedBar(_ selected: [Lecture]) -> some View {
        let scope = StudyScope.lectures(moduleID: deck.module.id, lectureIDs: Set(selected.map(\.id)))
        let plan = model.studyCatalog.plan(scope: scope, includeFuture: includeFuture,
                                          shuffleSeed: model.studyShuffleSeed, now: now)
        return HStack(spacing: 12) {
            Text(selected.count == 1 ? lectureTitle(selected[0]) : Format.count(selected.count, "lecture"))
                .font(Theme.body.weight(.semibold)).lineLimit(1)
            Toggle("Also cards not due yet", isOn: $includeFuture)
                .toggleStyle(.checkbox).font(Theme.small)
            Spacer(minLength: 0)
            Button("Clear") { selectedLectures.removeAll(); includeFuture = false }
                .buttonStyle(LinkButtonStyle(color: Theme.quiet))
            Button("Study \(Format.count(plan.startingCount, "card"))") {
                let early = includeFuture
                Task { await model.startStudy(scope: scope, includeFuture: early) }
            }
            .buttonStyle(PrimaryButtonStyle()).disabled(plan.startingCount == 0)
        }
        .padding(.horizontal, 22).padding(.vertical, 10)
        .background(Theme.goodWash, in: .rect(bottomLeadingRadius: Radius.l, bottomTrailingRadius: Radius.l))
    }
}

struct StudyStartLabel: View {
    let title: String
    let count: Int

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
            Tag(count.formatted(), tone: .onAccent, shape: .pill).monospacedDigit()
        }.accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title), \(Format.count(count, "card"))")
    }
}

struct StudyProgressMeter: View {
    let value: Int
    let total: Int
    let unit: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ProgressBar(value: Double(value), total: Double(total), tone: .accent)
                .accessibilityHidden(true)
            Text("\(value) of \(total) \(unit)")
                .font(Theme.small).monospacedDigit().foregroundStyle(Theme.quiet)
        }
    }
}
