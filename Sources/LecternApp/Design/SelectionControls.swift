import SwiftUI

extension Theme {
    static let selectionLabel = Font.system(size: 13.5)
    static let selectionDetail = Font.system(size: 12.5)
    static let dialogScrim = shadow.opacity(0.42)
}

struct SelectionCheckbox: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: Radius.s)
                    .fill(configuration.isOn ? Theme.accent : .clear)
                    .overlay {
                        if configuration.isOn {
                            Image(systemName: "checkmark").font(Theme.caption.bold()).foregroundStyle(Theme.onAccent)
                        } else {
                            RoundedRectangle(cornerRadius: Radius.s).strokeBorder(Theme.faint, lineWidth: 1.5)
                        }
                    }
                    .frame(width: 16, height: 16).accessibilityHidden(true)
                configuration.label
            }.padding(.horizontal, 10).frame(height: 38).contentShape(Rectangle())
        }.buttonStyle(InsetRowStyle()).accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox)
        }
    }
}

struct InsetRowStyle: ButtonStyle {
    @State private var hovered = false
    @FocusState private var focused: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(hovered || configuration.isPressed || focused ? Theme.inset : .clear,
                        in: RoundedRectangle(cornerRadius: Radius.m))
            .onHover { hovered = $0 }
            .focused($focused)
            .focusEffectDisabled()
            .overlay {
                if focused { RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Theme.ai, lineWidth: 2) }
            }
    }
}

struct InlineNotice<Actions: View>: View {
    let title: String
    let message: String
    var embedded = false
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(Theme.body.bold())
            Text(message).font(Theme.body).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 12) { actions }
        }.foregroundStyle(Theme.accentText)
            .padding(.horizontal, embedded ? 0 : 14).padding(.vertical, embedded ? 0 : 12)
            .panel(padding: 0, fill: Theme.goodWash, stroke: Theme.goodWash)
    }
}
