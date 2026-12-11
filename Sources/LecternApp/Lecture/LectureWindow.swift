import Accessibility
import AppKit
import LecternCore
import SwiftUI

/// In-window lecture destination; the library root guards window close.
struct LectureWindow: View {
    @Environment(AppModel.self) private var app
    let ref: LectureRef
    @State private var model: LectureWindowModel?
    @State private var loadError: String?

    var body: some View {
        Group {
            if let model {
                LectureWorkspace(model: model)
            } else if let loadError {
                VStack(alignment: .leading, spacing: 10) {
                    Text("This lecture can't be opened").font(Theme.heading(24))
                    Text(loadError).font(Theme.body).foregroundStyle(Theme.quiet).textSelection(.enabled)
                }
                .padding(40)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.canvasGrid)
        .foregroundStyle(Theme.ink)
        .task { await load() }
    }

    private func load() async {
        // Sessions must open after library bootstrap finishes.
        while app.phase == .loading {
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if case .failed(let message) = app.phase { loadError = message; return }
        do {
            let lecture = try await app.store.loadLecture(moduleID: ref.moduleID, lectureID: ref.lectureID)
            guard !Task.isCancelled, app.activeLecture == ref else { return }
            let session = LectureSession(lecture: lecture, store: app.store, runner: app.runner)
            session.startObserving()
            let windowModel = LectureWindowModel(ref: ref, session: session, app: app)
            if let mode = app.requestedModes.removeValue(forKey: ref.lectureID) { windowModel.setMode(mode) }
            if let page = app.requestedSourcePages.removeValue(forKey: ref.lectureID),
               page > 0, page <= lecture.pageCount { windowModel.focus(page - 1) }
            if let cardID = app.requestedSourceCards.removeValue(forKey: ref.lectureID) {
                windowModel.showReviewCard(cardID)
            }
            app.register(windowModel)
            model = windowModel
            if !windowModel.readOnly { Task { await session.endIdleChatDiscussions(backend: app.settings.backend, model: app.settings.selectedModel) } }
        } catch {
            loadError = error.localizedDescription
        }
    }
}

nonisolated enum EditorField: Hashable {
    case note, front, back, sources, ask, title
}

struct LectureWorkspace: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: LectureWindowModel
    @FocusState private var focus: EditorField?
    @State private var workspaceWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            LectureTopBar(model: model, focus: $focus)
            if model.readOnly && !model.isClosing { ReadOnlyBanner() }
            if let message = model.errorMessage ?? (model.session.lastError != model.dismissedSessionError ? model.session.lastError : nil) {
                ErrorBanner(message: message, copyTrace: copyTraceAction(for: message)) {
                    model.errorMessage = nil
                    model.dismissedSessionError = model.session.lastError
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
            }
            if let failure = model.reviewFailure {
                HStack {
                    ErrorBanner(message: failure.message) { model.dismissReviewFailure() }
                    if failure.conflictsWithSavedEdit {
                        Button("Use saved card") { model.useSavedReviewCard() }
                            .buttonStyle(SecondaryButtonStyle()).disabled(model.readOnly)
                    } else {
                        Button("Retry verdict") { Task { await model.retryReviewVerdict() } }
                            .buttonStyle(SecondaryButtonStyle()).disabled(model.readOnly)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
            }
            Group {
                switch model.mode {
                case .prepare: PrepareView(model: model, focus: $focus)
                case .coverage: CoverageView(model: model)
                case .review:
                    ZStack {
                        ReviewView(model: model, focus: $focus)
                            .disabled(generationOverlayVisible)
                            .accessibilityHidden(generationOverlayVisible)
                        if let job = model.runningGenerate {
                            GenerationOverlay(model: model, job: job)
                                .transition(reduceMotion ? AnyTransition.opacity
                                            : .asymmetric(insertion: .opacity, removal: .opacity.combined(with: .scale(scale: 1.03))))
                                .zIndex(1)
                        }
                    }
                    .animation(.easeInOut(duration: reduceMotion ? 0.15 : 0.4), value: model.runningGenerate?.id)
                }
            }
            .id(model.lecture.pdfParts?.map(\.id))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            JobBar(model: model)
        }
        .background(Theme.canvasGrid)
        .navigationTitle(model.lecture.name)
        .navigationSubtitle(model.moduleName)
        .sheet(item: Binding(get: { model.enlargedPage.map(EnlargedPage.init) }, set: { model.enlargedPage = $0?.page })) { item in
            EnlargedSlideSheet(model: model, page: item.page)
        }
        .background(KeyMonitor { event, editing in handleKey(event, editing: editing) })
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { workspaceWidth = $0 }
        .onChange(of: model.session.lecture) { _, _ in model.syncEditor() }
        .onChange(of: model.selectedCardID) { _, selected in
            if model.mode == .review, let selected, let number = model.cardNumbers[selected] {
                AccessibilityNotification.Announcement("Card \(number)").post()
            }
        }
        .onChange(of: model.reviewFailure?.message) { _, message in
            if let message { AccessibilityNotification.Announcement(message).post() }
        }
        .onChange(of: model.runningGenerate?.id) { old, new in
            if let old, new == nil { model.revealGenerated(old) }
        }
        .onChange(of: generationOverlayVisible) { _, visible in
            // Nothing behind the overlay keeps focus, so Return can't send from a hidden composer.
            guard visible else { return }
            focus = nil
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
        .onChange(of: app.requestedModes[model.ref.lectureID]) { _, mode in
            guard let mode else { return }
            app.requestedModes.removeValue(forKey: model.ref.lectureID)
            model.setMode(mode)
        }
        .onChange(of: focus) { old, _ in
            if old == .note { model.flushNote() }
            if old == .front || old == .back || old == .sources { Task { await model.run { try await model.session.flushEdits() } } }
        }
    }

    // MARK: Keyboard

    private func copyTraceAction(for message: String) -> (() -> Void)? {
        guard let job = model.chatEditErrorJob else { return nil }
        return {
            Task {
                let report = await model.app.store.chatEditDiagnosticReport(
                    moduleID: model.ref.moduleID, lectureID: model.ref.lectureID, job: job, errorMessage: message
                )
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(report, forType: .string)
            }
        }
    }

    private var generationOverlayVisible: Bool { model.mode == .review && model.runningGenerate != nil }

    private func handleKey(_ event: NSEvent, editing: Bool) -> Bool {
        guard !app.showSettings else { return false }
        let modifiers = Key.modifiers(event)
        let letter = Key.letter(event)
        if event.keyCode == Key.escape, modifiers.isEmpty, SolveOrderingDragCancellation.cancel(in: event.window) {
            return true
        }
        if model.generationPreviewID != nil, event.keyCode == Key.escape, modifiers.isEmpty {
            model.generationPreviewID = nil
            return true
        }
        if model.showsGeneratePane, !model.isPickingGenerationSources, model.showsRightPane(at: workspaceWidth),
           Key.isReturn(event), [.shift, .command].contains(modifiers),
           (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true {
            if !event.isARepeat { Task { await model.submitGeneration() } }
            return true
        }
        let askActivityVisible = model.isAskVisible && model.showsRightPane(at: workspaceWidth) && !generationOverlayVisible
        if askActivityVisible, model.chatAttachmentPreview != nil { return false }
        if askActivityVisible, !editing || ChatComposerTextView.owns(NSApp.keyWindow?.firstResponder),
           model.handleWaitTowerKey(event) { return true }
        if modifiers == .command, letter == "n" {
            // Coverage has no chat pane to show the new chat in.
            guard !generationOverlayVisible, model.mode != .coverage else { return true }
            Task { await model.newChat() }
            return true
        }
        if modifiers == [.command, .shift], letter == "a" {
            // The chat sits behind the generation overlay; don't focus it there.
            guard !generationOverlayVisible, model.mode != .coverage else { return true }
            toggleChat()
            return true
        }
        if modifiers == [.command, .shift], letter == "s", model.mode == .review {
            guard !generationOverlayVisible else { return true }
            if model.rightPaneVisible && model.reviewShowsSources {
                model.rightPaneVisible = false
            } else {
                showReviewSources()
            }
            return true
        }
        // Native focus is authoritative: SwiftUI's FocusState can lag while
        // the mention menu changes. The composer owns its Return and Escape.
        if ChatComposerTextView.owns(NSApp.keyWindow?.firstResponder), Key.isReturn(event) || event.keyCode == Key.escape {
            return false
        }
        if !editing, askActivityVisible,
           model.handleAskFlashcardKey(event) { return true }
        if model.titleDraft != nil && editing { return false }
        if model.panes.focusedDivider != nil && (event.keyCode == Key.left || event.keyCode == Key.right) { return false }
        if modifiers == [.command, .option], letter == "b" {
            guard !generationOverlayVisible, model.mode != .coverage else { return true }
            model.toggleRightPane()
            if !model.isAskVisible { clearAskFocus() }
            return true
        }

        // Window-wide command shortcuts work even while typing.
        if modifiers == .command {
            switch letter {
            case "1": model.setMode(.prepare); return true
            case "2": model.setMode(.coverage); return true
            case "3": model.setMode(.review); return true
            case "g":
                return model.openGenerationComposer()
            case "j":
                guard model.mode == .prepare else { return false }
                model.notesVisible.toggle()
                if !model.notesVisible, focus == .note { focus = nil }
                return true
            case "b":
                guard model.mode == .prepare else { return false }
                model.thumbnailsVisible.toggle(); return true
            default: break
            }
        }
        if event.keyCode == Key.escape, editing {
            if focus == .ask { return false }
            focus = nil
            NSApp.keyWindow?.makeFirstResponder(nil)
            return true
        }
        // Card shortcuts would act on cards hidden behind the generation overlay.
        if generationOverlayVisible { return false }
        guard !editing else { return false }
        // Coverage is view-only: no card or slide shortcuts, and arrows scroll the map.
        if model.mode == .coverage { return false }
        if modifiers.isEmpty, letter == "a" {
            model.showAsk()
            focus = .ask
            return true
        }
        return model.mode == .prepare ? handlePrepareKey(event, modifiers: modifiers) : handleReviewKey(event, modifiers: modifiers, letter: letter)
    }

    private func toggleChat() {
        if model.isAskVisible {
            model.rightPaneVisible = false
            clearAskFocus()
        } else {
            model.showAsk()
            focus = .ask
        }
    }

    private func showReviewSources() {
        clearAskFocus()
        model.reviewSidebarTab = .slide
        model.rightPaneVisible = true
    }

    private func clearAskFocus() {
        if focus == .ask || ChatComposerTextView.owns(NSApp.keyWindow?.firstResponder) {
            focus = nil
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }

    private func handlePrepareKey(_ event: NSEvent, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard modifiers.isSubset(of: [.shift]) else { return false }
        switch event.keyCode {
        case Key.left, Key.up: model.moveFocus(-1); return true
        case Key.right, Key.down: model.moveFocus(1); return true
        case Key.space:
            if let page = model.focusedPageIndex { Task { await model.toggleSelection(page) } }
            return true
        case Key.escape: return false
        default:
            // Typing on a focused slide opens its note and keeps the first character.
            guard let text = Key.printable(event), model.appendToNote(text) else { return false }
            focus = .note
            return true
        }
    }

    private func handleReviewKey(_ event: NSEvent, modifiers: NSEvent.ModifierFlags, letter: String) -> Bool {
        if Key.isReturn(event) {
            guard !model.answerHidden, model.selectedCard?.proposal?.state == .ready else { return false }
            let hasSolveDraft = model.selectedCard?.proposal?.cards.contains { $0.solve != nil } == true
            guard modifiers != .shift || !hasSolveDraft else { return false }
            Task { await model.acceptProposal(approve: modifiers == .shift) }
            return true
        }
        guard modifiers.isEmpty else { return false }
        switch event.keyCode {
        case Key.left, Key.up: model.stepCard(-1); return true
        case Key.right, Key.down: model.stepCard(1); return true
        case Key.space:
            if model.answerHidden { model.revealAnswer(); return true }
            guard model.selectedCard?.solve == nil else { return false }
            guard let card = model.selectedCard, !card.sourcePages.isEmpty else { return false }
            let pages = card.sourcePages
            model.enlargedPage = pages[min(model.sourceIndex, pages.count - 1)]
            return true
        default: break
        }
        // In Test, a verdict only counts after the answer was shown.
        if model.answerHidden, ["1", "2", "x", "s", "g"].contains(letter) {
            return model.selectedCard?.solve == nil || (letter != "1" && letter != "2")
        }
        switch letter {
        case "t": model.setTestMode(!model.testMode); return true
        case "1": Task { await model.setVerdict(.good) }; return true
        case "2": Task { await model.setVerdict(.bad) }; return true
        case "x": Task { await model.discardProposal() }; return true
        case "u": Task { await model.undo() }; return true
        case "j": model.stepCard(-1); return true
        case "k": model.stepCard(1); return true
        case "s":
            guard let card = model.selectedCard else { return false }
            if model.rightPaneVisible && model.reviewShowsSources, !card.sourcePages.isEmpty {
                model.sourceIndex = (model.sourceIndex + 1) % card.sourcePages.count
            }
            showReviewSources()
            return true
        case "g":
            guard let card = model.selectedCard, !card.sourcePages.isEmpty else { return false }
            model.jumpToPrepare(page: card.sourcePages[min(model.sourceIndex, card.sourcePages.count - 1)])
            return true
        case "e":
            focus = .front
            return true
        default: return false
        }
    }
}

private nonisolated struct EnlargedPage: Identifiable { let page: Int; var id: Int { page } }

private struct EnlargedSlideSheet: View {
    let model: LectureWindowModel
    let page: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        LecturePreviewSheet(title: "Slide \(page)") {
            Button("Open in Prepare") {
                dismiss()
                model.jumpToPrepare(page: page)
            }
            .buttonStyle(SecondaryButtonStyle())
            Button("Close slide") { dismiss() }
                .keyboardShortcut(.space, modifiers: [])
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                ZoomableSlideView(sourceURL: model.app.store.sourceURL(moduleID: model.ref.moduleID, lectureID: model.ref.lectureID),
                                  pageIndex: page - 1, layoutRevision: model.lecture.pdfLayoutRevision,
                                  sourcePageCount: model.lecture.pageCount)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                let note = model.noteText(for: page - 1)
                if !note.isEmpty { Text("Note: \(note)").font(Theme.body).foregroundStyle(Theme.quiet) }
            }
        }
    }
}

struct LecturePreviewSheet<Actions: View, Content: View>: View {
    let title: String
    @ViewBuilder let actions: Actions
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let screen = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(title).font(Theme.heading(20))
                Spacer()
                actions
                Button("Close") { dismiss() }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.cancelAction)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(24)
        .frame(width: (screen?.width ?? 1200) * 0.75, height: (screen?.height ?? 850) * 0.75)
        .background(Theme.surface)
    }
}

// MARK: - Top bar

struct LectureTopBar: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: LectureWindowModel
    var focus: FocusState<EditorField?>.Binding

