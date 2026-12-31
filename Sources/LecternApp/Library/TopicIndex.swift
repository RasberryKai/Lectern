import LecternCore
import SwiftUI

struct TopicIndex: View {
    let topics: [TopicMap.Topic]
    let groups: [TopicMap.Group]
    let progress: PracticeProgress
    let targets: [PracticeCatalog.Target]
    let practice: ((PracticeScope) -> Void)?
    let practiceController: TopicController?
    let names: [UUID: String]
    let current: UUID?
    let extra: Int
    @State private var query = ""
    @Binding var open: UUID?
    let choose: (UUID?) -> Void
    @FocusState private var searching: Bool

    var body: some View {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let hits = topics.compactMap { topic -> Hit? in
            func matches(_ text: String) -> Bool { words.allSatisfy { text.localizedStandardContains($0) } }
            if matches(topic.title) { return Hit(topic: topic) }
            let match = topic.visibleSkills.first { matches($0.title) }?.title ??
                topic.lectures.compactMap { names[$0.id] }.first(where: matches)
            return match.map { Hit(topic: topic, subtitle: $0) }
        }
        let showLevels = !progress.levels.isEmpty && words.isEmpty
        VStack(spacing: 0) {
            if let practiceController {
                ModulePracticeAction(queue: practiceController.modulePractice, targets: targets, start: practice, controller: practiceController)
                    .padding(.bottom, 14)
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.quiet)
                TextField("Find a topic, skill or lecture", text: $query)
                    .textFieldStyle(.plain).font(Theme.selectionLabel).focused($searching)
            }.lecternField(height: 34, focus: $searching, accentFocus: true)
                .padding([.top, .horizontal], 1).padding(.bottom, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if showLevels {
                        let total = progress.summary(topics.map(\.id))
                        HStack {
                            Text(groups.isEmpty ? "All topics" : "All themes")
                            Spacer()
                            Text("\(total.solid) / \(total.total) solid").monospacedDigit()
                        }.font(Theme.selectionDetail).foregroundStyle(Theme.quiet)
                            .padding(.horizontal, 12).padding(.bottom, 4)
                    }
                    if groups.isEmpty {
                        if !showLevels && words.isEmpty { heading("All topics") }
                        ForEach(hits) { hit in row(hit) }
                    } else {
                        ForEach(groups) { group in
                            let members = hits.filter { group.topicIDs.contains($0.id) }
                            let expanded = !words.isEmpty || open == group.id
                            if !members.isEmpty {
                                let summary = progress.summary(members.map(\.id))
                                let remaining = summary.taskIDs.subtracting(practiceController?.catalog.completion.finished ?? [])
                                ThemeHeading(name: group.name, summary: summary, showLevels: showLevels, expanded: expanded) {
                                    open = open == group.id ? nil : group.id
                                    query = ""
                                }
                                if expanded {
                                    VStack(spacing: 2) {
                                        if words.isEmpty {
                                            let eligible = targets.filter { group.topicIDs.contains($0.topic) }
                                            Button { practice?(.theme(group.id)) } label: {
                                                HStack(spacing: 8) {
                                                    Image(systemName: "pencil")
                                                    Text("Practice theme").font(Theme.selectionLabel.bold())
                                                    Spacer()
                                                    Text(remaining.isEmpty ? Self.sourceLabel(eligible) : Format.count(remaining.count, "question"))
                                                        .font(Theme.selectionDetail).foregroundStyle(Theme.quiet)
                                                }.padding(.horizontal, 10)
                                            }.buttonStyle(QuietButtonStyle(color: Theme.accentText)).disabled(practice == nil || (remaining.isEmpty && eligible.isEmpty))
                                        }
                                        ForEach(members) { hit in row(hit, group: group.id) }
                                    }.padding(.leading, 8)
                                        .overlay(alignment: .leading) { Rectangle().fill(Theme.borderStrong).frame(width: 1) }
                                        .padding(.leading, 15).padding(.bottom, 6)
                                }
                            }
                        }
                    }
                    if hits.isEmpty && !words.isEmpty {
                        Text("Nothing found.").font(Theme.selectionLabel).foregroundStyle(Theme.quiet).padding(.horizontal, 12)
                    }
                    if extra > 0 && words.isEmpty {
                        heading("Asked, but not in your lectures").padding(.top, 16)
                        ModuleIndexLink(title: Format.count(extra, "question"), current: current == nil) { choose(nil) }
                    }
                }.padding(1)
            }
        }.frame(width: 310)
            .onChange(of: groups.first { group in current.map(group.topicIDs.contains) == true }?.id, initial: true) { _, id in
                if open == nil { open = id }
            }
    }

    static func sourceLabel(_ targets: [PracticeCatalog.Target]) -> String {
        if targets.isEmpty { return "No linked sources" }
        return targets.contains(where: \.hasSlides) ? "AI · cited slides" : "AI · exercises"
    }

    private struct Hit: Identifiable {
        let topic: TopicMap.Topic
        var subtitle: String?
        var id: UUID { topic.id }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(Theme.selectionDetail).foregroundStyle(Theme.quiet).padding(.horizontal, 12).padding(.bottom, 4)
    }

    private func row(_ hit: Hit, group: UUID? = nil) -> some View {
        ModuleIndexLink(title: hit.topic.title, subtitle: hit.subtitle, current: hit.id == current,
                  level: progress.levels[hit.id]) {
            if let group { open = group }
            choose(hit.id)
        }
    }
}

