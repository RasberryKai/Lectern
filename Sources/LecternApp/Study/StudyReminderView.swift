import AppKit
import SwiftUI

struct StudyReminderCueView: View {
    let cue: StudyReminderCue

    var body: some View {
        if cue != .hidden {
            let prominent = cue == .prominent
            Label(prominent ? "Turn back toward the screen" : "Face the screen when you’re ready",
                  systemImage: "person.crop.rectangle")
                .font(prominent ? Theme.body.weight(.semibold) : Theme.small)
                .foregroundStyle(prominent ? Theme.amber : Theme.quiet)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(prominent ? Theme.amberWash : Theme.surface, in: Capsule())
                .overlay(Capsule().strokeBorder(prominent ? Theme.amber.opacity(0.35) : Theme.border))
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .allowsHitTesting(false)
                .transaction { $0.animation = nil }
        }
    }
}

struct StudyReminderPulseOverlay: View {
    let cue: StudyReminderCue
    @AppStorage(StudyReminderPulse.enabledKey) private var enabled = false
    @AppStorage(StudyReminderPulse.intervalKey) private var milliseconds = StudyReminderPulse.defaultInterval
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pulse = StudyReminderPulse(milliseconds: milliseconds)
        if pulse.isActive(cue: cue, enabled: enabled, reduceMotion: reduceMotion) {
            StudyReminderPulseFill(pulse: pulse)
                .id(pulse.milliseconds)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transition(.identity)
                .transaction { $0.animation = nil }
        }
    }
}

private struct StudyReminderPulseFill: View {
    let pulse: StudyReminderPulse
    @State private var start = ProcessInfo.processInfo.systemUptime

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
            Color(red: 1, green: 0.86, blue: 0.42)
                .opacity(pulse.opacity(elapsed: ProcessInfo.processInfo.systemUptime - start))
        }
    }
}

/// Bind capture to the exact AppKit window hosting the active study card.
struct StudyReminderWindow: NSViewRepresentable {
    let eligible: Bool
    let reminder: StudyReminder

    func makeNSView(context: Context) -> Monitor { Monitor(reminder: reminder) }

    func updateNSView(_ view: Monitor, context: Context) {
        view.setEligible(eligible)
    }

    static func dismantleNSView(_ view: Monitor, coordinator: ()) {
        view.setEligible(false)
    }

    final class Monitor: NSView {
        private enum WorkspacePause: Hashable { case userSession, display, system }

        private let reminder: StudyReminder
        private var eligible = false
        private var closing = false
        private var workspacePauses: Set<WorkspacePause> = []
        private var workspaceObservers: [any NSObjectProtocol] = []