    var body: some View {
        HStack(spacing: 16) {
            HStack(spacing: 10) {
                WorkspaceBackButton(label: app.studySession == nil ? "Back" : "Back to study") {
                    Task {
                        await app.returnToLibrary(destination: app.studySession == nil ? .module(model.ref.moduleID) : nil)
                    }
                }
                .disabled(app.leavingLecture)
                presentationTitle
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            SegmentedControl(options: [(LectureMode.prepare, "Prepare"), (.coverage, "Coverage"), (.review, "Review")],
                             selection: Binding(get: { model.mode }, set: { model.setMode($0) }))
                .help("⌘1 Prepare · ⌘2 Coverage · ⌘3 Review")
                .disabled(model.lecture.pageCount == 0)
            HStack(spacing: 10) {
                switch model.mode {
                case .prepare: prepareTrailing
                case .coverage: coverageTrailing
                case .review: reviewTrailing
                }
                if model.mode != .coverage { paneToggles }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .frame(height: 56)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    /// Same icon buttons as the Study header: one per side pane.
    private var paneToggles: some View {
        let leftVisible = model.mode == .prepare ? model.thumbnailsVisible : model.panes.reviewLeftVisible
        let leftName = model.mode == .prepare ? "slides" : "card list"
        return HStack(spacing: 6) {
            Button {
                if model.mode == .prepare { model.thumbnailsVisible.toggle() } else { model.panes.reviewLeftVisible.toggle() }
            } label: {
                Image(systemName: "sidebar.left").frame(width: 14, height: 16)
            }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityLabel(leftVisible ? "Hide \(leftName)" : "Show \(leftName)")
            .help(model.mode == .prepare ? "Toggle slides · ⌘B" : "Toggle card list")
            Button {
                model.toggleRightPane()
                if !model.isAskVisible, focus.wrappedValue == .ask { focus.wrappedValue = nil }
            } label: {
                Image(systemName: "sidebar.right").frame(width: 14, height: 16)
            }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityLabel(model.hasVisibleRightPane ? "Hide right pane" : "Show right pane")
            .help("Toggle right pane · ⌘⌥B")
        }
    }

    @ViewBuilder private var presentationTitle: some View {
        if model.titleDraft != nil {
            TextField("Presentation name", text: Binding(
                get: { model.titleDraft ?? model.lecture.name },
                set: { model.titleDraft = $0 }
            ))
            .font(Theme.heading(20))
            .textFieldStyle(.plain)
            .focused(focus, equals: .title)
            .frame(minWidth: 100, idealWidth: 220, maxWidth: 300)
            .disabled(model.isSavingTitle)
            .task {
                await Task.yield()
                focus.wrappedValue = .title
            }
            .onSubmit { saveTitle() }
            .onExitCommand { model.titleDraft = nil; focus.wrappedValue = nil }
            .onChange(of: focus.wrappedValue) { old, current in
                if old == .title, current != .title, model.titleDraft != nil { saveTitle() }
            }
        } else {
            let slotNumber = app.progress(model.ref.moduleID)?.slots.first { $0.lectureID == model.ref.lectureID }?.id.index
            Button { beginRename() } label: {
                Text(Format.lectureName(model.lecture.name, slotNumber: slotNumber)).font(Theme.heading(20)).lineLimit(1)
            }
            .buttonStyle(.plain)
            .help("Click to rename presentation")
            .disabled(model.readOnly)
            .contextMenu {
                Button("Rename presentation…") { beginRename() }.disabled(model.readOnly)
                LecturePDFExportMenu(lecture: model.lecture)
            }
        }
    }

    private func beginRename() {
        model.titleDraft = model.lecture.name
    }

    private func saveTitle() {
        Task {
            await model.run { try await model.commitTitle() }
            if model.titleDraft != nil { focus.wrappedValue = .title }
        }
    }

    @ViewBuilder private var prepareTrailing: some View {
        slidePosition
        if let running = model.runningGenerate {
            Button("Generating…") {}.buttonStyle(SecondaryButtonStyle(foreground: Theme.quiet, fill: Theme.inset)).disabled(true)
                .help("Writing cards from \(Format.count(running.pages.count, "slide"))")
        } else {
            Button { _ = model.openGenerationComposer() } label: { Label("Generate cards", systemImage: "sparkles") }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(model.readOnly || model.lecture.pageCount == 0)
                .help("⌘G")
        }
    }

    @ViewBuilder private var coverageTrailing: some View {
        coverageSummary
        cardSetPicker(accessibilityID: "coverageCardSet")
        SegmentedControl(options: [(false, "Front"), (true, "Front + back")],
                         selection: $model.coverageShowsBacks, activeFill: Theme.inset, activeText: Theme.ink)
            .help("Show each card's back under its front")
    }

    /// Where the focused slide sits in the sidebar's current All / Selected list.
    @ViewBuilder private var slidePosition: some View {
        let slides = model.filteredSlides
        if !slides.isEmpty {
            let position = slides.firstIndex { $0.pageIndex == model.focusedPageIndex }.map { "\($0 + 1)" } ?? "–"
            let scope = model.prepareFilter == .selected ? "selected slides" : "slides"
            Text("\(Text(position).foregroundStyle(Theme.ink).fontWeight(.semibold)) / \(slides.count)")
                .font(Theme.body).foregroundStyle(Theme.quiet).monospacedDigit()
                .fixedSize()
                .help("Slide \(position) of \(slides.count) \(scope)")
                .accessibilityLabel("Slide \(position) of \(slides.count) \(scope)")
        }
    }

    private var coverageSummary: some View {
        let slides = model.lecture.slides.filter(\.isSelected)
        let covered = Set(model.scopedCards.lazy.filter { $0.verdict != .bad }.flatMap(\.sourcePages))
        let selected = slides.count
        let without = slides.count { !covered.contains($0.pageIndex + 1) }
        return Group {
            if selected == 0 {
                Text("No slides selected")
            } else if without == 0 {
                Text("\(Text("All \(selected)").foregroundStyle(Theme.ink).fontWeight(.semibold)) selected slides have cards")
            } else {
                Text("\(Text("\(selected - without)").foregroundStyle(Theme.ink).fontWeight(.semibold)) of \(selected) selected slides have cards · \(Text("\(without)").foregroundStyle(Theme.bad).fontWeight(.semibold)) without")
            }
        }
        .font(Theme.small).foregroundStyle(Theme.quiet).monospacedDigit()
    }

    @ViewBuilder private var reviewTrailing: some View {
        let progress = model.scopedReviewProgress
        let done = progress.reviewed == progress.total && (progress.total > 0 || model.reviewCardScope != .all)
        Text(done ? "Review done" : "\(progress.reviewed) of \(progress.total) reviewed")
            .font(Theme.small).foregroundStyle(Theme.quiet).monospacedDigit()
        cardSetPicker(accessibilityID: "reviewCardSet")
    }

    @ViewBuilder private func cardSetPicker(accessibilityID: String) -> some View {
        let scopes = model.reviewScopes
        if scopes.count > 1 {
            let title = scopes.first(where: { $0.scope == model.reviewCardScope })?.title ?? "All cards"
            Menu {
                Picker("Card set", selection: Binding(get: { model.reviewCardScope }, set: { model.setReviewScope($0) })) {
                    ForEach(scopes, id: \.scope) { option in
                        Text(option.title).tag(option.scope)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "rectangle.on.rectangle")
                        .foregroundStyle(Theme.quiet)
                        .accessibilityHidden(true)
                    Text(title).foregroundStyle(Theme.ink)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.quiet)
                        .accessibilityHidden(true)
                }
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.borderStrong))
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Card set")
            .accessibilityValue(title)
            .accessibilityIdentifier(accessibilityID)
            .help("Switch card sets")
        }
    }
}
