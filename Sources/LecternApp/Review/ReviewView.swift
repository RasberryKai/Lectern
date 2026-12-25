import AppKit
import LecternCore
import SwiftUI

private struct NewCardButton: View {
    let model: LectureWindowModel
    var compact = false

    var body: some View {
        Button {
            Task {
                let card = Card(front: "", back: "")
                await model.dispatch(.addCards([card]))
                model.setTestMode(false)
                model.showReviewCard(card.id)
            }
        } label: {
            if compact { Image(systemName: "plus").frame(width: 14, height: 16) }
            else { Label("New card", systemImage: "plus") }
        }
        .buttonStyle(SecondaryButtonStyle())
        .disabled(model.readOnly)
        .accessibilityLabel("New card")
        .help("New card")
    }
}

struct ReviewView: View {
    @Bindable var model: LectureWindowModel
    var focus: FocusState<EditorField?>.Binding

    var body: some View {
        LecturePanes(model: model) {
            CardList(model: model)
        } stage: {
            GeometryReader { geometry in
                ScrollView {
                    reviewStage
                        .frame(maxWidth: 560)
                        .padding(.horizontal, min(40, max(12, geometry.size.width * 0.04)))
                        .padding(.vertical, 24)
                        .frame(maxWidth: .infinity)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard !model.readOnly, model.lecture.pageCount == 0,
                      urls.contains(where: { $0.pathExtension.lowercased() == "pdf" }) else { return false }
                Task { await model.app.openPDFEditor(for: model.ref, adding: urls) }
                return true
            }
        } right: {
            LectureSidebar(model: model, focus: focus)
        }
        .onAppear { model.app.backgroundChats.review = model }
        .onDisappear {
            if model.app.backgroundChats.review === model { model.app.backgroundChats.review = nil }
        }
        .onChange(of: model.selectedCardID, initial: true) {
            if let id = model.selectedCardID { model.app.backgroundChats.seen(id, in: model.ref) }
        }
    }

    private var reviewStage: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !model.activeCards.isEmpty {
                HStack {
                    if model.selectedCard != nil { CardPager(model: model) }
                    Spacer()
                    modePicker
                }
            }
            if let card = model.selectedCard {
                if let solve = card.solve {
                    SolveCardDetail(model: model, card: card, solve: solve)
                        .id(card.id)
                } else {
                    CardDetail(model: model, card: card, focus: focus)
                        .id(card.id)
                }
            } else if !model.activeCards.isEmpty || model.cardRuns.isEmpty {
                // While the first cards are written, a sidebar shows the progress and the stage stays empty.
                emptyState
            }
        }
    }

    private var modePicker: some View {
        HStack(spacing: 0) {
            reviewModeButton("Browse", test: false)
            reviewModeButton("Test", test: true)
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.m))
        .clipShape(RoundedRectangle(cornerRadius: Radius.m))
        .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Theme.borderStrong))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Review mode")
        .help("T switches Browse / Test")
    }

    private func reviewModeButton(_ title: String, test: Bool) -> some View {
        let selected = model.testMode == test
        return Button { model.setTestMode(test) } label: {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(selected ? Theme.canvas : Theme.quiet)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(selected ? Theme.ink : .clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            let progress = model.scopedReviewProgress
            if model.activeCards.isEmpty {
                Text("No cards yet").font(Theme.heading(22))
                Text(model.lecture.pageCount > 0
                     ? "Select slides in Prepare, then choose Make cards. New cards land here for review."
                     : "Add the lecture PDF, or make cards without slides: write one yourself, or ask AI with your words, screenshots or files.")
                    .font(Theme.body).foregroundStyle(Theme.quiet)
                if model.lecture.pageCount > 0 {
                    Button("Go to Prepare") { model.setMode(.prepare) }.buttonStyle(PrimaryButtonStyle())
                } else {
                    HStack(spacing: 10) {
                        Button("Add PDF…") {
                            let picker = NSOpenPanel()
                            picker.allowedContentTypes = [.pdf]
                            if picker.runModal() == .OK {
                                Task { await model.app.openPDFEditor(for: model.ref, adding: picker.urls) }
                            }
                        }.buttonStyle(PrimaryButtonStyle()).disabled(model.readOnly)
                        NewCardButton(model: model)
                    }
                    Label("Drop the lecture PDF anywhere here", systemImage: "arrow.down.to.line")
                        .foregroundStyle(Theme.accentText).font(Theme.body.weight(.semibold))
                        .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                        .background(Theme.goodWash, in: RoundedRectangle(cornerRadius: Radius.l))
                        .overlay(RoundedRectangle(cornerRadius: Radius.l).strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4])))
                        .padding(.top, 16)
                }
            } else if model.reviewSearch.isEmpty && (model.reviewFilter == .unreviewed || progress.total == 0)
                        && progress.reviewed == progress.total {
                Text("Review done").font(Theme.heading(22))
                Text("\(Format.count(model.approvedCount, "Good card")) ready for study.")
                    .font(Theme.body).foregroundStyle(Theme.quiet)
                HStack(spacing: 10) {
                    if model.testMode {
                        Button("Export to Anki") {
                            Task { await model.app.returnToLibrary(destination: .export(model.ref.moduleID, lectureID: model.ref.lectureID)) }
                        }.buttonStyle(PrimaryButtonStyle())
                    }
                    if progress.total > 0 {
                        Button("Show all cards") { model.setReviewFilter(.all) }.buttonStyle(SecondaryButtonStyle())
                    }
                }
            } else {
                Text("No cards in this view").font(Theme.heading(22))
                if model.reviewSearch.isEmpty {
                    Button("Show all cards") { model.setReviewFilter(.all) }.buttonStyle(SecondaryButtonStyle())
                } else {
                    Button("Clear search") { model.reviewSearch = ""; model.setReviewFilter(model.reviewFilter) }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Card list

private struct CardList: View {
    @Bindable var model: LectureWindowModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func row(_ card: Card, numbers: [UUID: Int]) -> some View {
        let updated = model.app.backgroundChats.updated(card.id, in: model.ref)
        return Button { model.selectCard(card.id) } label: {
            CardRow(card: card, updated: updated, number: numbers[card.id] ?? 0, largestNumber: numbers.count,
                    issues: !model.lecture.issues(for: card).isEmpty,
                    revising: model.runningJobs.contains { $0.kind == .revise && $0.targetCardID == card.id },
                    selected: card.id == model.selectedCardID)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(card.id == model.selectedCardID ? .isSelected : [])
        .accessibilityLabel("Card \(numbers[card.id] ?? 0), \(updated ? "Updated by AI, " : "")\(card.front), \(card.verdict.v2Title)")
        .accessibilityHint(card.solve == nil ? "" : "Solve card")
    }

    private enum ListItem: Identifiable {
        case run(Job, count: Int), card(Card), divider
        private static let dividerID = UUID()
        var id: UUID {
            switch self {
            case .run(let job, _): job.id
            case .card(let card): card.id
            case .divider: Self.dividerID
            }
        }
    }

    private func listItems(_ list: (justAdded: [(job: Job, cards: [Card])], rest: [Card])) -> [ListItem] {
        let headings = list.justAdded.count + model.hiddenRuns.count > 1
        var items = list.justAdded.flatMap { group in
            (headings ? [ListItem.run(group.job, count: group.cards.count)] : []) + group.cards.map(ListItem.card)
        }
        if !items.isEmpty && !list.rest.isEmpty { items.append(.divider) }
        return items + list.rest.map(ListItem.card)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Theme.faint)
                        TextField("Search cards", text: $model.reviewSearch).textFieldStyle(.plain).font(.system(size: 13))
                            .accessibilityLabel("Search cards")
                            .onChange(of: model.reviewSearch) { _, _ in model.setReviewFilter(model.reviewFilter) }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.m))
                    .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Theme.border))
                    NewCardButton(model: model, compact: true)
                }
                SegmentedControl(options: [(ReviewFilter.all, "All"), (ReviewFilter.unreviewed, "To Review")],
                                 selection: Binding(get: { model.reviewFilter }, set: { model.setReviewFilter($0) }),
                                 fillsWidth: true)
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 12)
            Rectangle().fill(Theme.border).frame(height: 1)
            let numbers = model.cardNumbers
            let list = model.reviewList
            let items = listItems(list)
            let running = model.hiddenRuns
            ScrollViewReader { proxy in
                ScrollView {
                    // Progress rows stay out of the lazy stack: it doesn't bring back a row that folded to zero height.
                    VStack(spacing: 2) {
                        // The first cards of a lecture go straight into the main list.
                        if !list.justAdded.isEmpty || (!running.isEmpty && !model.activeCards.isEmpty) {
                            Text("Just added").eyebrow().frame(maxWidth: .infinity, alignment: .leading).padding(8)
                        }
                        ForEach(running) { job in
                            CardRunRow(model: model, job: job)
                                .transition(reduceMotion ? .opacity : .modifier(active: FoldRunRow(fraction: 0), identity: FoldRunRow(fraction: 1)))
                        }
                        if list.justAdded.isEmpty && !running.isEmpty && !list.rest.isEmpty { Divider().padding(8) }
                        // One ForEach for every row: a card that moves between two keeps a stale copy in the lazy stack.
                        LazyVStack(spacing: 2) {
                            ForEach(items) { item in
                                switch item {
                                case .run(let job, let count):
                                    let time = (job.finishedAt ?? job.startedAt).formatted(date: .omitted, time: .shortened)
                                    Text("\(model.runChatName(job)) · \(Format.count(count, "card")) from \(model.runOrigin(job)) · \(time)")
                                        .lineLimit(1)
                                        .font(Theme.caption).foregroundStyle(Theme.quiet)
                                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.top, 8)
                                case .card(let card): row(card, numbers: numbers).transition(.opacity)
                                case .divider: Divider().padding(8)
                                }
                            }
                        }
                    }
                    .padding(6)
                    .animation(.easeOut(duration: 0.15), value: running.map(\.id))
                    .animation(.easeOut(duration: 0.15), value: items.map(\.id))
                }
                .onChange(of: model.selectedCardID) { _, id in
                    guard let id else { return }
                    withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(id) }
                }
            }
        }
        .background(Theme.inset)
    }
}

