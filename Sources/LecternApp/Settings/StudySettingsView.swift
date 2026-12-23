import LecternCore
import SwiftUI

struct StudySettingsTab: View {
    @Environment(AppModel.self) private var model
    @State private var draft = StudyPreferences()
    @State private var saved = StudyPreferences()
    @State private var loaded = false
    @State private var timingChanged = false
    @State private var error: String?

    private var preferences: Binding<StudyPreferences> {
        Binding(get: { draft }, set: { value in
            guard value != draft else { return }
            draft = value
            model.studyPreferencesAutosave.schedule(value)
        })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Study").settingsHeading()
                    Spacer()
                    if model.studyPreferencesAutosave.hasPendingChanges, model.studyPreferencesAutosave.error == nil {
                        Text("Saving…").font(Theme.caption).foregroundStyle(Theme.quiet)
                    }
                }
                if let error = error ?? model.studyPreferencesAutosave.error {
                    ErrorBanner(message: error)
                }
                studyBlock("Daily workload") {
                    studyRow("New cards per module per day") {
                        StudyNumber(value: preferences.defaults.newCardLimit, range: 0...Int.max, unit: "cards", label: "New cards per module per day")
                    }
                    Divider()
                    studyRow("Overall new cards per day") {
                        HStack {
                            SegmentedControl(options: [(false, "Off"), (true, "Limit")],
                                             selection: Binding(
                                get: { draft.overallNewLimit != nil },
                                set: { enabled in
                                    preferences.overallNewLimit.wrappedValue = enabled ? draft.overallNewLimit ?? 20 : nil
                                }
                            ), size: .sm, label: "Overall new cards per day").fixedSize()
                            if draft.overallNewLimit != nil {
                                StudyNumber(value: Binding(
                                    get: { draft.overallNewLimit ?? 0 },
                                    set: { preferences.overallNewLimit.wrappedValue = $0 }
                                ), range: 0...Int.max, unit: "cards", label: "Overall new-card limit")
                            }
                        }
                    }
                }
                studyBlock("Timing") {
                    retention(preferences.defaults.desiredRetention)
                    Divider()
                    firstCorrect("First correct answer", preferences.defaults.flipFirstCorrect)
                    Divider()
                    retryPicker(preferences.defaults.retryAfterMiss)
                    Divider()
                    retryMinutes("Retry delay, new card", preferences.defaults.newRetryMinutes)
                    Divider()
                    retryMinutes("Retry delay, established card", preferences.defaults.establishedRetryMinutes)
                    timingFlow(draft.defaults)
                }
                studyBlock("Session defaults") {
                    StudySessionControls(options: preferences.defaults.session)
                }
                studyBlock("Advanced") {
                    studyRow("Maximum review interval") { maximumInterval(preferences.defaults.maximumInterval) }
                    Divider()
                    studyRow("Spread review dates", help: reviewDateSpreadHelp) {
                        reviewDateSpreadToggle(preferences.defaults.spreadReviewDates)
                    }
                    Divider()
                    studyRow("FSRS weights", detail: "Standard FSRS-6 weights") {
                        EmptyView()
                    }
                    Divider()
                    StudyRescheduleControls(moduleID: nil, recordCount: model.studyCatalog.decks.reduce(0) { $0 + $1.seenCount },
                                            settingsChanged: timingChanged || !sameSchedule(draft.defaults, saved.defaults),
                                            hasUnsavedSettings: model.studyPreferencesAutosave.hasPendingChanges)
                }
            }
            .disabled(!loaded)
            .padding(.horizontal, 40).padding(.vertical, 32)
            .frame(maxWidth: 960, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .task {
            guard !loaded else { return }
            do {
                saved = try await model.store.studyPreferences()
                draft = saved
                loaded = true
            } catch { self.error = error.localizedDescription }
        }
        .onChange(of: model.studyPreferencesAutosave.savedValue) { _, value in
            guard let value else { return }
            timingChanged = timingChanged || !sameSchedule(value.defaults, saved.defaults)
            saved = value
        }
    }
}

struct ModuleStudySettings: View {
    @Environment(AppModel.self) private var model
    let moduleID: UUID
    let archived: Bool
    @Binding var draft: StudyOverrides
    @Binding var initial: StudyOverrides
    let autosave: SettingsAutosave<StudyOverrides>

