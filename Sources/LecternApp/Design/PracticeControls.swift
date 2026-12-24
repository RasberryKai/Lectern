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
    var fullWidth = false

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width * 0.4
            Theme.border.overlay(alignment: .leading) {
                Theme.accent.frame(width: width)
                    .offset(x: width * (reduceMotion ? 0.75 : trailing ? 2.6 : -1))
                    .animation(reduceMotion ? nil : .timingCurve(0.42, 0, 0.58, 1, duration: 1.1)
                        .repeatForever(autoreverses: false), value: trailing)
            }
        }.frame(width: fullWidth ? nil : 120, height: 3).clipShape(Capsule())
            .onAppear { trailing = true }.accessibilityHidden(true)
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

struct PracticeGradeButton: View {
    let verdict: PracticeVerdict
    let selected: Bool
    var compact = false
    let action: () -> Void

    var body: some View {
        let key = verdict == .gotIt ? "1" : "2"
        Button(action: action) {
            HStack(spacing: compact ? 6 : 7) {
                Circle().fill(verdict.color).frame(width: 8, height: 8)
                Text(verdict.rawValue).fontWeight(!compact || selected ? .semibold : .medium)
                if !compact {
                    if selected { ShortcutKey(text: "↩") }
                    ShortcutKey(text: key)
                }
            }.padding(.horizontal, compact ? -2 : -3)
        }.buttonStyle(SecondaryButtonStyle(size: compact ? .md : .lg))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Theme.ink, lineWidth: 1.5)
                }
            }.accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct PracticePartBadge: View {
    let letter: String
    let verdict: PracticeVerdict?
    var current = false
    var description: String

    private var wash: Color {
        switch verdict {
        case .gotIt: Theme.goodWash
        case .missed: Theme.badWash
        case .partly: Theme.amberWash
        case nil: .clear
        }
    }

    var body: some View {
        Text(verbatim: letter).font(Theme.heading(12.5, weight: .semibold))
            .foregroundStyle(verdict?.color ?? (current ? Theme.ink : Theme.quiet))
            .frame(width: 26, height: 26)
            .background(wash, in: RoundedRectangle(cornerRadius: Radius.m))
            .overlay {
                if current || verdict == nil {
                    RoundedRectangle(cornerRadius: Radius.m)
                        .strokeBorder(current ? Theme.ink : Theme.border, lineWidth: current ? 1.5 : 1)
                }
            }.accessibilityLabel(description + (current ? ", current" : ""))
    }
}

struct PracticeTool: View {
    let title: String
    var key: String?
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                if let key { ShortcutKey(text: key) }
            }.font(Theme.body).foregroundStyle(hover ? Theme.ink : Theme.quiet).padding(.vertical, 4)
        }.buttonStyle(.plain).onHover { hover = $0 }
    }
}

struct PracticeProgressTrack: View {
    let fraction: Double
    var recap = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        GeometryReader { proxy in
            Theme.border.overlay(alignment: .leading) {
                (recap ? Theme.ink : Theme.accentText)
                    .frame(width: proxy.size.width * min(1, max(0, fraction)))
                    .animation(reduced || recap ? nil : .timingCurve(0, 0, 0.58, 1, duration: 0.15), value: fraction)
            }
        }.frame(height: recap ? 6 : 4).clipShape(Capsule())
            .accessibilityLabel(recap ? "Solid skills" : "Progress")
            .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
    }
}