private struct CardRow: View {
    let card: Card
    let updated: Bool
    let number: Int
    let largestNumber: Int
    let issues: Bool
    let revising: Bool
    let selected: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text("\(largestNumber)")
                .hidden()

                .font(Theme.caption)
                .monospacedDigit()
                .foregroundStyle(Theme.quiet)
                .fixedSize()
                .frame(minWidth: 16, minHeight: 16)
                .overlay {
                    if updated { AIUpdateDot() } else { Text("\(number)").font(Theme.caption).monospacedDigit().foregroundStyle(Theme.quiet) }
                }
                .accessibilityHidden(true)
            HStack(spacing: 5) {
                if card.solve != nil {
                    Tag("solve", tone: .ai, shape: .square)
                }
                Text(card.front.isEmpty ? "Empty front" : card.front)
                    .font(.system(size: 12.5))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            tag
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(selected ? Theme.surface : .clear, in: RoundedRectangle(cornerRadius: Radius.m))
        .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(selected ? Theme.ai : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
    }

    private var tag: some View {
        HStack(spacing: 5) {
            if card.proposal != nil || card.flag != nil { Image(systemName: "sparkles").font(.system(size: 11)).foregroundStyle(Theme.ai) }
            if revising { ProgressView().controlSize(.mini) }
            else { StatusDot(issues ? .bad : card.verdict.status) }
        }
        .accessibilityLabel(card.verdict.v2Title)
    }
}

private struct SolveCardDetail: View {
    @Bindable var model: LectureWindowModel
    let card: Card
    let solve: SolveCard

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                if let sample = solve.draft.sample.checkedContent {
                    SolveExerciseView(
                        content: sample, mode: model.testMode ? .attempt : .browse, canReveal: model.testMode,
                        showAnswerKey: model.testMode && !model.answerHidden, showsMistakeMessages: true,
                        onReveal: model.revealAnswer, onCheck: { _ in model.revealAnswer() }
                    )
                    .id(model.testMode)
                    .id(sample)
                } else {
                    Text("This exercise needs a valid answer key.")
                        .foregroundStyle(Theme.bad)
                        .padding(.horizontal, 26).padding(.vertical, 20)
                    if model.answerHidden { VerdictBar(model: model) }
                }
                if !model.answerHidden {
                    if let flag = card.flag {
                        Label(flag, systemImage: "sparkles").font(Theme.small).foregroundStyle(Theme.ai)
                            .padding(.horizontal, 26).padding(.bottom, 14)
                    }
                    let issues = model.lecture.issues(for: card)
                    if !issues.isEmpty {
                        ReviewIssues(model: model, card: card, issues: issues)
                            .padding(.horizontal, 26).padding(.bottom, 14)
                    }
                    Rectangle().fill(Theme.border).frame(height: 1)
                    variation.padding(.horizontal, 26).padding(.vertical, 20)
                    VerdictBar(model: model, wholeCard: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.l))
            .clipShape(RoundedRectangle(cornerRadius: Radius.l))
            .overlay(RoundedRectangle(cornerRadius: Radius.l).strokeBorder(Theme.border).allowsHitTesting(false))
            hints
            if !model.answerHidden, let proposal = card.proposal {
                ProposalCard(model: model, card: card, proposal: proposal)
            }
        }
    }

    private var variation: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What changes between versions")
                .font(.system(size: 11.5, weight: .semibold))
                .tracking(0.2)
                .foregroundStyle(Theme.quiet)
            Text(answerFormat).foregroundStyle(Theme.quiet)
            if solve.draft.reusesSample {
                Text("The starting order is shuffled each time.")
                stableVariation("The items and their accepted order.")
            } else {
                Text(solve.draft.variation)
                stableVariation(solve.draft.skill)
            }
        }
        .font(.system(size: 14))
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Theme.inset, in: RoundedRectangle(cornerRadius: Radius.m))
        .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Theme.border))
    }

    private var answerFormat: String {
        let descriptions = solve.draft.sample.fields.compactMap { field -> String? in
            if let input = field.input {
                let name = input.kind.rawValue.capitalized
                let details = input.acceptedFormats.map(\.label).joined(separator: " / ")
                return details.isEmpty ? name : "\(name): \(details)"
            }
            if let choice = field.choice { return choice.multiple ? "Choice: select all that apply" : "Choice: select one" }
            if field.order != nil { return "Order: put the items in sequence" }
            if let grid = field.grid { return "Grid: \(grid.columns.joined(separator: " · "))" }
            return nil
        }
        var seen = Set<String>()
        return descriptions.filter { seen.insert($0).inserted }.joined(separator: " · ")
    }

    private func stableVariation(_ description: String) -> some View {
        Text("\(Text("Stays the same:").fontWeight(.semibold).foregroundStyle(Theme.ink)) \(description)")
            .foregroundStyle(Theme.quiet)
    }

    private var hints: some View {
        let left = model.answerHidden ? ["Answer it like in Study", "↩ check"] : ["← → move", "T Browse / Test"]
        let right = model.answerHidden ? ["Space show answer", "← → skip"] : ["Source slides and Ask AI live in the sidebar"]
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { hintLabels(left + right) }.fixedSize()
            VStack(spacing: 6) {
                HStack(spacing: 14) { hintLabels(left) }
                HStack(spacing: 14) { hintLabels(right) }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.faint)
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }

    private func hintLabels(_ labels: [String]) -> some View {
        ForEach(labels, id: \.self) { Text($0) }
    }
}