    @State private var reloading = false
    @State private var reloadError: String?
    private var defaults: StudyConfiguration { model.studyCatalog.preferences.defaults }
    private var effective: StudyConfiguration { draft.applying(to: defaults) }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            if archived { Text("Unarchive this module to change its study settings.").font(Theme.small).foregroundStyle(Theme.quiet) }
            if let error = autosave.error {
                ErrorBanner(message: error)
                Button("Retry autosave") { Task { try? await autosave.flush() } }
                    .buttonStyle(SecondaryButtonStyle())
                Button("Discard unsaved study changes and reload") {
                    reloading = true
                    Task {
                        defer { reloading = false }
                        do {
                            let latest = try await model.store.studyOverrides(moduleID: moduleID)
                            autosave.discardFailedChanges()
                            model.beginModuleStudyDraft(for: moduleID, initial: latest)
                            initial = latest
                            draft = latest
                            reloadError = nil
                        } catch { reloadError = error.localizedDescription }
                    }
                }
                .buttonStyle(SecondaryButtonStyle())
                if let reloadError { ErrorBanner(message: reloadError) }
            }
            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 20) {
                    studyBlock("Daily workload") {
                        override("New cards per day", \.newCardLimit, default: defaults.newCardLimit, describe: { "\($0) cards" }) {
                            StudyNumber(value: $0, range: 0...Int.max, unit: "cards", label: "New cards per day")
                        }
                    }
                    studyBlock("Timing") {
                        override("Desired retention", \.desiredRetention, default: defaults.desiredRetention, describe: { "\($0)%" }) {
                            StudyNumber(value: $0, range: 80...97, unit: "%", label: "Desired retention")
                        }
                        Divider()
                        override("First correct answer", \.flipFirstCorrect, default: defaults.flipFirstCorrect, describe: firstCorrectDescription) {
                            firstCorrectControl($0, label: "First correct answer")
                        }
                        Divider()
                        override("Retry after a miss", \.retryAfterMiss, default: defaults.retryAfterMiss,
                                 describe: { $0 ? "Within 15 cards" : "Wait until due" }, control: retryControl)
                        Divider()
                        override("Retry delay, new card", \.newRetryMinutes, default: defaults.newRetryMinutes, describe: { "\($0) min" }) {
                            StudyNumber(value: $0, range: 1...60, unit: "min", label: "Retry delay, new card")
                        }
                        Divider()
                        override("Retry delay, established card", \.establishedRetryMinutes, default: defaults.establishedRetryMinutes, describe: { "\($0) min" }) {
                            StudyNumber(value: $0, range: 1...60, unit: "min", label: "Retry delay, established card")
                        }
                        timingFlow(effective)
                    }
                }
                VStack(spacing: 20) {
                    studyBlock("Session defaults") {
                        override("Queue order", \.queueOrder, default: defaults.session.queueOrder, describe: \.title, control: queueOrder)
                        Divider()
                        override("New card order", \.newCardOrder, default: defaults.session.newCardOrder, describe: \.title, control: newCardOrder)
                        Divider()
                        override("Space related cards apart", \.spaceRelatedCards, default: defaults.session.spaceRelatedCards,
                                 describe: { $0 ? "On" : "Off" }, help: relatedCardsSpacingHelp, control: relatedCardsSpacingToggle)
                        Divider()
                        override("Stop after", \.stop, default: defaults.session.stop, describe: \.summary, control: stopControl)
                    }
                    studyBlock("Advanced") {
                        override("Maximum review interval", \.maximumInterval, default: defaults.maximumInterval, describe: \.summary, control: maximumInterval)
                        Divider()
                        override("Spread review dates", \.spreadReviewDates, default: defaults.spreadReviewDates,
                                 describe: { $0 ? "On" : "Off" }, help: reviewDateSpreadHelp, control: reviewDateSpreadToggle)
                        Divider()
                        StudyRescheduleControls(moduleID: moduleID, recordCount: model.studyCatalog.decks.first { $0.id == moduleID }?.seenCount ?? 0,
                                                settingsChanged: !sameSchedule(effective, initial.applying(to: defaults)),
                                                hasUnsavedSettings: autosave.hasPendingChanges, moduleSaveFailed: autosave.error != nil,
                                                expectedConfiguration: effective)
                    }
                }
            }
        }
        .disabled(archived || reloading)
        .onChange(of: autosave.hasPendingChanges, initial: true) { _, pending in
            guard !pending, let merged = model.reconcileModuleStudyDraft(for: moduleID, draft: draft) else { return }
            draft = merged
        }
    }

    private func override<Value: Sendable, Control: View>(
        _ name: String, _ key: WritableKeyPath<StudyOverrides, Value?>, default inherited: Value,
        describe: (Value) -> String, help: String? = nil, @ViewBuilder control: (Binding<Value>) -> Control
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    studySettingLabel(name, help: help)
                    Text(describe(draft[keyPath: key] ?? inherited)).font(Theme.small).foregroundStyle(Theme.quiet)
                }
                Spacer()
                SegmentedControl(options: [(false, "App default"), (true, "Override")],
                                 selection: Binding(
                    get: { draft[keyPath: key] != nil },
                    set: { setOverride(key, to: $0 ? (draft[keyPath: key] ?? inherited) : nil) }
                ), size: .sm, label: name).fixedSize()
            }
            if draft[keyPath: key] != nil {
                HStack {
                    Spacer(minLength: 0)
                    control(Binding(get: { draft[keyPath: key] ?? inherited }, set: { setOverride(key, to: $0) }))
                }
            }
        }
    }

    private func setOverride<Value>(_ key: WritableKeyPath<StudyOverrides, Value?>, to value: Value?) {
        var updated = draft
        updated[keyPath: key] = value
        guard !archived, updated != draft else { return }
        draft = updated
        autosave.schedule(updated)
    }
}

