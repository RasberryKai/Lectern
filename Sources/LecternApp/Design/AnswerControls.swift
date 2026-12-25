import SwiftUI

/// Shared input outlines keep the checked content at full contrast.
enum AnswerState {
    case idle, selected, right, wrong, missed

    var ink: Color {
        switch self {
        case .idle: Theme.borderStrong
        case .selected: Theme.ink
        case .right, .missed: Theme.good
        case .wrong: Theme.bad
        }
    }

    var label: String {
        switch self {
        case .idle: "Not selected"
        case .selected: "Selected"
        case .right: "Correct"
        case .wrong: "Wrong"
        case .missed: "Missed"
        }
    }

    var selected: Bool { self != .idle && self != .missed }

    func outline(focused: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.m)
        return shape.strokeBorder(ink, style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: self == .missed ? [4, 3] : []))
            .overlay {
                if focused { shape.inset(by: -4).strokeBorder(Theme.ai, lineWidth: 2) }
            }.allowsHitTesting(false)
    }
}

struct AnswerButton<Content: View>: View {
    let state: AnswerState
    let label: String
    let locked: Bool
    let action: () -> Void
    @ViewBuilder var content: () -> Content
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if locked { content().accessibilityElement(children: .ignore) }
            else {
                Button(action: action) { content().contentShape(Rectangle()) }
                    .buttonStyle(.plain).focusable().focusEffectDisabled().focused($focused)
                    .onKeyPress(keys: [.space], phases: [.down, .repeat]) { press in
                        guard press.modifiers.intersection([.command, .control, .option, .shift]).isEmpty else { return .ignored }
                        if press.phase == .down { action() }
                        return .handled
                    }
            }
        }
        .foregroundStyle(Theme.ink)
        .overlay { state.outline(focused: focused && !locked) }
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityValue(state.label)
        .accessibilityAddTraits(state.selected ? .isSelected : [])
    }
}

struct AnswerIndicator: View {
    let multiple: Bool
    let state: AnswerState

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: multiple ? Radius.s : 10)
        shape.fill(state.selected ? state.ink : .clear)
            .overlay { shape.strokeBorder(state.selected ? state.ink : Theme.borderStrong, lineWidth: 1.5) }
            .overlay {
                if state.selected {
                    Image(systemName: state == .wrong ? "xmark" : "checkmark")
                        .font(Theme.heading(12, weight: .bold)).foregroundStyle(Theme.surface)
                }
            }
            .frame(width: 20, height: 20).accessibilityHidden(true)
    }
}

struct AnswerNumberField: View {
    @Binding var text: String
    let label: String
    let mark: Bool?
    let locked: Bool
    let focus: FocusState<Int?>.Binding
    let index: Int

    var body: some View {
        let state: AnswerState = mark.map { $0 ? .right : .wrong } ?? .idle
        Group {
            if locked {
                Text(verbatim: text).lineLimit(1).truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityValue(text + (mark == nil ? "" : ", " + state.label))
            } else {
                TextField("", text: $text).textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing).focused(focus, equals: index)
            }
        }
        .font(Theme.heading(17, weight: .regular)).monospacedDigit().foregroundStyle(Theme.ink)
        .padding(.horizontal, 14).frame(width: 170, height: 44)
        .overlay { state.outline(focused: focus.wrappedValue == index && !locked) }
        .accessibilityLabel(label)
    }
}