struct SolveRevisionRequest: View {
    let addsCard: Bool
    let submit: (String) -> Void
    @State private var request = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let feedback = request.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 12) {
            Text(addsCard ? "Add a solve card" : "Request a change").font(Theme.heading(20))
            Text(addsCard ? "Lectern will draft a practice case based on this flip card."
                 : "What should change about this exercise?").font(Theme.body).foregroundStyle(Theme.quiet)
            TextField(addsCard ? "What should it practice? (optional)" : "Describe the change",
                      text: $request, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(3...6)
                .lecternField(size: .md, focus: $focused)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(addsCard ? "Request solve card" : "Request change") {
                    dismiss()
                    submit(addsCard ? "Add a separate solve card that applies this rule. \(feedback)" : feedback)
                }
                .buttonStyle(PrimaryButtonStyle(tint: Theme.ai))
                .disabled(!addsCard && feedback.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 420)
        .onAppear { focused = true }
    }
}

// MARK: - Card detail

private struct CardDetail: View {
    @Bindable var model: LectureWindowModel
    let card: Card
    var focus: FocusState<EditorField?>.Binding
    @State private var editingSide: EditorField?

    var body: some View {
        let issues = model.lecture.issues(for: card)
        // Test mode: everything that gives the answer away waits for Space.
        let hidden = model.answerHidden
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                if !hidden, let flag = card.flag {
                    VStack(alignment: .leading, spacing: 10) {
                        Label { Text("**AI flagged this card.** \(flag)") } icon: { Image(systemName: "sparkles") }
                            .font(Theme.body).foregroundStyle(Theme.ai)
                        HStack(spacing: 20) {
                            Button("Fix it with AI") { model.fixFlagWithClaude(cardID: card.id); focus.wrappedValue = .ask }
                                .buttonStyle(LinkButtonStyle(color: Theme.ai))
                                .disabled(model.isShowingAskActivity)
                            Button("Dismiss") { model.dismissFlag(cardID: card.id) }
                                .buttonStyle(LinkButtonStyle(color: Theme.quiet))
                        }.disabled(model.readOnly)
                    }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.aiWash, in: RoundedRectangle(cornerRadius: Radius.m)).padding(16)
                }
                if !hidden, !issues.isEmpty { ReviewIssues(model: model, card: card, issues: issues).padding(12) }
                side("Front", text: $model.editorFront, field: .front, size: 24)
                Rectangle().fill(Theme.border).frame(height: 1)
                if hidden { answerPrompt } else { answer }
                VerdictBar(model: model)
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.l))
            .overlay(RoundedRectangle(cornerRadius: Radius.l).strokeBorder(Theme.border))
            .clipShape(RoundedRectangle(cornerRadius: Radius.l))
            if !hidden { MathChoices(model: model, card: card) }
            hints(hidden: hidden)
            if !hidden { history }
        }
        .onChange(of: hidden) { _, hidden in
            if hidden && editingSide == .back { editingSide = nil }
        }
        .onChange(of: editingSide) { old, _ in
            if old != nil { Task { await model.run { try await model.session.flushEdits() } } }
        }
    }

    /// Stands in for the back until Space. Clicking it reveals too; the button sits in the verdict bar.
    private var answerPrompt: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Back").eyebrow()
            Text("Answer it in your head first.")
                .font(.system(size: 19)).foregroundStyle(Theme.faint)
                .padding(.vertical, 4)
        }
        .padding(.horizontal, 26).padding(.vertical, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { model.revealAnswer() }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Show answer")
        .accessibilityAction { model.revealAnswer() }
    }

    @ViewBuilder private var answer: some View {
        side("Back", text: $model.editorBack, field: .back, size: 19)
            .transition(.opacity)
        if model.runningJobs.contains(where: { $0.kind == .revise && $0.targetCardID == card.id }) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Revising in the background…").font(Theme.small).foregroundStyle(Theme.ai)
            }.padding(16)
        }
        if let proposal = card.proposal { ProposalCard(model: model, card: card, proposal: proposal).padding(16) }
    }

    private func hints(hidden: Bool) -> some View {
        HStack(spacing: 12) {
            if hidden {
                Text("Space show answer").font(Theme.caption)
                Text("← → skip").font(Theme.caption)
            } else {
                Text("← → move").font(Theme.caption)
                Button("U undo") { Task { await model.undo() } }.buttonStyle(.plain).disabled(!model.canUndoReview)
                if model.testMode { Text("Rate the card, not your memory").font(Theme.caption) }
            }
        }.font(Theme.small).foregroundStyle(Theme.faint).frame(maxWidth: .infinity)
    }

    private func side(_ title: String, text: Binding<String>, field: EditorField, size: CGFloat) -> some View {
        let editing = editingSide == field && !model.readOnly
        let emphasized = field == .front
        let rendered = RenderedCardText(text: text.wrappedValue, size: size, emphasized: emphasized)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).eyebrow()
                if !model.readOnly {
                    Spacer()
                    if editing {
                        Button("Done") { NSApp.keyWindow?.makeFirstResponder(nil) }
                            .buttonStyle(LinkButtonStyle())
                            .help("Save card edit · ⇧↩")
                    } else if rendered.showsRenderedPreview {
                        Button("Edit source") { editingSide = field }
                            .buttonStyle(LinkButtonStyle())
                            .accessibilityLabel(Text("Edit \(title.lowercased()) source"))
                    }
                }
            }
            if !model.readOnly && (editing || !rendered.showsRenderedPreview) {
                CardSourceEditor(
                    text: Binding(get: { text.wrappedValue }, set: {
                        guard model.editorCardID == card.id else { return }
                        text.wrappedValue = $0
                        model.editorChanged()
                    }),
                    label: title, size: size, emphasized: emphasized,
                    focusesOnMount: editing || (field == .front && card.front.isEmpty && card.back.isEmpty),
                    onFocus: { editingSide = field }
                ) {
                    if editingSide == field { editingSide = nil }
                }
            } else {
                rendered
            }
        }
        .padding(.horizontal, 26).padding(.vertical, 20)
    }

    @ViewBuilder private var history: some View {
        if card.history.count > 1 {
            HStack(spacing: 10) {
                Text("\(Format.count(card.history.count - 1, "revision")) since the original").font(Theme.caption).foregroundStyle(Theme.quiet)
                Button("Restore original") { Task { await model.restoreOriginal() } }
                    .buttonStyle(LinkButtonStyle(color: Theme.quiet)).disabled(model.readOnly)
                if model.canUndoReview {
                    Button("Undo  U") { Task { await model.undo() } }.buttonStyle(LinkButtonStyle(color: Theme.quiet)).disabled(model.readOnly)
                }
            }
        }
    }
}