struct StudySessionControls: View {
    @Binding var options: StudySessionOptions

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            studyRow("Queue order") { queueOrder($options.queueOrder) }
            Divider()
            studyRow("New card order") { newCardOrder($options.newCardOrder) }
            Divider()
            studyRow("Space related cards apart", help: relatedCardsSpacingHelp) {
                relatedCardsSpacingToggle($options.spaceRelatedCards)
            }
            Divider()
            studyRow("Stop after") { stopControl($options.stop) }
        }
    }
}

/// The same options in the study settings popover. Every row keeps room for its "Default" line and stays on one
/// line, so changing an option moves nothing.
struct CustomStudyControls: View {
    @Binding var options: StudySessionOptions
    let defaults: StudySessionOptions

    var body: some View {
        VStack(spacing: 9) {
            row("Queue order", \.queueOrder, describe: \.title) { queueOrder($options.queueOrder) }
            Divider()
            row("New card order", \.newCardOrder, describe: \.title) {
                menu("New card order", StudyNewCardOrder.allCases.map { ($0, $0.title) }, selection: $options.newCardOrder)
            }
            Divider()
            row("Space related cards apart", \.spaceRelatedCards, describe: { $0 ? "On" : "Off" }, help: relatedCardsSpacingHelp) {
                Toggle("Space related cards apart", isOn: $options.spaceRelatedCards)
                    .toggleStyle(LecternSwitchStyle())
                    .help(relatedCardsSpacingHelp)
                    .accessibilityHint(relatedCardsSpacingHelp)
            }
            Divider()
            row("Stop after", \.stop, describe: \.summary) {
                HStack(spacing: 8) {
                    menu("Stop after", stopKinds, selection: stopKind($options.stop))
                    stopNumber($options.stop)
                }
            }
        }
    }

    private func menu<Value: Hashable>(_ label: String, _ choices: [(value: Value, title: String)],
                                       selection: Binding<Value>) -> some View {
        let current = choices.first { $0.value == selection.wrappedValue }?.title ?? ""
        return Menu {
            Picker(label, selection: selection) {
                ForEach(choices, id: \.value) { Text($0.title).tag($0.value) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 8) {
                Text(current)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.quiet)
            }
        }
        .menuStyle(.button).menuIndicator(.hidden)
        .buttonStyle(SecondaryButtonStyle(size: .sm))
        .accessibilityLabel(label)
        .accessibilityValue(current)
    }

    private func row<Value: Equatable, Control: View>(
        _ title: String, _ key: KeyPath<StudySessionOptions, Value>, describe: (Value) -> String,
        help: String? = nil, @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                studySettingLabel(title, help: help)
                if options[keyPath: key] != defaults[keyPath: key] {
                    Text("Default: \(describe(defaults[keyPath: key]))").font(Theme.small).foregroundStyle(Theme.quiet)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            control().fixedSize()
        }
        .frame(height: 36)
    }
}

