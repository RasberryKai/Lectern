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
                studyBlock("Screen-facing reminder") {
                    StudyReminderSetting()
                }
                studyBlock("Daily workload") {
                    studyRow("New cards per module per day") {
                        StudyNumber(value: preferences.defaults.newCardLimit, range: 0...Int.max, unit: "cards", label: "New cards per module per day")
                    }
                    Divider()
                    studyRow("Overall new cards per day") {
                        HStack {
                            Picker("Overall new cards per day", selection: Binding(
                                get: { draft.overallNewLimit != nil },
                                set: { enabled in
                                    preferences.overallNewLimit.wrappedValue = enabled ? draft.overallNewLimit ?? 20 : nil
                                }
                            )) {
                                Text("Off").tag(false)
                                Text("Limit").tag(true)
                            }.labelsHidden().pickerStyle(.segmented).fixedSize()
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
                    firstCorrect("First correct answer, flip card", preferences.defaults.flipFirstCorrect)
                    Divider()
                    firstCorrect("First correct answer, solve card", preferences.defaults.solveFirstCorrect)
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
                sessionTimerSettings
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

    private var sessionTimerSettings: some View {
        studyBlock("Session timer") {
            studyRow("Use session timer", detail: "Get a time budget and see your pace in Study. Press T to change the current session.") {
                Toggle("Use session timer", isOn: timerPreference(\.enabled)).labelsHidden().toggleStyle(.switch)
            }
            if draft.sessionTimer.enabled {
                Divider()
                Text("Time per flip card")
                    .font(Theme.body.weight(.semibold))
                Text("Fixed times. Lectern does not change them from how fast you answer. Each card's fuse uses the time for its kind.")
                    .font(Theme.small).foregroundStyle(Theme.quiet)
                timerRow("New card", detail: "Never graded before.", keyPath: \.newSeconds, unit: " s")
                Divider()
                timerRow("Review", detail: "Graded before and due today.", keyPath: \.reviewSeconds, unit: " s")
                Divider()
                timerRow("Repeat", detail: "Back in this session after Missed or the short repeat of a new card.", keyPath: \.repeatSeconds, unit: " s")
                Divider()
                timerRow("Buffer for misses", detail: "Added once when the session starts, for missed cards that come back. The session time never changes after that.", keyPath: \.bufferPercent, unit: "%", range: 0...50, step: 5, prefix: "+")
                Divider()
                timerRow("On track margin", detail: "Share of the session time, at least 20 s and at most 2 min.", keyPath: \.marginPercent, unit: "%", range: 1...10, prefix: "±")
                Divider()
                studyRow("Card fuse", detail: "The line on each flip card and the one hint when it runs out. Off keeps only the pace in the header.") {
                    Toggle("Card fuse", isOn: timerPreference(\.fuseEnabled)).labelsHidden().toggleStyle(.switch)
                }
                timerPreview
            }
        }
    }

    private func timerRow(_ title: String, detail: String, keyPath: WritableKeyPath<StudyTimerSettings, Int>,
                          unit: String, range: ClosedRange<Int> = StudyTimerSettings.fuseRange,
                          step: Int = 1, prefix: String = "") -> some View {
        studyRow(title, detail: detail) {
            let value = timerPreference(keyPath)
            HStack(spacing: 0) {
                timerStep("minus", title: "Decrease \(title)") { value.wrappedValue = max(range.lowerBound, value.wrappedValue - step) }
                    .disabled(value.wrappedValue <= range.lowerBound)
                Divider()
                Text("\(prefix)\(value.wrappedValue)\(unit)")
                    .font(Theme.small.monospacedDigit().weight(.semibold))
                    .frame(minWidth: 52)
                    .accessibilityLabel("\(title), \(prefix)\(value.wrappedValue)\(unit)")
                Divider()
                timerStep("plus", title: "Increase \(title)") { value.wrappedValue = min(range.upperBound, value.wrappedValue + step) }
                    .disabled(value.wrappedValue >= range.upperBound)
            }
            .frame(height: 27)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.borderStrong).allowsHitTesting(false))
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func timerStep(_ image: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: image).font(.system(size: 10, weight: .semibold))
                .frame(width: 27, height: 27).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
    }

    private func timerPreference<Value>(_ keyPath: WritableKeyPath<StudyTimerSettings, Value>) -> Binding<Value> {
        Binding(get: { draft.sessionTimer[keyPath: keyPath] }, set: { value in
            var updated = draft
            updated.sessionTimer[keyPath: keyPath] = value
            preferences.wrappedValue = updated
        })
    }

    private var timerPreview: some View {
        let catalog = model.studyCatalog
        let plan = model.studyPlan
        let timer = StudyTimerPlan(plan: plan, catalog: catalog, settings: draft.sessionTimer)
        return Group {
            if timer.workSeconds > 0 {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Text("Today").font(Theme.small.weight(.semibold)).foregroundStyle(Theme.quiet)
                        Text("\(timer.newCount) new, \(timer.reviewCount) reviews, \(timer.solveCount) solve cards")
                            .font(Theme.small).foregroundStyle(Theme.ink)
                        Spacer(minLength: 0)
                        Text("\(timer.totalSeconds / 60) min")
                            .font(Theme.body.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(Theme.inset, in: RoundedRectangle(cornerRadius: 9))
                    }
                    HStack(spacing: 8) {
                        Text("\(studyTimerDuration(Double(timer.workSeconds))) cards + \(studyTimerDuration(Double(timer.bufferSeconds))) buffer")
                            .font(Theme.small).foregroundStyle(Theme.quiet)
                        Spacer(minLength: 0)
                        Text("±\(Int(draft.sessionTimer.marginSeconds(totalSeconds: timer.totalSeconds))) s")
                            .font(Theme.small.monospacedDigit()).foregroundStyle(Theme.quiet)
                    }
                    HStack(spacing: 8) {
                        Text("Header")
                            .font(Theme.small.weight(.semibold)).foregroundStyle(Theme.quiet)
                        let margin = draft.sessionTimer.marginSeconds(totalSeconds: timer.totalSeconds)
                        timerState(StudyTimerPace(seconds: margin + 16, margin: margin))
                        timerState(StudyTimerPace(seconds: 0, margin: margin))
                        timerState(StudyTimerPace(seconds: -margin - 12, margin: margin))
                    }
                    Text("Always paused: sidebar open, time popover (T) or Pause, editing a card, and solve cards. Solve cards have no fuse and no time.")
                        .font(Theme.small).foregroundStyle(Theme.quiet)
                }
                .padding(12)
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: 9))
            }
        }
    }

    private func timerState(_ pace: StudyTimerPace) -> some View {
        Text(pace.label).font(Theme.small.weight(.semibold)).foregroundStyle(pace.color)
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct ModuleStudySettings: View {
    @Environment(AppModel.self) private var model
    let moduleID: UUID
    let archived: Bool
    @Binding var draft: StudyOverrides
    let initial: StudyOverrides
    let autosave: SettingsAutosave<StudyOverrides>

    private var defaults: StudyConfiguration { model.studyCatalog.preferences.defaults }
    private var effective: StudyConfiguration { draft.applying(to: defaults) }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            if archived { Text("Unarchive this module to change its study settings.").font(Theme.small).foregroundStyle(Theme.quiet) }
            if let error = autosave.error {
                ErrorBanner(message: error)
                Button("Retry autosave") { Task { try? await autosave.flush() } }
                    .buttonStyle(SecondaryButtonStyle())
            } else if autosave.hasPendingChanges {
                Text("Saving…").font(Theme.small).foregroundStyle(Theme.quiet)
            }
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
                override("First correct answer, flip card", \.flipFirstCorrect, default: defaults.flipFirstCorrect, describe: firstCorrectDescription) {
                    firstCorrectControl($0, label: "First correct answer, flip card")
                }
                Divider()
                override("First correct answer, solve card", \.solveFirstCorrect, default: defaults.solveFirstCorrect, describe: firstCorrectDescription) {
                    firstCorrectControl($0, label: "First correct answer, solve card")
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
            studyBlock("Session defaults") {
                override("Card types", \.cardTypes, default: defaults.session.cardTypes, describe: \.title, control: cardTypes)
                Divider()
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
                                        hasUnsavedSettings: autosave.hasPendingChanges, moduleSaveFailed: autosave.error != nil)
            }
        }
        .disabled(archived)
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
                Picker(name, selection: Binding(
                    get: { draft[keyPath: key] != nil },
                    set: { setOverride(key, to: $0 ? (draft[keyPath: key] ?? inherited) : nil) }
                )) {
                    Text("App default").tag(false)
                    Text("Override").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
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
            studyRow("Card types") { cardTypes($options.cardTypes) }
            Divider()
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

private struct StudyRescheduleControls: View {
    @Environment(AppModel.self) private var model
    let moduleID: UUID?
    let recordCount: Int
    let settingsChanged: Bool
    let hasUnsavedSettings: Bool
    var moduleSaveFailed = false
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
        return "Saving study settings…"
    }

    private func loadPreview() async {
        busy = true
        defer { busy = false }
        do {
            preview = try await model.store.previewStudyReschedule(moduleID: moduleID)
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

private func cardTypes(_ value: Binding<StudyCardTypes>) -> some View {
    Picker("Card types", selection: value) {
        ForEach(StudyCardTypes.allCases, id: \.self) { Text($0.title).tag($0) }
    }.pickerStyle(.segmented).labelsHidden().fixedSize()
}

private func queueOrder(_ value: Binding<StudyQueueOrder>) -> some View {
    Picker("Queue order", selection: value) {
        ForEach(StudyQueueOrder.allCases, id: \.self) { Text($0.title).tag($0) }
    }.pickerStyle(.segmented).labelsHidden().fixedSize()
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

private func stopControl(_ value: Binding<StudyStop>) -> some View {
    let kind = Binding<Int>(
        get: {
            switch value.wrappedValue {
            case .complete: 0
            case .cards: 1
            case .minutes: 2
            }
        },
        set: { kind in
            switch kind {
            case 1: value.wrappedValue = .cards(25)
            case 2: value.wrappedValue = .minutes(15)
            default: value.wrappedValue = .complete
            }
        }
    )
    return HStack(spacing: 8) {
        Picker("Stop after", selection: kind) {
            Text("Queue is complete").tag(0)
            Text("Cards").tag(1)
            Text("Minutes").tag(2)
        }.labelsHidden().fixedSize()
        if kind.wrappedValue != 0 {
            StudyNumber(value: Binding(get: {
                switch value.wrappedValue {
                case .complete: 1
                case .cards(let count), .minutes(let count): count
                }
            }, set: { value.wrappedValue = kind.wrappedValue == 1 ? .cards($0) : .minutes($0) }),
            range: 1...Int.max, unit: kind.wrappedValue == 1 ? "cards" : "min", label: "Session limit")
        }
    }
}

private func maximumInterval(_ value: Binding<StudyIntervalLimit>) -> some View {
    let days = Binding<Int?>(get: {
        if case .days(let days) = value.wrappedValue { return days }
        return nil
    }, set: { value.wrappedValue = $0.map(StudyIntervalLimit.days) ?? .automatic })
    return HStack(spacing: 8) {
        Picker("Maximum review interval", selection: Binding(get: { days.wrappedValue != nil }, set: { days.wrappedValue = $0 ? 365 : nil })) {
            Text("Automatic").tag(false)
            Text("Limit").tag(true)
        }.labelsHidden().pickerStyle(.segmented).fixedSize()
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
    return VStack(alignment: .leading, spacing: 3) {
        Text(correct)
        Text("Missed → " + retry + " → " + correct)
    }
    .font(Theme.small).foregroundStyle(Theme.quiet)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(10).background(Theme.goodWash, in: RoundedRectangle(cornerRadius: 8))
    .accessibilityElement(children: .combine)
}

private func sameSchedule(_ lhs: StudyConfiguration, _ rhs: StudyConfiguration) -> Bool {
    var left = lhs
    left.newCardLimit = rhs.newCardLimit
    left.session = rhs.session
    return left == rhs
}

private extension StudyCardTypes {
    var title: String {
        switch self {
        case .all: "Flip and solve"
        case .flip: "Flip only"
        case .solve: "Solve only"
        }
    }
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
