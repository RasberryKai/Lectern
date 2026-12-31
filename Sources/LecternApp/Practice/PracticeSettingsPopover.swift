import LecternCore
import SwiftUI

struct PracticeSettingsPopover: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let controller: TopicController
    @State private var length: String
    @State private var shuffle: Bool
    @State private var saving = false
    @State private var error: String?
    @FocusState private var focused: Bool

    init(controller: TopicController) {
        self.controller = controller
        let settings = controller.workspace.practiceSettings
        _length = State(initialValue: String(settings.length))
        _shuffle = State(initialValue: settings.shuffle)
    }

    private var draft: PracticeSettings? {
        guard let count = Int(length.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return PracticeSettings(length: count, shuffle: shuffle)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Practice settings").font(Theme.heading(21)).accessibilityAddTraits(.isHeader)
                Text("Applies to Practice module here. Topic and theme sessions keep their original order.")
                    .font(Theme.small).foregroundStyle(Theme.quiet)
            }
            Divider()
            HStack(spacing: 8) {
                Text("Session length")
                Spacer()
                TextField("Questions", text: $length)
                    .monospacedDigit().multilineTextAlignment(.trailing)
                    .textFieldStyle(.plain).focused($focused)
                    .lecternField(height: 32, focus: $focused, accentFocus: true).frame(width: 70)
                Text("questions").font(Theme.small).foregroundStyle(Theme.quiet)
                Stepper("Session length", value: Binding(get: { draft?.length ?? PracticeSettings().length },
                                                        set: { length = String($0) }), in: PracticeSettings.range)
                    .labelsHidden()
            }
            if draft == nil {
                Text("Enter a whole number from 1 to 30.").font(Theme.small).foregroundStyle(Theme.bad)
            }
            Divider()
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Shuffle within priorities")
                    Text("Mix questions within each group while keeping review and new questions in their scheduled slots.")
                        .font(Theme.small).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Toggle("Shuffle within priorities", isOn: $shuffle).toggleStyle(LecternSwitchStyle())
            }
            Divider()
            if let error { ErrorBanner(message: error) }
            HStack(spacing: 8) {
                Button("Reset to defaults") {
                    length = String(PracticeSettings().length)
                    shuffle = false
                }.buttonStyle(LinkButtonStyle(color: Theme.quiet)).disabled(draft == PracticeSettings())
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Save") { save() }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                    .disabled(draft == nil || draft == controller.workspace.practiceSettings)
            }
        }.font(Theme.body).foregroundStyle(Theme.ink)
            .disabled(saving).interactiveDismissDisabled(saving)
            .padding(20).frame(width: 440).background(Theme.surface).presentationBackground(Theme.surface)
    }

    private func save() {
        guard let draft, !saving else { return }
        saving = true
        let revision = controller.workspace.revision
        Task {
            defer { saving = false }
            do {
                let saved = try await app.store.setPracticeSettings(draft, moduleID: controller.moduleID, revision: revision)
                if saved.revision >= controller.workspace.revision { controller.workspace = saved }
                dismiss()
            } catch {
                self.error = "Couldn’t save Practice settings. Reopen the topic map and try again."
            }
        }
    }
}
