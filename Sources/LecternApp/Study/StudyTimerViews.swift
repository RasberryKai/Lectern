import LecternCore
import SwiftUI

struct StudyTimerPace {
    let seconds: Double
    let margin: Double

    var isAhead: Bool { seconds >= margin }
    var isBehind: Bool { seconds <= -margin }
    var color: Color { isAhead ? Theme.accentText : isBehind ? Theme.amber : Theme.quiet }
    var label: String {
        if isAhead { return "\(studyTimerDuration(seconds)) ahead" }
        if isBehind { return "\(studyTimerDuration(seconds)) behind" }
        return "On track"
    }
}

func studyTimerDuration(_ seconds: Double) -> String {
    let time = Int(abs(seconds).rounded())
    return String(format: "%d:%02d", time / 60, time % 60)
}

func studyTimerRemaining(_ seconds: Double) -> String {
    let minutes = Int((abs(seconds) / 60).rounded())
    return "\(seconds < 0 ? max(1, minutes) : minutes) min \(seconds < 0 ? "over" : "left")"
}

struct StudyTimerHeaderControl: View {
    let session: StudySessionModel
    let isAtStart: Bool

    var body: some View {
        if let timer = session.timerSnapshot {
            let pace = StudyTimerPace(seconds: timer.paceSeconds, margin: timer.paceBandSeconds)
            let initialBudget = isAtStart && !timer.isManuallyPaused && !timer.isSolve
                && (timer.elapsedSeconds < 1 || (timer.isPopoverPresented && !timer.isOverFuse))
            let detail = timer.isPaused ? (timer.isSolve ? "paused · solve card" : "paused")
                : studyTimerRemaining(timer.remainingSeconds)
            Group {
                if timer.isEnabled {
                    Button {
                        if timer.isManuallyPaused { session.resumeTimer() }
                        else { session.setTimerPopoverPresented(!timer.isPopoverPresented) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: timer.isPaused ? "pause.fill" : "timer")
                                .foregroundStyle(timer.isPaused ? Theme.quiet : pace.color)
                            Text(initialBudget ? "\(timer.totalSeconds / 60) min" : pace.label)
                                .fontWeight(.semibold)
                                .foregroundStyle(initialBudget ? Theme.ink : pace.color)
                            if !initialBudget {
                                Text(detail).foregroundStyle(Theme.quiet)
                            }
                            ShortcutKey(text: "T").accessibilityHidden(true)
                        }
                        .font(Theme.small.monospacedDigit())
                        .fixedSize()
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .accessibilityLabel(timer.isManuallyPaused ? "Resume session timer" : "Time for this session")
                    .accessibilityValue(initialBudget ? "\(timer.totalSeconds / 60) min" : "\(pace.label), \(detail)")
                    .help(timer.isManuallyPaused ? "Resume · T" : "Time for this session · T")
                    .disabled(session.isBusy || session.editDraft != nil)
                    .allowsHitTesting(session.status == .studying)
                    .accessibilityHidden(session.status != .studying)
                    .padding(.leading, 10)
                } else {
                    Color.clear.frame(width: 1, height: 24).accessibilityHidden(true)
                }
            }
            .popover(isPresented: Binding(get: { session.timerSnapshot?.isPopoverPresented == true },
                                          set: session.setTimerPopoverPresented), arrowEdge: .bottom) {
                StudyTimerPopover(session: session)
            }
        }
    }
}

private struct StudyTimerPopover: View {
    let session: StudySessionModel