private struct ThemeHeading: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let name: String
    let summary: PracticeProgress.Summary
    let showLevels: Bool
    let expanded: Bool
    let toggle: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: toggle) {
            VStack(spacing: 7) {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").font(Theme.caption.bold()).frame(width: 14)
                        .foregroundStyle(hovered ? Theme.accentText : Theme.quiet)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .animation(reduceMotion ? nil : .timingCurve(0.25, 0.1, 0.25, 1, duration: 0.15), value: expanded)
                    Text(name).font(Theme.topicGroup).multilineTextAlignment(.leading)
                        .foregroundStyle(hovered ? Theme.accentText : Theme.ink).frame(maxWidth: .infinity, alignment: .leading)
                    Text(showLevels ? "\(summary.solid) / \(summary.total)" : "\(summary.total)")
                        .font(Theme.selectionDetail).monospacedDigit().foregroundStyle(Theme.quiet)
                }
                if showLevels { PracticeBar(summary: summary).padding(.leading, 22) }
            }.padding(.leading, 8).padding(.trailing, 12).padding(.vertical, 8).frame(minHeight: 40)
                .background(hovered ? Theme.inset : .clear, in: RoundedRectangle(cornerRadius: Radius.m))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }.accessibilityValue(expanded ? "Expanded" : "Collapsed")
    }
}

struct ModuleIndexLink: View {
    let title: String
    var subtitle: String?
    let current: Bool
    var level: PracticeLevel?
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.selectionLabel.weight(current ? .semibold : .regular))
                    .foregroundStyle(hovered ? Theme.accentText : current ? Theme.ink : Theme.quiet).lineSpacing(2)
                if let subtitle { Text(subtitle).font(Theme.selectionDetail).foregroundStyle(Theme.quiet) }
            }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 10).padding(.trailing, level == nil ? 12 : 34).padding(.vertical, 8)
                .overlay(alignment: .topTrailing) {
                    if let level { PracticeRing(level: level).padding(.top, 11).padding(.trailing, 12) }
                }
                .background(current ? Theme.surface : hovered ? Theme.inset : .clear, in: RoundedRectangle(cornerRadius: Radius.m))
                .overlay(RoundedRectangle(cornerRadius: Radius.m).stroke(current ? Theme.borderStrong : .clear))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }.accessibilityAddTraits(current ? .isSelected : [])
    }
}
