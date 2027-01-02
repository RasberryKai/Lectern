import LecternCore
import SwiftUI

struct SkippedChatQuestion: View {
    var body: some View { Text("Skipped").font(Theme.small).foregroundStyle(Theme.quiet) }
}

/// Only a question arriving during a visible turn animates and inherits focus.
/// Restoring a chat (including at launch) leaves the keyboard where it was.
struct ChatQuestionSlot<Composer: View>: View {
    let prompt: ChatQuestion?
    let working: Bool
    let focus: FocusState<EditorField?>.Binding
    var allowsNumbers = true
    var allowsOther = true
    var enabled = true
    let submit: (ChatQuestion.Answer) -> Void
    @ViewBuilder let composer: () -> Composer
    @State private var awaitingResult = false
    @State private var editorFocused = false
    @State private var focusRequest: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if let prompt {
                ChatQuestionPrompt(prompt: prompt, focus: focus, allowsNumbers: allowsNumbers, allowsOther: allowsOther, submit: submit)
                    .id(prompt.id)
                    .disabled(!enabled)
                    .padding(.horizontal, 12).padding(.bottom, 12)
                    .transition(reduceMotion || !awaitingResult ? .identity :
                        .asymmetric(insertion: .offset(y: 16).combined(with: .opacity), removal: .identity))
                    .task(id: focusRequest) {
                        guard focusRequest == prompt.id, enabled else { return }
                        // Let the departing NSTextView resign before focusing the first row.
                        await Task.yield()
                        guard !Task.isCancelled, focus.wrappedValue == nil || focus.wrappedValue == .ask else { return }
                        focus.wrappedValue = .askOption(0)
                        focusRequest = nil
                    }
            } else {
                composer().transition(.identity)
            }
        }
        .animation(!reduceMotion && awaitingResult && prompt != nil ? .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.28) : nil, value: prompt?.id)
        .onChange(of: prompt?.id) { _, id in
            focusRequest = awaitingResult && editorFocused ? id : nil
        }
        .onChange(of: working, initial: true) { _, running in awaitingResult = running }
        .onChange(of: focus.wrappedValue, initial: true) { _, value in
            if prompt == nil { editorFocused = value == .ask }
        }
    }
}

private struct ChatQuestionPrompt: View {
    let prompt: ChatQuestion
    let focus: FocusState<EditorField?>.Binding
    let allowsNumbers: Bool
    let allowsOther: Bool
    let submit: (ChatQuestion.Answer) -> Void
    @State private var hovered: Int?
    @State private var editing = false
    @State private var text = ""
    @State private var hoveringSkip = false
    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ViewThatFits(in: .vertical) {
            panel.fixedSize(horizontal: false, vertical: true)
            ScrollView { panel }
        }
        .background(Theme.surface, in: .rect(cornerRadius: Radius.l))
        .overlay(RoundedRectangle(cornerRadius: Radius.l).strokeBorder(Theme.borderStrong))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Question")
        .onKeyPress(characters: .decimalDigits, phases: .down) { key in
            guard allowsNumbers, key.modifiers.subtracting(.numericPad).isEmpty,
                  case .askOption = focus.wrappedValue,
                  let number = Int(key.characters), (1...prompt.options.count + (allowsOther ? 1 : 0)).contains(number) else { return .ignored }
            pick(number - 1)
            return .handled
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                Text(verbatim: prompt.question)
                    .font(Theme.question.weight(.semibold)).lineSpacing(3).padding(.vertical, 1.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Skip") { submit(prompt.answer(nil)) }
                    .buttonStyle(.plain).font(Theme.small.weight(.medium)).foregroundStyle(Theme.quiet)
                    .underline(hoveringSkip).onHover { hoveringSkip = $0 }
                    .frame(height: 20).fixedSize()
                    .focused(focus, equals: .askOption(-1))
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
            VStack(spacing: 0) {
                ForEach(prompt.options.indices, id: \.self) { index in
                    let option = prompt.options[index]
                    choice(index, label: option.label, detail: option.detail)
                }
                if editing { other.padding(.top, 4) }
                else if allowsOther { choice(prompt.options.count, label: "Other", detail: nil) }
            }
            .padding(.horizontal, 6).padding(.bottom, 6)
        }
        .foregroundStyle(Theme.ink)
    }

    private func choice(_ index: Int, label: String, detail: String?) -> some View {
        let focused = focus.wrappedValue == .askOption(index)
        let highlighted = hovered == index || focused
        return Button { pick(index) } label: {
            HStack(alignment: .top, spacing: 10) {
                keycap(index, highlighted: highlighted).padding(.top, 2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: label).font(Theme.question.weight(.medium))
                        .lineSpacing(2.9).padding(.vertical, 1.45)
                    if let detail {
                        Text(verbatim: detail).font(Theme.questionDetail).foregroundStyle(Theme.quiet)
                            .lineSpacing(2.5).padding(.vertical, 1.25)
                    }
                }
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(8)
            .background(highlighted ? Theme.inset : .clear, in: .rect(cornerRadius: Radius.m))
            .overlay { if focused { RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Theme.ai, lineWidth: 2) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable().focusEffectDisabled()
        .focused(focus, equals: .askOption(index))
        .onHover { inside in
            if inside { hovered = index } else if hovered == index { hovered = nil }
        }
    }

    private func keycap(_ index: Int, highlighted: Bool = false) -> some View {
        ShortcutKey(text: String(index + 1), highlighted: highlighted, minimumWidth: 16)
            .frame(width: 18, alignment: .leading)
    }

    private var other: some View {
        HStack(alignment: .bottom, spacing: 10) {
            keycap(prompt.options.count).padding(.top, 6)
                .frame(maxHeight: .infinity, alignment: .top)
            ChatComposerInput(text: $text, placeholder: "Type your answer", inputLabel: "Your answer", isQuestionAnswer: true,
                              editable: true, focus: focus, onSend: send, onMenuKey: { key in
                guard key == Key.escape else { return false }
                editing = false
                text = ""
                focus.wrappedValue = .askOption(prompt.options.count)
                return true
            })
            ChatComposerAction(icon: "arrow.up", label: "Send answer", disabled: trimmed.isEmpty, action: send)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(6).padding(.leading, 2)
        .background(RoundedRectangle(cornerRadius: Radius.m).stroke(Theme.aiWash, lineWidth: 6))
        .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Theme.ai))
    }

    private func pick(_ index: Int) {
        if index == prompt.options.count {
            editing = true
            focus.wrappedValue = .ask
        } else {
            submit(prompt.answer(prompt.options[index].label))
        }
    }

    private func send() {
        if !trimmed.isEmpty { submit(prompt.answer(trimmed)) }
    }
}