    var body: some View {
        if let timer = session.timerSnapshot {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Time for this session").eyebrow()
                    Spacer()
                    if timer.isEnabled {
                        Button { session.pauseTimer() } label: {
                            Label("Pause", systemImage: "pause.fill")
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    }
                }
                if timer.isEnabled {
                    HStack(spacing: 8) {
                        Text("\(timer.totalSeconds / 60) min").font(Theme.heading(36).monospacedDigit())
                        Spacer()
                        adjustmentButton("minus", title: "Subtract five minutes", seconds: -300)
                            .disabled(timer.totalSeconds <= 60)
                        adjustmentButton("plus", title: "Add five minutes", seconds: 300)
                    }
                    if timer.totalSeconds == timer.plan.totalSeconds {
                        Text("Calculated when the session started.")
                            .font(Theme.small).foregroundStyle(Theme.quiet)
                    } else {
                        HStack(spacing: 5) {
                            Text("Changed for this session. Calculated: \(timer.plan.totalSeconds / 60) min")
                                .foregroundStyle(Theme.quiet)
                            Button("Reset", action: session.resetTimerTotal).buttonStyle(LinkButtonStyle())
                        }
                        .font(Theme.small)
                    }
                    Divider()
                    let fit = min(1, Double(timer.totalSeconds) / Double(timer.plan.workSeconds))
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                        workRow(Format.count(timer.plan.newCount, "new card"),
                                count: timer.plan.newCount, seconds: timer.settings.newSeconds, fit: fit)
                        workRow(Format.count(timer.plan.reviewCount, "review"),
                                count: timer.plan.reviewCount, seconds: timer.settings.reviewSeconds, fit: fit)
                        workRow("\(timer.plan.repeatCount) repeats of new cards",
                                count: timer.plan.repeatCount, seconds: timer.settings.repeatSeconds, fit: fit)
                        row("Buffer for misses", timer.totalSeconds == timer.plan.totalSeconds
                            ? "\(timer.settings.bufferPercent)%" : "", studyTimerDuration(Double(timer.bufferSeconds)))
                        row(Format.count(timer.plan.solveCount, "solve card"), "No limit", "–")
                    }
                    .font(Theme.small.monospacedDigit())
                    Divider()
                    HStack {
                        Text("The clock stops while this is open.")
                            .font(Theme.small).foregroundStyle(Theme.quiet)
                        Spacer()
                        Button("Off for this session") { setTimerEnabled(false) }
                            .buttonStyle(LinkButtonStyle(color: Theme.quiet))
                            .font(Theme.small)
                    }
                } else {
                    Text("The timer is off for this session.").font(Theme.body).foregroundStyle(Theme.quiet)
                    Button("Turn on for this session") { setTimerEnabled(true) }
                        .buttonStyle(PrimaryButtonStyle())
                }
            }
            .padding(18)
            .frame(width: 355)
            .background(Theme.surface)
            .background(KeyMonitor { event, editing in
                guard !editing, Key.modifiers(event).isEmpty,
                      Key.letter(event) == "t" || event.keyCode == Key.escape else { return false }
                if !event.isARepeat { session.setTimerPopoverPresented(false) }
                return true
            })
        }
    }

    private func adjustmentButton(_ symbol: String, title: String, seconds: Int) -> some View {
        Button {
            session.adjustTimerTotal(by: seconds)
        } label: {
            Image(systemName: symbol).frame(width: 12)
        }
        .buttonStyle(SecondaryButtonStyle())
        .accessibilityLabel(title)
        .help(title)
    }

    private func setTimerEnabled(_ enabled: Bool) {
        session.setTimerEnabledForSession(enabled)
        session.setTimerPopoverPresented(false)
    }

    private func workRow(_ label: String, count: Int, seconds: Int, fit: Double) -> some View {
        let fitted = Double(seconds) * fit
        let duration = fitted.formatted(.number.precision(.fractionLength(0...1)))
        return row(label, "× \(duration) s", studyTimerDuration(Double(count) * fitted))
    }

    private func row(_ label: String, _ detail: String, _ value: String) -> some View {
        GridRow {
            Text(label).frame(maxWidth: .infinity, alignment: .leading)
            Text(detail).foregroundStyle(Theme.quiet)
            Text(value).gridColumnAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

struct StudyTimerFuse: View {
    let session: StudySessionModel

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.2, paused: session.timerSnapshot?.isPaused != false)) { _ in
            if let timer = session.timerSnapshot, timer.isFuseVisible {
                GeometryReader { geometry in
                    Rectangle()
                        .fill(timer.isOverFuse ? Theme.amber : Theme.quiet.opacity(0.45))
                        .frame(width: geometry.size.width * (timer.isOverFuse ? 1 : timer.currentFuseProgress))
                }
                .frame(height: 3)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct StudyTimerPausePanel: View {
    let session: StudySessionModel

    var body: some View {
        if let timer = session.timerSnapshot {
            let pace = StudyTimerPace(seconds: timer.paceSeconds, margin: timer.paceBandSeconds)
            VStack(spacing: 14) {
                Image(systemName: "pause.fill")
                    .foregroundStyle(Theme.quiet)
                    .frame(width: 44, height: 44)
                    .background(Theme.inset, in: Circle())
                    .accessibilityHidden(true)
                Text("Paused").font(Theme.heading(34)).accessibilityAddTraits(.isHeader)
                Text("\(studyTimerRemaining(timer.remainingSeconds)), \(pace.label.lowercased()). The card stays hidden until you go on.")
                    .font(Theme.body).foregroundStyle(Theme.quiet)
                    .multilineTextAlignment(.center)
                Button(action: session.resumeTimer) {
                    HStack(spacing: 6) {
                        Text("Resume")
                        ShortcutKey(text: "T").accessibilityHidden(true)
                    }
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            .padding(.vertical, 26)
            .frame(maxWidth: 588)
            .panel(padding: 26)
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}
