import LecternCore
import SwiftUI

enum ModuleFileType: Hashable {
    case lecture
    case material(PracticeFile.Kind)

    static let choices: [Self] = [.lecture, .material(.exam), .material(.exercises), .material(.other)]

    var title: String {
        switch self {
        case .lecture: "Lecture"
        case .material(.exam): "Old exam"
        case .material(.exercises): "Exercises"
        case .material(.other): "Background"
        }
    }

    var detail: String {
        switch self {
        case .lecture: "You go through it and make cards"
        case .material(.exam): "Shows what comes up and how"
        case .material(.exercises): "You get the tasks in Practice"
        case .material(.other): "Summaries, mind maps, notes. Lectern reads them for you"
        }
    }
}

extension TopicController {
    func selectType(_ type: ModuleFileType, for file: PracticeFile, app: AppModel) {
        guard !working, !generating, !app.isArchived(moduleID), workspace.files.contains(file) else { return }
        switch type {
        case .lecture: makeLecture(file, app: app)
        case .material(let kind): changePractice(file, to: kind, app: app)
        }
    }
}

struct FileTypeAnchors: PreferenceKey {
    static let defaultValue: [UUID: Anchor<CGRect>] = [:]
    static func reduce(value: inout [UUID: Anchor<CGRect>], nextValue: () -> [UUID: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

struct FileTypeMenu: View {
    let current: PracticeFile.Kind
    let choose: (ModuleFileType?) -> Void
    @State private var keyboardChoice: ModuleFileType?

    var body: some View {
        VStack(spacing: 0) {
            ForEach(ModuleFileType.choices, id: \.self) { type in
                let selected = type == .material(current)
                Button { choose(type) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(type.title)
                            Spacer()
                            if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                        }.font(Theme.question.weight(.semibold)).foregroundStyle(Theme.ink)
                        Text(type.detail).font(Theme.questionDetail).foregroundStyle(Theme.quiet)
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(selected ? Theme.inset : .clear, in: RoundedRectangle(cornerRadius: Radius.m))
                    .contentShape(Rectangle())
                }
                .buttonStyle(InsetRowStyle())
                .overlay {
                    if keyboardChoice == type {
                        RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Theme.ai, lineWidth: 2)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(6).frame(width: 300).panel(padding: 0, stroke: Theme.borderStrong)
        .shadow(color: Theme.shadow.opacity(0.14), radius: 12, y: 8)
        .background(KeyMonitor { event, _ in
            guard Key.modifiers(event).isEmpty else { return false }
            let choice = keyboardChoice ?? .material(current)
            switch event.keyCode {
            case Key.escape: choose(nil)
            case Key.returnKey, Key.enter, Key.space: choose(choice)
            case Key.up, Key.down:
                let choices = ModuleFileType.choices
                guard let index = choices.firstIndex(of: choice) else { return false }
                let step = event.keyCode == Key.up ? -1 : 1
                keyboardChoice = choices[(index + step + choices.count) % choices.count]
            default: return false
            }
            return true
        })
    }
}
