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
                .anchorPreference(key: StudyReminderCueBounds.self, value: .bounds) { $0 }
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .allowsHitTesting(false)
                .transaction { $0.animation = nil }
        }
    }
}

struct StudyReminderStatusView: View {
    let reminder: StudyReminder

    var body: some View {
        HStack(spacing: 8) {
            Label(message, systemImage: "camera")
            if reminder.canRetry {
                Button("Retry camera", action: reminder.retry)
                    .buttonStyle(LinkButtonStyle(color: Theme.quiet))
            }
        }
        .font(Theme.small)
        .foregroundStyle(Theme.quiet)
        .padding(.top, 8)
    }

    private var message: LocalizedStringKey {
        switch reminder.status {
        case .paused: "Reminder paused. Bring this Study window to the front."
        case .multipleDisplays: "Reminder paused. Use one active display."
        case .permissionRequired: "Allow camera access in Lectern’s Study settings."
        case .permissionUnavailable: "Camera access unavailable. Check macOS Privacy & Security."
        case .starting: "Starting the Study camera…"
        case .noBuiltInCamera: "No built-in camera is available."
        case .interrupted: "The Study camera couldn’t start or was interrupted."
        case .noFrames: "The Study camera isn’t delivering frames."
        case .staleFrame: "The camera frame didn’t arrive in time to use."
        case .unknownPose: "No clear head position. Keep one face in view."
        case .calibrating: "Calibrating. Face the center of the screen."
        case .facing: "Ready. Head facing the screen."
        case .turnedAway: "Ready. Head turned away."
        }
    }
}

private struct StudyReminderCueBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct StudyReminderTint: ViewModifier {
    let cue: StudyReminderCue
    var fixedElapsed: TimeInterval? = nil
    @AppStorage(StudyReminderPulse.enabledKey) private var enabled = false
    @AppStorage(StudyReminderPulse.intervalKey) private var milliseconds = StudyReminderPulse.defaultInterval
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let pulse = StudyReminderPulse(milliseconds: milliseconds)
        content.overlayPreferenceValue(StudyReminderCueBounds.self) { anchor in
            if pulse.isActive(cue: cue, enabled: enabled, reduceMotion: reduceMotion) {
                GeometryReader { geometry in
                    StudyReminderTintLayer(pulse: pulse, cueBounds: anchor.map { geometry[$0] },
                                           fixedElapsed: fixedElapsed)
                        .id(pulse.milliseconds)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transition(.identity)
                .transaction { $0.animation = nil }
            }
        }
    }
}

private struct StudyReminderTintLayer: View {
    let pulse: StudyReminderPulse
    let cueBounds: CGRect?
    let fixedElapsed: TimeInterval?
    @State private var start = ProcessInfo.processInfo.systemUptime

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
            let elapsed = fixedElapsed ?? (ProcessInfo.processInfo.systemUptime - start)
            StudyReminderTintShape(cueBounds: cueBounds)
                .fill(Color(red: 0.92, green: 0.64, blue: 0.23), style: FillStyle(eoFill: true))
                .opacity(pulse.opacity(elapsed: elapsed))
        }
    }
}

private nonisolated struct StudyReminderTintShape: Shape {
    let cueBounds: CGRect?

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        if let cueBounds {
            let bounds = cueBounds.insetBy(dx: -1, dy: -1)
            path.addRoundedRect(in: bounds,
                                cornerSize: CGSize(width: bounds.height / 2, height: bounds.height / 2))
        }
        return path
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
            let windowEligible = eligible && !closing && workspacePauses.isEmpty && NSApp.isActive
                && window?.isKeyWindow == true && window?.isVisible == true
                && window?.isMiniaturized == false && window?.attachedSheet == nil
                && window?.occlusionState.contains(.visible) == true
            let displayCount = NSScreen.screens.count
            reminder.update(eligible: windowEligible && displayCount == 1,
                            multipleDisplays: windowEligible && displayCount > 1)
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
    @AppStorage(StudyReminder.statusPreferenceKey) private var showStatus = false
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
            Text("Uses the Mac’s built-in camera during active flashcard study, with one active display. Face the center of the screen briefly to calibrate. Turn your head to trigger the reminder. Camera images and detections are processed on this Mac and never saved or shared.")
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
            } else if enabled && permission == .notDetermined {
                Button("Allow Camera Access", action: requestPermission)
            }
            if enabled {
                Toggle("Show reminder status during Study", isOn: $showStatus)
                    .toggleStyle(.switch)
            }
            Picker("Study window pulse", selection: $pulseEnabled) {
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
        if value { requestPermission() }
    }

    private func requestPermission() {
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
