import SwiftUI

struct ShortcutKey: View {
    let text: String
    var primary = false
    var body: some View {
        Text(text).font(.system(size: 10.5, weight: .medium)).foregroundStyle(primary ? Theme.onAccent : Theme.quiet)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: Radius.s).strokeBorder(primary ? Theme.onAccent.opacity(0.45) : Theme.borderStrong))
    }
}
