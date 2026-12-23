import LecternCore
import SwiftUI

struct PracticeRing: View {
    let level: PracticeLevel
    var size: CGFloat = 12

    var body: some View {
        Circle().strokeBorder(Theme.ink, lineWidth: size == 12 ? 1.5 : 2)
            .background(alignment: .leading) {
                Rectangle().fill(Theme.ink).frame(width: size * CGFloat(level.rawValue) / 2)
            }.clipShape(Circle()).frame(width: size, height: size)
            .accessibilityLabel(level.label)
    }
}

struct PracticeBar: View {
    let summary: PracticeProgress.Summary

    var body: some View {
        GeometryReader { proxy in
            let unit = proxy.size.width / CGFloat(max(summary.total, 1))
            HStack(spacing: 0) {
                Theme.ink.frame(width: unit * CGFloat(summary.solid))
                Theme.ink.opacity(0.38).frame(width: unit * CGFloat(summary.shaky))
            }
        }.frame(height: 4).background(Theme.border).clipShape(Capsule())
            .accessibilityLabel("\(summary.solid) solid, \(summary.shaky) shaky, \(summary.total) topics")
    }
}

struct CheckingBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var trailing = false

    var body: some View {
        Theme.border.frame(width: 120, height: 3)
            .overlay(alignment: .leading) {
                Theme.accent.frame(width: 48)
                    .offset(x: reduceMotion ? 36 : 48 * (trailing ? 2.6 : -1))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 1.1).repeatForever(autoreverses: false),
                               value: trailing)
            }.clipShape(Capsule()).onAppear { trailing = true }.accessibilityHidden(true)
    }
}

extension PracticeVerdict {
    var color: Color {
        switch self {
        case .gotIt: Theme.good
        case .missed: Theme.bad
        case .partly: Theme.amber
        }
    }
}

struct PracticeVerdicts: View {
    @Binding var selection: PracticeVerdict?
    var binary = false

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(PracticeVerdict.allCases.prefix(binary ? 2 : 3).enumerated()), id: \.offset) { index, verdict in
                let selected = selection == verdict
                let key = String(index + 1)
                Button { selection = verdict } label: {
                    HStack(spacing: 6) {
                        Circle().fill(verdict.color).frame(width: 7, height: 7)
                        Text(verdict.rawValue).font(Theme.selectionDetail.weight(selected ? .semibold : .medium))
                        ShortcutKey(text: key)
                    }.padding(.horizontal, 6)
                }.buttonStyle(QuietButtonStyle(color: selected ? verdict.color : Theme.quiet))
                    .background(verdict.color.opacity(selected ? 0.08 : 0), in: RoundedRectangle(cornerRadius: Radius.m))
                    .keyboardShortcut(KeyEquivalent(Character(key)), modifiers: [])
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.accessibilityElement(children: .contain).accessibilityLabel("How did it go")
    }
}
