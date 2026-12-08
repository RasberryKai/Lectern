import AppKit
import LecternCore
import SwiftUI

struct StudySessionView: View {
    @Bindable var session: StudySessionModel
    let isSettingsOpen: Bool
    @AppStorage(StudyReminder.preferenceKey) private var reminderEnabled = false
    @State private var reminder = StudyReminder()
    @FocusState private var focus: EditorField?
    @State private var enlargedSource: StudySource?
    @State private var caseToRemove: UUID?
    @AppStorage("v2.study.right") private var sidebarWidth = 360.0

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if reminderEligible {
                StudyReminderCueView(cue: reminder.cue)
            }
            if let entry = session.current {
                let paused = session.timerSnapshot?.isManuallyPaused == true
                GeometryReader { geometry in
                    let maxSidebarWidth = min(680, geometry.size.width - 366)
                    let displayedWidth = min(sidebarWidth, maxSidebarWidth)
                    HStack(spacing: 0) {
                        studyStage(entry)
                            .id(session.turnID)
                            .task(id: session.turnID) {
                                await session.refreshCurrentCard()
                                guard !Task.isCancelled, session.error == nil else { return }
                                await session.prepareCurrentSolveCase()
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if let pane = session.pane, maxSidebarWidth >= 300 {
                            PaneDivider(side: .right, width: displayedWidth, maximum: maxSidebarWidth, defaultWidth: 360) {
                                sidebarWidth = max(300, $0)
                            } focusChanged: { _ in
                            } collapse: {
                                closePane()
                            }
                            rightPane(pane, entry: entry)
                                .frame(width: displayedWidth)
                        }
                    }
                    .opacity(paused ? 0 : 1)
                    .accessibilityHidden(paused)
                    .allowsHitTesting(!paused)
                    .disabled(paused)
                    .overlay {
                        if paused { StudyTimerPausePanel(session: session) }
                    }
                }
            } else {
                completion
            }
        }
        .background(Theme.canvasGrid.ignoresSafeArea(edges: .top))
        .modifier(StudyReminderTint(cue: reminderEligible ? reminder.cue : .hidden))
        .navigationTitle("Study")
        .navigationSubtitle(session.scopeLabel)
        .onChange(of: timerWorkspaceObscured, initial: true) { _, obscured in
            session.setTimerWorkspaceObscured(obscured)
        }
        .onDisappear { session.setTimerWorkspaceObscured(true) }
        .onChange(of: session.chatModel?.lecture.cards, initial: true) { _, _ in
            if let lecture = session.chatModel?.lecture { session.updateChatCards(lecture) }
        }
        .onChange(of: session.canSyncChatCards) { _, ready in
            if ready { Task { await session.syncDeferredChatCards() } }
        }
        .sheet(item: $enlargedSource) { source in
            StudySourceSheet(source: source) { page in
                Task { await session.openPrepare(page: page, source: source.ref) }
            }
        }
        .alert("Remove this case?", isPresented: Binding(
            get: { caseToRemove != nil }, set: { if !$0 { caseToRemove = nil } }
        ), presenting: caseToRemove) { id in
            Button("Remove case", role: .destructive) {
                guard session.currentSolveCase?.id == id else { return }
                Task { await session.retireSolveCase() }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Study will keep the card and its review history.")
        }
        .background(StudyReminderWindow(eligible: reminderEligible, reminder: reminder))
        .background(KeyMonitor(allowsShortcutsInReadOnlyText: true) { event, editing in
            handleKey(event, editing: editing)
        })
    }

    private var reminderEligible: Bool {
        reminderEnabled && !isSettingsOpen && session.current != nil && session.editDraft == nil
            && enlargedSource == nil && caseToRemove == nil && session.timerSnapshot?.isManuallyPaused != true
    }

    private var timerWorkspaceObscured: Bool {
        isSettingsOpen || enlargedSource != nil || caseToRemove != nil
    }

