import SwiftUI

enum StudyCardState {
    case new, again, review

    var tint: Color? {
        switch self {
        case .new: Theme.accentText
        case .again: Theme.bad
        case .review: nil
        }
    }

    var stroke: Color { self == .review ? Theme.border : .clear }

    func accessibilityLabel(isSolve: Bool) -> Text {
        if isSolve {
            switch self {
            case .new: Text("Solve card, new")
            case .again: Text("Solve card, again")
            case .review: Text("Solve card, review")
            }
        } else {
            switch self {
            case .new: Text("Flashcard, new")
            case .again: Text("Flashcard, again")
            case .review: Text("Flashcard, review")
            }
        }
    }
}

struct StudyStateGlow: ViewModifier {
    let state: StudyCardState

    func body(content: Content) -> some View {
        content.background {
            if let tint = state.tint {
                RoundedRectangle(cornerRadius: Radius.l)
                    .fill(tint.opacity(0.22))
                    .padding(-2)
                    .blur(radius: 5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}