private struct ReviewIssues: View {
    let model: LectureWindowModel
    let card: Card
    let issues: [CardIssue]

    var body: some View {
        Banner(.bad, title: "Approval is blocked until this is fixed",
               message: issues.map(\.message).joined(separator: "\n")) {
            if issues.contains(where: { $0.kind == .importSyntax }) {
                Button("Mark as fixed") { Task { await model.dispatch(.resolveIssue(cardID: card.id)) } }
                    .buttonStyle(LinkButtonStyle()).disabled(model.readOnly)
            }
        }
    }
}

// MARK: - Ambiguous math

private struct MathChoices: View {
    let model: LectureWindowModel
    let card: Card

    var body: some View {
        let spans = (FlashcardMathAnalyzer.analyze(card.front) + FlashcardMathAnalyzer.analyze(card.back)).filter(\.requiresChoice)
        let unique = spans.reduce(into: [MathSourceSpan]()) { result, span in
            if !result.contains(where: { $0.source == span.source }) { result.append(span) }
        }
        if !unique.isEmpty {
            Banner(.amber, title: "Ambiguous math",
                   message: "Anki needs to know whether these dollar signs are math or plain text.") {
                ForEach(unique, id: \.source) { span in
                    HStack {
                        Text(span.source).font(.system(size: 12, design: .monospaced)).lineLimit(1)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Theme.inset, in: RoundedRectangle(cornerRadius: Radius.s))
                        Spacer()
                        SegmentedControl(options: [(MathInterpretation?.some(.treatAsMath), "Math"), (MathInterpretation?.some(.keepAsText), "Text")],
                                         selection: Binding(get: { card.mathInterpretations[span.source] },
                                                            set: { value in
                                                                guard let value else { return }
                                                                Task { await model.dispatch(.setMathInterpretation(cardID: card.id, span: span.source, value)) }
                                                            }),
                                         size: .sm)
                            .disabled(model.readOnly)
                    }
                }
            }
        }
    }
}