private struct StudyRescheduleControls: View {
    @Environment(AppModel.self) private var model
    let moduleID: UUID?
    let recordCount: Int
    let settingsChanged: Bool
    let hasUnsavedSettings: Bool
    var moduleSaveFailed = false
    var expectedConfiguration: StudyConfiguration? = nil
    @State private var preview: StudyReschedulePreview?
    @State private var showingPreview = false
    @State private var busy = false
    @State private var status: String?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if settingsChanged {
                Label("Applies from the next grade", systemImage: "clock")
                    .font(Theme.small.weight(.semibold)).foregroundStyle(Theme.amber)
            }
            studyRow("Reschedule existing cards", detail: rescheduleDetail) {
                Button(settingsChanged && recordCount > 0 ? "Reschedule \(recordCount) cards…" : "Preview…") {
                    Task { await loadPreview() }
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(busy || hasUnsavedSettings || recordCount == 0)
            }
            if let status { Text(status).font(Theme.small).foregroundStyle(Theme.quiet) }
            if let failure { ErrorBanner(message: failure) }
        }
        .sheet(isPresented: $showingPreview) {
            if let preview {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Reschedule existing cards").font(Theme.heading(24))
                    Text(preview.count == 0 ? "All due dates already match these settings."
                         : "This will update the due dates of \(Format.count(preview.count, "card")).")
                    if let failure { ErrorBanner(message: failure) }
                    HStack {
                        Spacer()
                        Button(preview.count == 0 ? "Close" : "Cancel") { showingPreview = false }
                            .keyboardShortcut(.cancelAction)
                        if preview.count > 0 {
                            Button("Reschedule") { Task { await apply(preview) } }
                                .buttonStyle(PrimaryButtonStyle()).disabled(busy)
                        }
                    }
                }
                .padding(25).frame(width: 440)
                .interactiveDismissDisabled(busy)
            }
        }
    }

    private var rescheduleDetail: String? {
        guard hasUnsavedSettings else { return nil }
        if moduleSaveFailed { return "Retry autosave to preview updated due dates." }
        if moduleID == nil, model.studyPreferencesAutosave.error != nil {
            return "Study settings must be saved before previewing updated due dates."
        }
        // A line here while autosave runs would resize the card on every change.
        return nil
    }

    private func loadPreview() async {
        busy = true
        defer { busy = false }
        do {
            preview = try await model.store.previewStudyReschedule(moduleID: moduleID, expectedConfiguration: expectedConfiguration)
            failure = nil
            showingPreview = true
        } catch { failure = error.localizedDescription }
    }

    private func apply(_ preview: StudyReschedulePreview) async {
        busy = true
        defer { busy = false }
        do {
            try await model.store.applyStudyReschedule(preview)
            await model.refreshStudy()
            status = "Updated \(Format.count(preview.count, "due date"))."
            showingPreview = false
        } catch {
            showingPreview = false
            failure = error.localizedDescription
        }
    }
}

private struct StudyNumber: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    let unit: String
    let label: String
    @FocusState private var focused: Bool
    @State private var editingText: String?

    private var text: Binding<String> {
        Binding(get: { editingText ?? String(value) }, set: { input in
            editingText = input
            if let number = Int(input.trimmingCharacters(in: .whitespacesAndNewlines)),
               range.contains(number), number != value {
                value = number
            }
        })
    }

    var body: some View {
        HStack(spacing: 6) {
            TextField(label, text: text)
                .labelsHidden().multilineTextAlignment(.trailing)
                .monospacedDigit().frame(width: 62)
                .focused($focused)
                .onChange(of: focused) { _, focused in
                    if !focused { editingText = nil }
                }
                .onSubmit { editingText = nil }
            Text(unit).font(Theme.small).foregroundStyle(Theme.quiet)
            Stepper(label, onIncrement: {
                if value < range.upperBound { value += 1 }
                editingText = nil
            }, onDecrement: {
                if value > range.lowerBound { value -= 1 }
                editingText = nil
            })
            .labelsHidden()
        }
        .fixedSize()
    }
}

