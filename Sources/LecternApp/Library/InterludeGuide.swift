import SwiftUI

struct InterludeGuide: View {
    let dismiss: () -> Void
    @FocusState private var listening: Bool
    @State private var practice = Practice()

    struct Practice {
        private(set) var held: Set<KeyEquivalent> = []
        private(set) var tried: Set<KeyEquivalent> = []

        mutating func press(_ key: KeyEquivalent, down: Bool) {
            guard InterludeGuide.lanes.contains(key) else { return }
            if down {
                held.insert(key)
                tried.insert(key)
            } else {
                held.remove(key)
            }
        }
    }

    static let lanes: [KeyEquivalent] = ["a", "s", "d", "f", .space]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Interlude").eyebrow()
            Text("Find your four lanes").font(Theme.heading(32))
            Text("Rest your left hand on A, S, D and F, with your thumb on Space. Try the keys here before the music starts.")
            HStack(spacing: 10) {
                ForEach(Self.lanes.indices, id: \.self) { index in
                    let active = practice.held.contains(Self.lanes[index])
                    let played = practice.tried.contains(Self.lanes[index])
                    VStack(spacing: 6) {
                        Text(["A", "S", "D", "F", "Space"][index]).font(Theme.heading(20))
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .foregroundStyle(active ? Theme.onAccent : Theme.ink)
                            .background(active ? Theme.accent : played ? Theme.goodWash : Theme.canvas,
                                        in: RoundedRectangle(cornerRadius: Radius.m))
                        Text(["Little", "Ring", "Middle", "Index", "Thumb"][index])
                            .font(Theme.small).foregroundStyle(Theme.quiet)
                    }
                }
            }
            HStack {
                Image(systemName: "square.fill").foregroundStyle(Theme.ai).frame(width: 30)
                Text("Tap the matching key when a falling square lines up with its target at the bottom.")
            }
            HStack {
                Image(systemName: "rectangle.fill").foregroundStyle(Theme.good).frame(width: 30)
                Text("Tap Space for a wide bar. For a striped tail, hold Space until the release line reaches the targets.")
            }
            Divider()
            HStack {
                ShortcutKey(text: "← ↑ ↓ →")
                ShortcutKey(text: "Return")
                Text("Alternate keys in Solo or player two in Duel.").foregroundStyle(Theme.quiet)
            }
            HStack {
                Button("Skip", action: dismiss).buttonStyle(QuietButtonStyle()).keyboardShortcut(.cancelAction)
                Spacer()
                if practice.tried.count == Self.lanes.count {
                    Label("All five keys", systemImage: "checkmark.circle.fill")
                        .font(Theme.small).foregroundStyle(Theme.good)
                }
                Button("Choose a track", action: dismiss).buttonStyle(PrimaryButtonStyle(size: .lg))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .font(Theme.body)
        .frame(width: 455)
        .panel(padding: 28)
        .focusable()
        .focusEffectDisabled()
        .focused($listening)
        .onAppear { listening = true }
        .onKeyPress(keys: Set(Self.lanes), phases: [.down, .up, .repeat]) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            practice.press(press.key, down: press.phase != .up)
            return .handled
        }
    }
}