// MARK: - Proposal

private struct ProposalCard: View {
    let model: LectureWindowModel
    let card: Card
    let proposal: Proposal

    private var addsSolveCard: Bool {
        card.solve == nil && proposal.cards.count == 1 && proposal.cards[0].solve != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(proposal.cards.count > 1 ? "Proposed change · split into \(proposal.cards.count) cards" : "Proposed change")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.aiStrong)
                Spacer()

            }
            if card.proposalIsStale {
                Label("You edited this card after asking. The diff compares with your current text.", systemImage: "clock.arrow.circlepath")
                    .font(Theme.small).foregroundStyle(Theme.amber)
            }
            switch proposal.state {
            case .pending:
                HStack { ProgressView().controlSize(.small); Text("Waiting for AI…").font(Theme.small) }
            case .failed:
                Text("This proposal failed. Discard it to request the change again.").font(Theme.small).foregroundStyle(Theme.bad)
            case .ready:
                if proposal.cards.count == 1, let draft = proposal.cards.first {
                    if let solve = draft.solve {
                        SolveExerciseView(content: solve.sample, mode: .browse, showsMistakeMessages: true)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.m))
                            .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Theme.border))
                            .id(solve.sample)
                            .id(proposal.id)
                        Text(solve.skill).font(Theme.heading(16, weight: .semibold))
                        Text(solve.reason).font(Theme.body)
                        if !solve.reusesSample {
                            Text(solve.variation).font(Theme.small).foregroundStyle(Theme.quiet)
                        }
                    } else {
                        if draft.front != card.front { DiffText(label: "Front", before: card.front, after: draft.front) }
                        if draft.back != card.back { DiffText(label: "Back", before: card.back, after: draft.back) }
                        if draft.front == card.front && draft.back == card.back {
                            Text("Text unchanged\(draft.sourcePages != card.sourcePages ? "; sources become \(Format.slides(draft.sourcePages))" : "").")
                                .font(Theme.small).foregroundStyle(Theme.quiet)
                        }
                    }
                } else {
                    ForEach(Array(proposal.cards.enumerated()), id: \.offset) { index, draft in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("New card \(index + 1) · \(Format.slides(draft.sourcePages))").eyebrow()
                            Text(draft.front).font(.system(size: 14, weight: .medium))
                            Text(draft.back).font(Theme.body).foregroundStyle(Theme.quiet)
                        }
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.m))
                    }
                    Text("Accepting replaces this card with the new ones, each Unreviewed.").font(Theme.caption).foregroundStyle(Theme.quiet)
                }
            }
            if !proposal.rationale.isEmpty {
                Text(proposal.rationale).font(Theme.small).foregroundStyle(Theme.quiet)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { proposalActions }
                VStack(alignment: .leading, spacing: 8) { proposalActions }
            }
            .disabled(model.readOnly || proposal.state == .pending)
        }
        .padding(18)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.l))
        .overlay(RoundedRectangle(cornerRadius: Radius.l).strokeBorder(Theme.ai, lineWidth: 1))
    }

    @ViewBuilder private var proposalActions: some View {
        if proposal.state == .ready {
            Button(addsSolveCard ? "Add solve card" : "Accept ↩") { Task { await model.acceptProposal(approve: false) } }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(proposal.cards.contains { draft in
                    if let solve = draft.solve { return solve.sample.checkedContent == nil }
                    return false
                })
        }
        if proposal.state == .ready, proposal.cards.count == 1, proposal.cards.first?.solve == nil, card.solve == nil {
            Button("Accept and mark Good") { Task { await model.acceptProposal(approve: true) } }
                .buttonStyle(SecondaryButtonStyle())
        }
        Button("Discard") { Task { await model.discardProposal() } }
            .buttonStyle(.plain).font(Theme.body).foregroundStyle(Theme.quiet)
    }

    private var subtitle: String {
        guard let draft = proposal.cards.first, proposal.cards.count == 1 else { return "Compared with your current text" }
        if draft.front == card.front { return "Compared with your current text · front unchanged" }
        if draft.back == card.back { return "Compared with your current text · back unchanged" }
        return "Compared with your current text"
    }
}