private func studyBlock<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 12) {
        Text(title).font(Theme.heading(20)).accessibilityAddTraits(.isHeader)
        content()
    }.frame(maxWidth: .infinity, alignment: .leading).panel(padding: 16)
}

private func studyRow<Control: View>(
    _ title: String, detail: String? = nil, help: String? = nil, @ViewBuilder control: () -> Control
) -> some View {
    let label = VStack(alignment: .leading, spacing: 3) {
        studySettingLabel(title, help: help)
        if let detail { Text(detail).font(Theme.small).foregroundStyle(Theme.quiet) }
    }
    return ViewThatFits(in: .horizontal) {
        HStack(spacing: 16) { label; Spacer(minLength: 12); control() }
        VStack(alignment: .leading, spacing: 8) { label; control() }
    }
}

@ViewBuilder
private func studySettingLabel(_ title: String, help: String?) -> some View {
    let label = Text(title).font(Theme.body.weight(.semibold))
    if let help {
        label.help(help)
    } else {
        label
    }
}

private func retention(_ value: Binding<Int>) -> some View {
    studyRow("Desired retention", detail: "80–97%") {
        StudyNumber(value: value, range: 80...97, unit: "%", label: "Desired retention")
    }
}

private func firstCorrect(_ label: String, _ value: Binding<StudyFirstCorrect>) -> some View {
    studyRow(label) { firstCorrectControl(value, label: label) }
}

private func firstCorrectControl(_ value: Binding<StudyFirstCorrect>, label: String) -> some View {
    let minutes = Binding<Int?>(get: {
        if case .repeatAfter(let value) = value.wrappedValue { return value }
        return nil
    }, set: { value.wrappedValue = $0.map(StudyFirstCorrect.repeatAfter) ?? .startSpacedReviews })
    return HStack(spacing: 8) {
        Picker(label, selection: Binding(get: { minutes.wrappedValue != nil }, set: { minutes.wrappedValue = $0 ? 10 : nil })) {
            Text("Start spaced reviews").tag(false)
            Text("Repeat after").tag(true)
        }.labelsHidden().fixedSize()
        if minutes.wrappedValue != nil {
            StudyNumber(value: Binding(get: { minutes.wrappedValue ?? 10 }, set: { minutes.wrappedValue = $0 }),
                        range: 1...60, unit: "min", label: "Repeat after minutes")
        }
    }
}

private func firstCorrectDescription(_ value: StudyFirstCorrect) -> String {
    switch value {
    case .startSpacedReviews: "Start spaced reviews"
    case .repeatAfter(let minutes): "Repeat after \(minutes) min"
    }
}

private func retryPicker(_ retry: Binding<Bool>) -> some View {
    studyRow("Retry after a miss") { retryControl(retry) }
}

private func retryControl(_ retry: Binding<Bool>) -> some View {
    Picker("Retry after a miss", selection: retry) {
        Text("Within 15 cards").tag(true)
        Text("Wait until due").tag(false)
    }.labelsHidden().fixedSize()
}

private func retryMinutes(_ title: String, _ value: Binding<Int>) -> some View {
    studyRow(title) { StudyNumber(value: value, range: 1...60, unit: "min", label: title) }
}

private func queueOrder(_ value: Binding<StudyQueueOrder>) -> some View {
    SegmentedControl(options: StudyQueueOrder.allCases.map { ($0, $0.title) },
                     selection: value, size: .sm, label: "Queue order").fixedSize()
}

private func newCardOrder(_ value: Binding<StudyNewCardOrder>) -> some View {
    Picker("New card order", selection: value) {
        ForEach(StudyNewCardOrder.allCases, id: \.self) { Text($0.title).tag($0) }
    }.pickerStyle(.menu).labelsHidden().fixedSize()
}

private let reviewDateSpreadHelp = "Varies review intervals of 3 days or longer to keep due dates from bunching up. For example, a 7-day interval can become 6–8 days."

private func reviewDateSpreadToggle(_ value: Binding<Bool>) -> some View {
    Toggle("Spread review dates", isOn: value)
        .labelsHidden().toggleStyle(.switch)
        .help(reviewDateSpreadHelp)
        .accessibilityHint(reviewDateSpreadHelp)
}

private let relatedCardsSpacingHelp = "Within a study session, tries to show an unrelated card between cards from the same slide or split from the same original card. When new cards are shuffled within each lecture, spacing stays within that lecture."