        init(reminder: StudyReminder) {
            self.reminder = reminder
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        func setEligible(_ eligible: Bool) {
            self.eligible = eligible
            refresh()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            NotificationCenter.default.removeObserver(self)
            removeWorkspaceObservers()
            reminder.stop()
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            closing = false
            guard let window else { return }
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(becomeKey), name: NSWindow.didBecomeKeyNotification, object: window)
            center.addObserver(self, selector: #selector(displayChanged), name: NSWindow.didChangeScreenNotification, object: window)
            center.addObserver(self, selector: #selector(displayChanged), name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
            for name in [NSWindow.didResignKeyNotification, NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                         NSWindow.didDeminiaturizeNotification, NSWindow.didEndSheetNotification] {
                center.addObserver(self, selector: #selector(refresh), name: name, object: window)
            }
            center.addObserver(self, selector: #selector(suspend), name: NSWindow.willBeginSheetNotification, object: window)
            center.addObserver(self, selector: #selector(close), name: NSWindow.willCloseNotification, object: window)
            center.addObserver(self, selector: #selector(refresh), name: NSApplication.didBecomeActiveNotification, object: NSApp)
            center.addObserver(self, selector: #selector(suspend), name: NSApplication.willResignActiveNotification, object: NSApp)
            center.addObserver(self, selector: #selector(refresh), name: NSApplication.didResignActiveNotification, object: NSApp)
            observeWorkspacePause(.userSession, from: NSWorkspace.sessionDidResignActiveNotification,
                                  to: NSWorkspace.sessionDidBecomeActiveNotification)
            observeWorkspacePause(.display, from: NSWorkspace.screensDidSleepNotification,
                                  to: NSWorkspace.screensDidWakeNotification)
            observeWorkspacePause(.system, from: NSWorkspace.willSleepNotification, to: NSWorkspace.didWakeNotification)
            refresh()
        }

        @objc private func refresh() {
            reminder.update(eligible: eligible && !closing && workspacePauses.isEmpty && NSApp.isActive
                && NSScreen.screens.count == 1
                && window?.isKeyWindow == true && window?.isVisible == true
                && window?.isMiniaturized == false && window?.attachedSheet == nil
                && window?.occlusionState.contains(.visible) == true)
        }

        @objc private func displayChanged() {
            reminder.stop()
            refresh()
        }

        @objc private func becomeKey() {
            closing = false
            refresh()
        }

        @objc private func suspend() {
            reminder.stop()
        }

        @objc private func close() {
            closing = true
            reminder.stop()
        }

        private func observeWorkspacePause(_ reason: WorkspacePause, from pause: Notification.Name, to resume: Notification.Name) {
            let center = NSWorkspace.shared.notificationCenter
            workspaceObservers.append(center.addObserver(forName: pause, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.workspacePauses.insert(reason)
                    self?.refresh()
                }
            })
            workspaceObservers.append(center.addObserver(forName: resume, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.workspacePauses.remove(reason)
                    self?.refresh()
                }
            })
        }

        private func removeWorkspaceObservers() {
            let center = NSWorkspace.shared.notificationCenter
            for observer in workspaceObservers { center.removeObserver(observer) }
            workspaceObservers.removeAll()
            workspacePauses.removeAll()
        }

        isolated deinit {
            removeWorkspaceObservers()
        }
    }
}

struct StudyReminderSetting: View {
    @AppStorage(StudyReminder.preferenceKey) private var enabled = false
    @AppStorage(StudyReminderPulse.enabledKey) private var pulseEnabled = false
    @AppStorage(StudyReminderPulse.intervalKey) private var pulseMilliseconds = StudyReminderPulse.defaultInterval
    @State private var permission = StudyCameraPermission.notDetermined
    @State private var requesting = false

    private var pulseInterval: Binding<Int> {
        Binding(
            get: { StudyReminderPulse(milliseconds: pulseMilliseconds).milliseconds },
            set: { pulseMilliseconds = StudyReminderPulse(milliseconds: $0).milliseconds }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Remind me when I turn away", isOn: Binding(get: { enabled }, set: setEnabled))
                .toggleStyle(.switch)
                .disabled(requesting)
            Text("Uses the Mac’s built-in camera during active flashcard study, with one display connected. Face the center of the screen briefly to calibrate. Camera images and detections are processed on this Mac and never saved or shared.")
                .font(Theme.small)
                .foregroundStyle(Theme.quiet)
                .fixedSize(horizontal: false, vertical: true)
            if requesting {
                Text("Waiting for macOS camera permission…")
                    .font(Theme.small)
                    .foregroundStyle(Theme.quiet)
            } else if enabled && permission == .unavailable {
                Text("Camera access is unavailable. Check System Settings → Privacy & Security → Camera.")
                    .font(Theme.small)
                    .foregroundStyle(Theme.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Picker("Full-screen reminder pulse", selection: $pulseEnabled) {
                Text("Off").tag(false)
                Text("On").tag(true)
            }
            .pickerStyle(.segmented)
            .fixedSize()
            if pulseEnabled {
                Stepper(value: pulseInterval, in: StudyReminderPulse.intervalRange, step: 250) {
                    Text("Pulse interval: \(pulseInterval.wrappedValue.formatted(.number.grouping(.never))) ms")
                        .monospacedDigit()
                }
                .fixedSize()
                .accessibilityLabel("Pulse interval")
                .accessibilityValue("\(pulseInterval.wrappedValue) milliseconds")
            }
        }
        .onChange(of: pulseMilliseconds, initial: true) { _, value in
            let bounded = StudyReminderPulse(milliseconds: value).milliseconds
            if value != bounded { pulseInterval.wrappedValue = bounded }
        }
        .onAppear { permission = StudyReminderPermission.current }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permission = StudyReminderPermission.current
        }
    }

    private func setEnabled(_ value: Bool) {
        enabled = value
        guard value else { return }
        permission = StudyReminderPermission.current
        guard permission == .notDetermined else { return }
        requesting = true
        // This is the only permission request. Starting a study session never prompts.
        Task {
            permission = await StudyReminderPermission.request()
            requesting = false
        }
    }
}