/// Word diff against the current text: removed struck through in orange, added underlined in blue.
struct DiffText: View {
    let label: String
    let before: String
    let after: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).eyebrow()
            if survivingFraction < 0.45 {
                Text(before).strikethrough().foregroundStyle(Theme.diffRemovedText).textSelection(.enabled)
                Text(after).foregroundStyle(Theme.diffAddedText).textSelection(.enabled)
            } else { Text(attributed).textSelection(.enabled) }
        }.font(.system(size: 14)).lineSpacing(4)
    }

    private var survivingFraction: Double {
        let tokens = WordDiff.compare(before, after)
        let total = tokens.filter { $0.kind != .inserted }.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
        let surviving = tokens.filter { $0.kind == .unchanged }.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
        return total == 0 ? 0 : Double(surviving) / Double(total)
    }

    private var attributed: AttributedString {
        var result = AttributedString()
        var previousCharacter: Character?
        for token in WordDiff.compare(before, after) {
            // LCS shares whitespace between replacements; separate adjacent old/new words visually.
            if previousCharacter?.isWhitespace == false, token.text.first?.isWhitespace == false {
                result.append(AttributedString(" "))
            }
            var piece = AttributedString(token.text)
            switch token.kind {
            case .unchanged: break
            case .removed:
                piece.foregroundColor = Theme.diffRemovedText
                piece.backgroundColor = Theme.diffRemovedWash
                piece.strikethroughStyle = Text.LineStyle.single
            case .inserted:
                piece.foregroundColor = Theme.diffAddedText
                piece.backgroundColor = Theme.diffAddedWash
                piece.underlineStyle = Text.LineStyle.single
            }
            result.append(piece)
            previousCharacter = token.text.last
        }
        return result
    }
}