private func relatedCardsSpacingToggle(_ value: Binding<Bool>) -> some View {
    Toggle("Space related cards apart", isOn: value)
        .labelsHidden().toggleStyle(.switch)
        .help(relatedCardsSpacingHelp)
        .accessibilityHint(relatedCardsSpacingHelp)
}

private let stopKinds: [(value: Int, title: String)] = [(0, "Queue is complete"), (1, "Cards"), (2, "Minutes")]

private func stopKind(_ value: Binding<StudyStop>) -> Binding<Int> {
    Binding(
        get: {
            switch value.wrappedValue {
            case .complete: 0
            case .cards: 1
            case .minutes: 2
            }
        },
        set: { kind in
            guard kind != stopKind(value).wrappedValue else { return }
            switch kind {
            case 1: value.wrappedValue = .cards(25)
            case 2: value.wrappedValue = .minutes(15)
            default: value.wrappedValue = .complete
            }
        }
    )
}

@ViewBuilder private func stopNumber(_ value: Binding<StudyStop>) -> some View {
    let kind = stopKind(value).wrappedValue
    if kind != 0 {
        StudyNumber(value: Binding(get: {
            switch value.wrappedValue {
            case .complete: 1
            case .cards(let count), .minutes(let count): count
            }
        }, set: { value.wrappedValue = kind == 1 ? .cards($0) : .minutes($0) }),
        range: 1...Int.max, unit: kind == 1 ? "cards" : "min", label: "Session limit")
    }
}

private func stopControl(_ value: Binding<StudyStop>) -> some View {
    HStack(spacing: 8) {
        Picker("Stop after", selection: stopKind(value)) {
            ForEach(stopKinds, id: \.value) { Text($0.title).tag($0.value) }
        }.labelsHidden().fixedSize()
        stopNumber(value)
    }
}

private func maximumInterval(_ value: Binding<StudyIntervalLimit>) -> some View {
    let days = Binding<Int?>(get: {
        if case .days(let days) = value.wrappedValue { return days }
        return nil
    }, set: { value.wrappedValue = $0.map(StudyIntervalLimit.days) ?? .automatic })
    return HStack(spacing: 8) {
        SegmentedControl(options: [(false, "Automatic"), (true, "Limit")],
                         selection: Binding(get: { days.wrappedValue != nil }, set: { days.wrappedValue = $0 ? 365 : nil }), size: .sm, label: "Maximum review interval").fixedSize()
        if days.wrappedValue != nil {
            StudyNumber(value: Binding(get: { days.wrappedValue ?? 365 }, set: { days.wrappedValue = $0 }),
                        range: 1...36_500, unit: "days", label: "Maximum review days")
        }
    }
}

private func timingFlow(_ configuration: StudyConfiguration) -> some View {
    let correct: String
    switch configuration.flipFirstCorrect {
    case .startSpacedReviews: correct = "Got it → FSRS schedules"
    case .repeatAfter(let minutes): correct = "Got it → Back in \(minutes) min → Got it → FSRS schedules"
    }
    let retry = configuration.retryAfterMiss ? "After up to 15 cards" : "Back in \(configuration.newRetryMinutes) min"
    return Banner(.neutral, message: correct + "\nMissed → " + retry + " → " + correct)
        .accessibilityElement(children: .combine)
}

private func sameSchedule(_ lhs: StudyConfiguration, _ rhs: StudyConfiguration) -> Bool {
    var left = lhs
    left.newCardLimit = rhs.newCardLimit
    left.session = rhs.session
    return left == rhs
}

private extension StudyQueueOrder {
    var title: String { self == .dueFirst ? "Due first" : "Mix new with due" }
}

private extension StudyNewCardOrder {
    var title: String {
        switch self {
        case .sequential: "Sequential"
        case .shuffleWithinLecture: "Shuffle within each lecture"
        case .shuffleAcrossSelection: "Shuffle across selected lectures"
        }
    }
}

private extension StudyStop {
    var summary: String {
        switch self {
        case .complete: "Queue is complete"
        case .cards(let count): Format.count(count, "card")
        case .minutes(let count): Format.count(count, "minute")
        }
    }
}

private extension StudyIntervalLimit {
    var summary: String {
        switch self {
        case .automatic: "Automatic"
        case .days(let days): Format.count(days, "day")
        }
    }
}
