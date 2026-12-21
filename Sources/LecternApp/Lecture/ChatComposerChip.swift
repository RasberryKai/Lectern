import SwiftUI

struct ChatComposerChip<Label: View>: View {
    static var height: CGFloat { 23 }

    var isSource = false
    let title: String
    var remove: (() -> Void)?
    @ViewBuilder var label: () -> Label

    var body: some View {
        HStack(spacing: 4) {
            label()
                .lineLimit(1)
                .padding(.leading, 7)
                .padding(.trailing, remove == nil ? 7 : 0)
            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .semibold))
                        .frame(width: 22, height: Self.height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(isSource ? Theme.ai : Theme.quiet)
                .help("Remove \(title)")
                .accessibilityLabel("Remove \(title)")
            }
        }
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(isSource ? Theme.ai : Theme.ink)
        .frame(minHeight: Self.height)
        .background(isSource ? Theme.aiWash : Theme.inset, in: .rect(cornerRadius: Radius.s))
        .overlay {
            if !isSource { RoundedRectangle(cornerRadius: Radius.s).strokeBorder(Theme.border) }
        }
    }
}