// MARK: - Source slides

struct ReviewSourcePane: View {
    let model: LectureWindowModel

    var body: some View {
        SidebarScrollContent {
            if let card = model.selectedCard {
                ReviewSourceSection(model: model, card: card)
                    .id(card.id)
            } else {
                Text("Select a card to see its source slides.").foregroundStyle(Theme.quiet)
            }
        }
    }
}

private struct ReviewSourceSection: View {
    @Bindable var model: LectureWindowModel
    let card: Card
    @State private var showSourcePicker = false

    var body: some View {
        let hidden = model.answerHidden
        let hiddenMessage = "Show the answer to see its source slides."
        VStack(alignment: .leading, spacing: 12) {
            if !hidden { sourceActions }
            if card.sourcePages.isEmpty {
                Text(hidden ? hiddenMessage : "No source slides linked to this card.").foregroundStyle(Theme.quiet)
            } else {
                let index = min(model.sourceIndex, card.sourcePages.count - 1)
                let page = card.sourcePages[index]
                if page > 0, page <= model.lecture.pageCount {
                    let url = model.app.store.sourceURL(moduleID: model.ref.moduleID, lectureID: model.ref.lectureID)
                    SidebarSlidePreview(sourceURL: url, page: page, isHidden: hidden, hiddenMessage: hiddenMessage,
                                        layoutRevision: model.lecture.pdfLayoutRevision, sourcePageCount: model.lecture.pageCount) {
                        model.enlargedPage = page
                    }
                    if !hidden {
                        SidebarSlideControls(page: page, enlarge: { model.enlargedPage = page },
                                             openPrepare: { model.jumpToPrepare(page: page) })
                        let note = model.noteText(for: page - 1)
                        if !note.isEmpty { Text(note).foregroundStyle(Theme.quiet) }
                    }
                } else if hidden {
                    Text(hiddenMessage).foregroundStyle(Theme.quiet)
                } else {
                    Text("This source slide is unavailable. Choose Edit source slides to update its number.").foregroundStyle(Theme.bad)
                }
                if !hidden, card.sourcePages.count > 1 {
                    let count = card.sourcePages.count
                    SidebarSourcePager(index: index, count: count,
                                       previous: { model.sourceIndex = (index - 1 + count) % count },
                                       next: { model.sourceIndex = (index + 1) % count })
                        .help("S cycles through source slides")
                }
            }
        }
    }

