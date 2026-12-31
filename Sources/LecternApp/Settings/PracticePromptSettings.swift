import LecternCore
import SwiftUI

struct PracticePromptSettings: View {
    let kind: PracticePrompt
    @Binding var draft: String
    @State private var saved: String

    init(kind: PracticePrompt, draft: Binding<String>) {
        self.kind = kind
        _draft = draft
        _saved = State(initialValue: kind.effective())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(kind.rawValue).settingsHeading()
                Spacer()
                Text(saved == kind.standard ? "Default" : "Custom").font(Theme.small).foregroundStyle(Theme.quiet)
            }
            Text(kind == .generation
                 ? "Used for new practice questions. {{context}} supplies the target, module instructions, sources and past questions. One AI request creates the exercise, worked solution, key and rubric."
                 : "Check uses this for written answers and skill feedback. {{context}} supplies the exercise, module instructions and rubric. {{work}} includes your answer and earlier steps from this question.")
                .font(Theme.small).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $draft)
                .font(Theme.body.monospaced())
                .accessibilityLabel(kind.rawValue + " prompt")
                .scrollContentBackground(.hidden).lecternField(size: .md)
            if !kind.valid(draft) {
                Text("Add instructions and use each placeholder once, up to 12 KB. Required fields are " + kind.placeholders.joined(separator: " and ") + ".")
                    .font(Theme.small).foregroundStyle(Theme.bad)
            } else {
                Text("Lectern keeps the output format and evidence checks fixed.")
                    .font(Theme.small).foregroundStyle(Theme.quiet)
            }
            HStack {
                Button("Reset to default") { persist(kind.standard) }
                    .buttonStyle(SecondaryButtonStyle()).disabled(saved == kind.standard && draft == saved)
                Spacer()
                if draft != saved {
                    Button("Discard changes") { draft = saved }.buttonStyle(QuietButtonStyle())
                }
                Button("Save prompt") { persist(draft) }.buttonStyle(PrimaryButtonStyle())
                    .disabled(draft == saved || !kind.valid(draft))
            }
        }.padding(.horizontal, 40).padding(.bottom, 30)
    }

    private func persist(_ text: String) {
        guard (try? kind.save(text)) != nil else { return }
        saved = text
        draft = text
    }
}