    private var topBar: some View {
        let progress = session.queueProgress
        let fraction = Double(progress.completed) / Double(max(1, progress.total))
        let clockRunning = session.status == .studying && session.timerSnapshot?.isPaused == false
        return TimelineView(.animation(minimumInterval: 0.25, paused: !clockRunning)) { _ in
            let timer = session.timerSnapshot
            let paceTick = timer.flatMap { timer -> Double? in
                guard timer.isEnabled, session.status == .studying else { return nil }
                return min(1, max(0, fraction - timer.paceSeconds / Double(timer.totalSeconds)))
            }
            StudySessionHeader(
                scopeLabel: session.scopeLabel,
                backLabel: session.backLabel,
                totalCount: progress.total,
                completedCount: progress.completed,
                againCount: session.status == .studying ? session.againCount : 0,
                isStudying: session.status == .studying,
                isEditing: session.editDraft != nil,
                isPaneOpen: session.pane != nil,
                cannotEndSession: !session.isBusy && session.hasPendingGrade,
                goBack: { Task { await session.back() } },
                togglePane: {
                    if session.pane == nil { session.showSlide() }
                    else { closePane() }
                },
                endSession: { Task { await session.stop() } },
                timeControl: timer.map { _ in StudyTimerHeaderControl(session: session, isAtStart: progress.completed == 0) },
                paceTick: paceTick,
                isBehindPace: timer.map { $0.paceSeconds <= -$0.paceBandSeconds } ?? false,
                isTimerManuallyPaused: timer?.isManuallyPaused == true
            )
        }
    }