    private var sourceActions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button("Edit source slides") { showSourcePicker = true }
                .buttonStyle(LinkButtonStyle(color: Theme.quiet))
                .disabled(model.readOnly)
                .popover(isPresented: $showSourcePicker) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Source slides").fontWeight(.semibold)
                        TextField("e.g. 1, 2", text: Binding(get: { model.editorSources }, set: {
                            guard model.editorCardID == card.id else { return }
                            model.editorSources = $0
                            model.editorChanged()
                        }))
                            .textFieldStyle(.plain).lecternField(size: .md)
                            .accessibilityLabel("Source slide numbers")
                        Button("Done") { showSourcePicker = false }
                            .buttonStyle(PrimaryButtonStyle())
                    }
                    .padding(16).frame(width: 220)
                    .onDisappear { Task { await model.run { try await model.session.flushEdits() } } }
                }
            if let point = card.learningPointID.flatMap({ id in model.lecture.learningPoints.first { $0.id == id } }) {
                if model.canShowChat(for: point) {
                    Button { model.showChat(for: point) } label: {
                        Label("From your chat", systemImage: "bubble.left.and.text.bubble.right")
                    }
                    .buttonStyle(LinkButtonStyle(color: Theme.ai))
                    .help("Show where this explanation clicked")
                } else {
                    Text("From deleted chat").font(Theme.small).foregroundStyle(Theme.quiet)
                }
            }
        }
    }

}

private struct VerdictBar: View {
    let model: LectureWindowModel
    var wholeCard = false

    var body: some View {
        HStack(spacing: 10) {
            if wholeCard {
                Text("The verdict is for the whole card.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.quiet)
            }
            Spacer(minLength: 0)
            trailing
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    @ViewBuilder private var trailing: some View {
        if model.answerHidden {
            Button { model.revealAnswer() } label: {
                HStack(spacing: 6) {
                    Text("Show answer")
                    ShortcutKey(text: "Space")
                }
            }.buttonStyle(SecondaryButtonStyle(size: .sm)).fixedSize()
        } else { verdicts }
    }

    private var verdicts: some View {
        HStack(spacing: 6) {
            verdictButton("Good", key: "1", value: .good)
            verdictButton("Bad", key: "2", value: .bad)
        }.fixedSize()
    }

    private func verdictButton(_ title: String, key: String, value: CardVerdict) -> some View {
        let active = model.selectedCard?.verdict == value
        let color = value.v2Color
        let wash = color.opacity(0.08)
        return Button {
            Task { await model.setVerdict(value) }
        } label: {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(title).font(.system(size: 12.5, weight: active ? .semibold : .medium))
                ShortcutKey(text: key).accessibilityHidden(true)
            }
            .foregroundStyle(active ? color : Theme.quiet)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(active ? wash : .clear, in: RoundedRectangle(cornerRadius: Radius.m))
        }
        .accessibilityAddTraits(active ? .isSelected : [])
        .disabled(model.readOnly)
    }
}

private struct CardPager: View {
    let model: LectureWindowModel

    var body: some View {
        let cards = model.scopedCards
        let position = cards.firstIndex { $0.id == model.selectedCardID }.map { $0 + 1 } ?? 0
        HStack(spacing: 10) {
            step("chevron.left", label: "Previous card", delta: -1)
            Text("\(position) / \(cards.count)")
                .font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Theme.quiet)
            step("chevron.right", label: "Next card", delta: 1)
        }.buttonStyle(.plain).fixedSize()
    }

    private func step(_ icon: String, label: String, delta: Int) -> some View {
        Button { model.stepCard(delta) } label: {
            Image(systemName: icon).font(.system(size: 10, weight: .medium))
                .foregroundStyle(Theme.ink)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }
}