    private func studyStage(_ entry: StudyCard) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                if let error = session.error {
                    VStack(alignment: .trailing, spacing: 8) {
                        ErrorBanner(message: error, dismiss: session.hasPendingGrade || session.canSkipCurrent ? nil : { session.error = nil })
                        if session.hasPendingGrade {
                            Button("Retry saving grade") { Task { await session.retrySavingGrade() } }
                                .buttonStyle(SecondaryButtonStyle())
                                .disabled(session.isBusy)
                        } else if session.canSkipCurrent {
                            HStack(spacing: 12) {
                                if entry.card.solve != nil, session.currentSolveCase == nil {
                                    Button("Retry loading case") { Task { await session.prepareCurrentSolveCase() } }
                                        .buttonStyle(SecondaryButtonStyle())
                                }
                                Button("Remove from session") { Task { await session.skipUnavailableCard() } }
                                    .buttonStyle(LinkButtonStyle(color: Theme.quiet))
                            }
                            .disabled(session.isBusy)
                        }
                    }
                    .frame(maxWidth: 640)
                } else if let notice = session.toast {
                    toast(notice)
                }
                Group {
                    if entry.card.solve != nil { solveCard }
                    else { studyCard(entry) }
                }
                    .frame(maxWidth: 640)
                HStack(spacing: 14) {
                    shortcuts
                    toolButton("Skip", key: "S") { Task { await session.skip() } }
                        .disabled(!session.canSkip)
                        .help("Move this card back up to 15 places")
                    if session.canUndoSkip || session.canUndoDisable {
                        toolButton(session.canUndoSkip ? "Undo skip" : "Undo disable", key: "U") {
                            Task { await session.undoLast() }
                        }
                    }
                }
                .frame(maxWidth: 640)
            }
            .padding(.vertical, 28)
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity)
        }
    }

    private var solveCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let exercise = session.currentSolveCase {
                SolveExerciseView(content: exercise.content, answers: session.currentSolveAnswers,
                                  showsWorkedSolutionWhenCorrect: false,
                                  onCheck: { session.checkSolve(answers: $0) })
                .id(session.turnID)
                .disabled(session.isBusy)
                if session.revealed {
                    Rectangle().fill(Theme.border).frame(height: 1)
                    gradeActions.padding(.horizontal, 16).padding(.vertical, 12)
                }
            } else if session.error == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Finding a verified case…").font(Theme.body).foregroundStyle(Theme.quiet)
                }
                .padding(.horizontal, 26).padding(.vertical, 20)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border).allowsHitTesting(false))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Solve card")
    }

    private func studyCard(_ entry: StudyCard) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if let draft = session.editDraft {
                editor("Front", field: .front, text: draftText(\.front))
                    .onAppear { focus = .front }
                editConflict("Latest saved front", savedText: draft.conflictingFront)
            } else {
                RenderedCardText(text: entry.card.front, size: 26, emphasized: true, showsListBullets: true)
                    .accessibilityLabel("Front, \(entry.card.front)")
            }
            Divider()

            if let draft = session.editDraft {
                editor("Back", field: .back, text: draftText(\.back))
                editConflict("Latest saved back", savedText: draft.conflictingBack)
                editActions
            } else if session.revealed {
                RenderedCardText(text: entry.card.back, size: 17, emphasized: false, showsListBullets: true)
                    .accessibilityLabel("Back, \(entry.card.back)")
                TimelineView(.animation(minimumInterval: 0.25, paused: session.timerSnapshot?.isPaused != false)) { _ in
                    if let timer = session.timerSnapshot, timer.isFuseVisible, timer.isOverFuse, !timer.isPaused {
                        fuseHint("Over time. Grade it honestly and go on.")
                    }
                }
                Divider()
                gradeActions
            } else {
                answerPrompt
            }
        }
        .panel(padding: 26)
        .overlay(alignment: .top) { StudyTimerFuse(session: session) }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Flashcard")
    }

    private var answerPrompt: some View {
        TimelineView(.animation(minimumInterval: 0.25, paused: session.timerSnapshot?.isPaused != false)) { _ in
            let timer = session.timerSnapshot
            let over = timer.map { $0.isFuseVisible && $0.isOverFuse && !$0.isPaused } ?? false
            VStack(spacing: 10) {
                if over, let timer {
                    let seconds = timer.currentFuseSeconds.formatted(.number.precision(.fractionLength(0...1)))
                    fuseHint("\(seconds) s is up. Not coming? Show the answer.")
                } else {
                    Text("Answer it in your head first.").font(Theme.body).foregroundStyle(Theme.quiet)
                }
                Button(action: session.reveal) {
                    HStack(spacing: 6) {
                        Text("Show answer")
                        ShortcutKey(text: "Space").accessibilityHidden(true)
                    }
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(session.isBusy || session.editDraft != nil)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 96)
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(over ? Theme.amber : Theme.borderStrong, style: StrokeStyle(dash: [5, 4])))
        }
    }

    private func fuseHint(_ text: String) -> some View {
        HStack(spacing: 7) {
            Circle().fill(Theme.amber).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(text).font(Theme.body)
        }
        .foregroundStyle(Theme.amber)
    }

    private func draftText(_ side: WritableKeyPath<StudySessionModel.EditDraft, String>) -> Binding<String> {
        Binding(get: { session.editDraft?[keyPath: side] ?? "" }, set: { session.editDraft?[keyPath: side] = $0 })
    }

    private func editor(_ side: String, field: EditorField, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(side).eyebrow().accessibilityHidden(true)
            TextEditor(text: text)
                .font(field == .front ? .system(size: 22, weight: .semibold) : .system(size: 17))
                .scrollContentBackground(.hidden)
                .foregroundStyle(Theme.ink)
                .frame(minHeight: 90, idealHeight: 112, maxHeight: 160)
                .padding(4)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.borderStrong, style: StrokeStyle(dash: [4, 3])))
                .focused($focus, equals: field)
                .accessibilityLabel("Card \(side.lowercased())")
        }
        .disabled(session.isBusy)
    }

    private var editActions: some View {
        HStack {
            Button(session.editDraft?.hasConflict == true ? "Save my edit" : "Save card") {
                Task { await session.saveEdit() }
            }
                .buttonStyle(PrimaryButtonStyle())
                .help("Save card edit · ⇧↩")
                .disabled(session.editDraft?.canSave != true)
            Button("Cancel") { cancelEdit() }.buttonStyle(SecondaryButtonStyle())
        }
        .disabled(session.isBusy)
    }

    @ViewBuilder private func editConflict(_ label: String, savedText: String?) -> some View {
        if let savedText {
            VStack(alignment: .leading, spacing: 5) {
                Text(label).eyebrow()
                RenderedCardText(text: savedText, size: 15, emphasized: false, showsListBullets: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var gradeActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                gradeButton("Got it", rating: .good, key: "1", color: Theme.accent)
                gradeButton("Missed", rating: .again, key: "2", color: Theme.bad)
                Spacer(minLength: 6)
                cardTools
            }
            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        gradeButton("Got it", rating: .good, key: "1", color: Theme.accent)
                        gradeButton("Missed", rating: .again, key: "2", color: Theme.bad)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        gradeButton("Got it", rating: .good, key: "1", color: Theme.accent)
                        gradeButton("Missed", rating: .again, key: "2", color: Theme.bad)
                    }
                }
                cardTools
            }
        }
        .disabled(session.isBusy || session.editDraft != nil || session.hasPendingGrade)
    }

    private var cardTools: some View {
        HStack(spacing: 10) {
            if let exercise = session.currentSolveCase {
                if session.current?.card.solve?.draft.reusesSample != true {
                    Button("Remove case") { caseToRemove = exercise.id }
                        .buttonStyle(.plain).font(Theme.small).foregroundStyle(Theme.quiet)
                }
            } else {
                toolButton("Edit", key: "E", action: session.beginEdit)
            }
            toolButton("Disable", key: "D") { Task { await session.disable() } }
        }
        .fixedSize()
    }

    private func gradeButton(_ title: String, rating: StudyRating, key: String, color: Color) -> some View {
        let interval = session.intervalLabel(rating)
        return Button {
            Task { await session.grade(rating) }
        } label: {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(title).font(Theme.body.weight(.semibold))
                if !interval.isEmpty { Text(interval).font(Theme.caption).foregroundStyle(Theme.quiet) }
                ShortcutKey(text: key).accessibilityHidden(true)
            }
            .fixedSize()
            .padding(.vertical, 4)
        }
        .buttonStyle(SecondaryButtonStyle())
        .accessibilityLabel(interval.isEmpty ? title : "\(title), \(interval)")
    }

    private func toolButton(_ title: String, key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title).font(Theme.small)
                ShortcutKey(text: key).accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.quiet)
    }

    private var shortcuts: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                recallHints
                navigationHints
            }.fixedSize()
            VStack(spacing: 5) { recallHints; navigationHints }
        }
        .font(Theme.caption)
        .foregroundStyle(Theme.faint)
        .accessibilityHidden(true)
    }

    private var recallHints: some View {
        Text(session.current?.card.solve == nil ? "Space show · 1 Got it · 2 Missed · G Prepare"
             : session.revealed ? "1 Got it · 2 Missed · G Prepare" : "↩ to check")
    }

    private var navigationHints: some View {
        let timeHint = session.timerSnapshot == nil ? "" : "T time · "
        return Text("\(session.current?.card.solve == nil ? "E edit · " : "")D disable · \(timeHint)Esc end")
    }

    private func toast(_ message: String) -> some View {
        Text(message).font(Theme.small)
            .accessibilityAddTraits(.updatesFrequently)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Theme.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.border))
    }

    private var completion: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if session.status == .done { completionMark }
                Text(completionTitle).font(Theme.heading(42)).tracking(-1.5)
                    .accessibilityAddTraits(.isHeader)
                Text(completionDetail).font(.system(size: 15)).foregroundStyle(Theme.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                if session.status != .empty, session.deferredSolveCount > 0 {
                    Text(deferredSolveDetail).font(Theme.body).foregroundStyle(Theme.quiet)
                }
                if session.continuationDueCount == 0, let next = session.nextDue, session.status != .limited {
                    Text("Next card due \(next.formatted(.relative(presentation: .numeric))).")
                        .font(Theme.body).foregroundStyle(Theme.quiet)
                }
                if let error = session.error { ErrorBanner(message: error) { session.error = nil } }
                if let notice = session.toast {
                    Text(notice).font(Theme.small).foregroundStyle(Theme.quiet)
                }
                completionActions
                if session.status == .done || session.status == .empty {
                    let cram = session.cramCount
                    if cram > 0 {
                        Divider()
                        HStack {
                            Button("Learn \(min(20, cram)) more new cards") {
                                var nextOptions = session.options
                                nextOptions.stop = .complete
                                Task {
                                    await session.app.startStudy(scope: session.scope, options: nextOptions,
                                                                  extraNewPerModule: session.nextCramAllowance,
                                                                  limitNewInSession: 20)
                                }
                            }
                            .buttonStyle(LinkButtonStyle())
                            Text("· \(session.unseenCount) new left").font(Theme.small).foregroundStyle(Theme.quiet)
                        }
                    }
                }
            }
            .panel(padding: 36)
            .frame(maxWidth: 580)
            .padding(32)
            .frame(maxWidth: .infinity, minHeight: 408)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var completionMark: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(Theme.onAccent)
            .frame(width: 40, height: 40)
            .background(Theme.accent, in: Circle())
            .accessibilityHidden(true)
    }

    private var completionTitle: String {
        switch session.status {
        case .studying: return "Study"
        case .empty:
            if session.continuationDueCount > 0 || session.readySolveCount > 0 { return "Cards ready to review" }
            if session.deferredSolveCount > 0 { return "Waiting for fresh cases" }
            if session.approvedCount == 0 { return "Ready when you are" }
            return "Nothing due"
        case .done:
            if let timer = session.timerSnapshot, timer.isEnabled {
                return "\(Format.count(session.distinctGradeCount, "card")) in \(durationLabel(timer.elapsedSeconds))."
            }
            return session.continuationDueCount > 0 || session.readySolveCount > 0 || session.deferredSolveCount > 0
                ? "Session complete" : "Done for today"
        case .ended: return "Session ended"
        case .limited:
            return switch session.options.stop {
            case .minutes(let minutes): "\(Format.count(minutes, "minute")), done"
            case .cards(let count): "\(Format.count(count, "card")), done"
            case .complete: "Session paused"
            }
        }
    }

    private var completionDetail: String {
        switch session.status {
        case .studying: return ""
        case .empty:
            if session.continuationDueCount > 0 { return "\(Format.count(session.continuationDueCount, "card")) due now." }
            if session.readySolveCount > 0 { return "\(Format.count(session.readySolveCount, "solve card")) ready." }
            if session.deferredSolveCount > 0 { return deferredSolveDetail }
            if session.approvedCount == 0 { return "Approve cards in Review first." }
            if session.nextDue == nil && session.unseenCount > 0 { return "You’ve reached your new-card limit for today." }
            return "Your scheduled cards are up to date."
        case .done:
            if let timer = session.timerSnapshot, timer.isEnabled {
                let difference = timer.remainingSeconds
                let total = Format.count(timer.totalSeconds / 60, "min", "min")
                let result = abs(difference) < 1 ? "On your \(total) plan."
                    : "\(durationLabel(abs(difference))) \(difference > 0 ? "under" : "over") your \(total)."
                return "\(result) \(session.missCount) missed."
            }
            return "\(Format.count(session.distinctGradeCount, "card")) in \(elapsedLabel). \(session.missCount) missed."
        case .ended:
            return "\(Format.count(session.distinctGradeCount, "card")) in \(elapsedLabel). \(session.missCount) missed."
        case .limited:
            return "\(Format.count(session.gradeCount, "grade")) in \(elapsedLabel). \(session.missCount) missed. \(Format.count(session.dueRemaining, "due card")) left for today."
        }
    }

    private var deferredSolveDetail: String {
        let count = session.deferredSolveCount
        return count == 1 ? "One solve card needs a fresh case." : "\(count) solve cards need fresh cases."
    }

    private var elapsedLabel: String {
        let seconds = session.elapsedSeconds
        if seconds < 60 { return Format.count(seconds, "second") }
        return Format.count(seconds / 60, "minute")
    }

    private func durationLabel(_ seconds: Double) -> String {
        if seconds < 60 { return Format.count(Int(seconds.rounded()), "second") }
        return Format.count(Int((seconds / 60).rounded()), "min", "min")
    }

    private var completionActions: some View {
        HStack(spacing: 8) {
            if (session.status == .limited || session.status == .ended), session.canKeepGoing {
                Button("Keep going") { session.keepGoing() }.buttonStyle(PrimaryButtonStyle())
            }
            if (session.status == .done || session.status == .empty), session.continuationDueCount > 0 {
                Button("Study \(session.continuationDueCount) due") {
                    Task {
                        await session.app.startStudy(scope: session.scope, options: session.options, limitNewInSession: 0)
                    }
                }.buttonStyle(PrimaryButtonStyle())
            } else if session.status == .done || session.status == .empty, session.readySolveCount > 0 {
                Button("Study ready solve cards") {
                    Task {
                        await session.app.startStudy(scope: session.scope, options: session.solveContinuationOptions,
                                                     includeFuture: session.includeFuture, extraNewPerModule: session.extraNewPerModule)
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
            } else if session.status == .done, let next = session.nextModule {
                Button("Next · \(next.module.name) · \(next.count)") {
                    Task { await session.app.startStudy(scope: .module(next.module.id)) }
                }
                .buttonStyle(PrimaryButtonStyle())
            }
            Button("Back to \(session.backLabel)") { Task { await session.back() } }
                .buttonStyle(SecondaryButtonStyle())
            if session.canUndoSkip || session.canUndoDisable {
                toolButton(session.canUndoSkip ? "Undo skip" : "Undo", key: "U") { Task { await session.undoLast() } }
            }
        }
        .disabled(session.isBusy)
    }

    private func rightPane(_ pane: StudySessionModel.Pane, entry: StudyCard) -> some View {
        let chat = session.chatModel
        return WorkspaceSidebar(chatImageHandler: pane == .ask ? chatImageHandler(for: chat) : nil) {
            SidebarHeader {
                CardSidebarTabs(selection: pane, includesVariations: entry.card.solve != nil || pane == .variations,
                                askEnabled: session.canShowAsk, select: selectPane)
                    .disabled(session.editDraft != nil || session.isBusy)
            } tools: {
                if pane == .ask, let chat { ChatHistoryControls(model: chat) }
                }
        } content: {
            switch pane {
            case .ask: askPane(entry, model: chat)
            case .slide: sourcePane(entry)
            case .variations: variationsPane(entry)
            }
        }
    }

    private func selectPane(_ pane: StudySessionModel.Pane) {
        switch pane {
        case .ask: openAsk()
        case .slide: session.showSlide(); clearAskFocus()
        case .variations: session.showVariations(); clearAskFocus()
        }
    }

    private func chatImageHandler(for model: LectureWindowModel?) -> (([ChatImageInput]) -> Bool)? {
        guard let model, model.canAttachChatImages, !session.isBusy else { return nil }
        return { images in
            guard !images.isEmpty else { return false }
            Task {
                if await model.importChatImages(images), session.pane == .ask { focus = .ask }
            }
            return true
        }
    }

    private func askPane(_ entry: StudyCard, model: LectureWindowModel?) -> some View {
        VStack(spacing: 0) {
            if let model {
                if let error = session.chatError { ErrorBanner(message: error).padding(10) }
                AskPanel(model: model, page: model.focusedPage ?? 0, cardID: model.selectedCardID, focus: $focus)
                    .onChange(of: model.enlargedPage) { _, page in
                        if let page {
                            if session.editDraft == nil {
                                enlargedSource = studySource(model.ref, lecture: model.lecture, page: page)
                            }
                            model.enlargedPage = nil
                        }
                    }
                    .disabled(session.isBusy)
            } else if let error = session.chatError {
                ErrorBanner(message: error).padding(14)
                    .frame(maxHeight: .infinity, alignment: .top)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: session.turnID) { await session.loadAsk(for: entry) }
    }

    private func sourcePane(_ entry: StudyCard) -> some View {
        SidebarScrollContent {
            VStack(alignment: .leading, spacing: 12) {
                if let page = session.sourcePage {
                    let source = studySource(entry, page: page)
                    let message = entry.card.solve == nil ? "Show the answer to see its source slides."
                        : "Check your answer to see its source slides."
                    SidebarSlidePreview(sourceURL: source.url, page: page, isHidden: !session.revealed, hiddenMessage: message,
                                        layoutRevision: source.layoutRevision, sourcePageCount: source.pageCount) {
                        enlarge(entry, page: page)
                    }
                    if session.revealed {
                        SidebarSlideControls(page: page, enlarge: { enlarge(entry, page: page) }, openPrepare: {
                            Task { await session.openPrepare(page: page) }
                        }, canOpenPrepare: session.editDraft == nil && !session.isBusy)
                        if let note = source.note, !note.isEmpty {
                            Text(note).foregroundStyle(Theme.quiet).textSelection(.enabled)
                        }
                        if entry.card.sourcePages.count > 1 {
                            SidebarSourcePager(index: session.sourceIndex, count: entry.card.sourcePages.count,
                                               previous: session.previousSource) { session.showSlide(cycle: true) }
                        }
                    }
                } else {
                    Text("No source slides linked to this card.").foregroundStyle(Theme.quiet)
                }
            }
        }
    }

    private func variationsPane(_ entry: StudyCard) -> some View {
        SidebarScrollContent {
            if let solve = entry.card.solve, session.revealed {
                let seen = session.currentSolveCase.map { entry.seenSolveCaseIDs.union([$0.id]) } ?? entry.seenSolveCaseIDs
                SolveVariationsList(solve: solve, seen: seen)
            } else {
                Text(entry.card.solve == nil ? "This card has no variations." : "Check your answer to see its variations.")
                    .foregroundStyle(Theme.quiet)
            }
        }
    }

    private func studySource(_ entry: StudyCard, page: Int) -> StudySource {
        let lecture = session.app.studyCatalog.decks.first { $0.module.id == entry.moduleID }?
            .lectures.first { $0.id == entry.lectureID }
        let ref = LectureRef(moduleID: entry.moduleID, lectureID: entry.lectureID)
        return studySource(ref, lecture: lecture, page: page)
    }

    private func studySource(_ ref: LectureRef, lecture: Lecture?, page: Int) -> StudySource {
        let note = lecture?.slides.first { $0.pageIndex == page - 1 }?.note
        let url = session.app.store.sourceURL(moduleID: ref.moduleID, lectureID: ref.lectureID)
        return StudySource(ref: ref, url: url, page: page, note: note,
                           layoutRevision: lecture?.pdfLayoutRevision, pageCount: lecture?.pageCount)
    }

    private func enlarge(_ entry: StudyCard, page: Int) {
        guard session.revealed, session.editDraft == nil else { return }
        enlargedSource = studySource(entry, page: page)
    }

    private func openAsk() {
        session.showAsk()
        if session.pane == .ask, session.chatModel != nil { focus = .ask }
    }

    private func closePane() {
        session.closePane()
        clearAskFocus()
    }

    private func clearAskFocus() {
        if focus == .ask {
            focus = nil
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }

    private func cancelEdit() {
        session.editDraft = nil
        session.error = nil
        focus = nil
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    private func handleKey(_ event: NSEvent, editing: Bool) -> Bool {
        guard !session.app.showSettings else { return false }
        let mods = Key.modifiers(event)
        let letter = Key.letter(event)
        if let timer = session.timerSnapshot, session.status == .studying {
            if timer.isPopoverPresented {
                if mods.isEmpty, !event.isARepeat, letter == "t" || event.keyCode == Key.escape {
                    session.setTimerPopoverPresented(false)
                    return true
                }
                return false
            }
            if mods.isEmpty, letter == "t", !session.isBusy, session.editDraft == nil,
               !editing || timer.isManuallyPaused {
                if !event.isARepeat {
                    if timer.isManuallyPaused { session.resumeTimer() }
                    else { session.setTimerPopoverPresented(true) }
                }
                return true
            }
            if timer.isManuallyPaused {
                guard mods.isEmpty, event.keyCode == Key.escape else { return false }
                Task { await session.stop() }
                return true
            }
        }
        if event.keyCode == Key.escape, mods.isEmpty, SolveOrderingDragCancellation.cancel(in: event.window) {
            return true
        }
        if event.isARepeat, event.keyCode == Key.space || ["1", "2", "d", "s", "u"].contains(letter), !editing {
            return true
        }
        if session.editDraft != nil {
            if mods.isEmpty, event.keyCode == Key.escape, !session.isBusy { cancelEdit(); return true }
            if mods == .shift, Key.isReturn(event),
               (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true {
                if !event.isARepeat { Task { await session.saveEdit() } }
                return true
            }
            return false
        }
        if session.current != nil, !session.isBusy {
            if mods == [.command, .shift], letter == "a" {
                if session.pane == .ask { closePane() } else { openAsk() }
                return true
            }
            if mods == [.command, .shift], letter == "s" {
                if session.pane == .slide { closePane() } else { session.showSlide(); focus = nil }
                return true
            }
            if mods == [.command, .option], letter == "b" {
                if session.pane != nil { closePane() } else { session.showSlide() }
                return true
            }
            if mods == .command, letter == "n", session.pane == .ask, let model = session.chatModel {
                Task { await model.newChat() }
                return true
            }
        }
        guard mods.isEmpty, !editing else { return false }
        if event.keyCode == Key.escape {
            if session.status == .studying { Task { await session.stop() } }
            else { Task { await session.back() } }
            return true
        }
        if letter == "u", session.canUndo { Task { await session.undoLast() }; return true }
        guard let entry = session.current, !session.isBusy else { return false }
        if entry.card.solve != nil, !session.revealed, ["1", "2"].contains(letter) { return false }
        if event.keyCode == Key.space {
            guard entry.card.solve == nil else { return false }
            if !session.revealed { session.reveal() }
            else if let page = session.sourcePage { enlarge(entry, page: page) }
            return true
        }
        switch letter {
        case "1": Task { await session.grade(.good) }; return true
        case "2": Task { await session.grade(.again) }; return true
        case "s":
            guard session.canSkip else { return false }
            Task { await session.skip() }
            return true
        case "g":
            if session.revealed, let page = session.sourcePage { Task { await session.openPrepare(page: page) } }
            return true
        case "e":
            guard entry.card.solve == nil else { return false }
            session.beginEdit()
            return true
        case "d": Task { await session.disable() }; return true
        default: return false
        }
    }
}

private nonisolated struct StudySource: Identifiable {
    let ref: LectureRef
    let url: URL
    let page: Int
    let note: String?
    let layoutRevision: UUID?
    let pageCount: Int?
    var id: String { "\(url.path)#\(page)" }
}

private struct StudySourceSheet: View {
    let source: StudySource
    let openPrepare: (Int) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        LecturePreviewSheet(title: "Slide \(source.page)") {
            Button("Open in Prepare") {
                dismiss()
                openPrepare(source.page)
            }
            .buttonStyle(SecondaryButtonStyle())
            Button("Close slide") { dismiss() }
                .keyboardShortcut(.space, modifiers: [])
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                ZoomableSlideView(sourceURL: source.url, pageIndex: source.page - 1,
                                  layoutRevision: source.layoutRevision, sourcePageCount: source.pageCount)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let note = source.note, !note.isEmpty {
                    Text(note).font(Theme.body).foregroundStyle(Theme.quiet).textSelection(.enabled)
                }
            }
        }
    }
}
