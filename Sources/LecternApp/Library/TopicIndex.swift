import LecternCore
import SwiftUI

struct TopicIndex: View {
    let topics: [TopicMap.Topic]
    let groups: [TopicMap.Group]
    let focus: [TopicMap.Topic]
    let names: [UUID: String]
    let current: UUID?
    let extra: Int
    let choose: (UUID?) -> Void
    @State private var query = ""
    @State private var open: UUID?
    @State private var focusedRow = true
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
        let showFocus = !focus.isEmpty && words.isEmpty
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.quiet)
                TextField("Find a topic, skill or lecture", text: $query)
                    .textFieldStyle(.plain).font(Theme.selectionLabel).focused($searching)
            }.lecternField(height: 34, focus: $searching, accentFocus: true)
                .padding([.top, .horizontal], 1).padding(.bottom, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if showFocus {
                        heading("Focus next")
                        ForEach(focus) { topic in row(Hit(topic: topic), focus: true) }
                        heading(groups.isEmpty ? "All topics" : "All themes").padding(.top, 16)
                    }
                    if groups.isEmpty {
                        if !showFocus && words.isEmpty { heading("All topics") }
                        ForEach(hits) { hit in row(hit) }
                    } else {
                        ForEach(groups) { group in
                            let members = hits.filter { group.topicIDs.contains($0.id) }
                            let expanded = !words.isEmpty || open == group.id
                            if !members.isEmpty {
                                ThemeHeading(name: group.name, count: members.count, expanded: expanded) {
                                    open = open == group.id ? nil : group.id
                                    query = ""
                                }
                                if expanded {
                                    VStack(spacing: 2) {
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
                        TopicLink(title: Format.count(extra, "question"), current: current == nil) { choose(nil) }
                    }
                }.padding(1)
            }
        }.frame(width: 310)
            .onChange(of: groups.first { group in current.map(group.topicIDs.contains) == true }?.id, initial: true) { _, id in
                if !focusedRow || !focus.contains(where: { $0.id == current }) { open = id }
            }
    }

    private struct Hit: Identifiable {
        let topic: TopicMap.Topic
        var subtitle: String?
        var id: UUID { topic.id }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(Theme.selectionDetail).foregroundStyle(Theme.quiet).padding(.horizontal, 12).padding(.bottom, 4)
    }

    private func row(_ hit: Hit, focus: Bool = false, group: UUID? = nil) -> some View {
        let inFocus = focusedRow && query.isEmpty && self.focus.contains { $0.id == current }
        return TopicLink(title: hit.topic.title, subtitle: hit.subtitle, current: hit.id == current && focus == inFocus,
                         focus: focus) {
            focusedRow = focus
            if let group { open = group }
            choose(hit.id)
        }
    }
}

private struct ThemeHeading: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let name: String
    let count: Int
    let expanded: Bool
    let toggle: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right").font(Theme.caption.bold()).frame(width: 14)
                    .foregroundStyle(hovered ? Theme.accentText : Theme.quiet)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .animation(reduceMotion ? nil : .timingCurve(0.25, 0.1, 0.25, 1, duration: 0.15), value: expanded)
                Text(name).font(Theme.topicGroup).multilineTextAlignment(.leading)
                    .foregroundStyle(hovered ? Theme.accentText : Theme.ink).frame(maxWidth: .infinity, alignment: .leading)
                Text("\(count)").font(Theme.selectionDetail).monospacedDigit().foregroundStyle(Theme.quiet)
            }.padding(.leading, 8).padding(.trailing, 12).padding(.vertical, 8).frame(minHeight: 40)
                .background(hovered ? Theme.inset : .clear, in: RoundedRectangle(cornerRadius: Radius.m))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }.accessibilityValue(expanded ? "Expanded" : "Collapsed")
    }
}

private struct TopicLink: View {
    let title: String
    var subtitle: String?
    let current: Bool
    var focus = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.selectionLabel.weight(current ? .semibold : .regular))
                    .foregroundStyle(hovered ? Theme.accentText : current ? Theme.ink : Theme.quiet).lineSpacing(2)
                if let subtitle { Text(subtitle).font(Theme.selectionDetail).foregroundStyle(Theme.quiet) }
            }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, focus ? 12 : 10).padding(.trailing, 12).padding(.vertical, 8)
                .background(current ? Theme.surface : hovered ? Theme.inset : .clear, in: RoundedRectangle(cornerRadius: Radius.m))
                .overlay(RoundedRectangle(cornerRadius: Radius.m).stroke(current ? Theme.borderStrong : .clear))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }.accessibilityAddTraits(current ? .isSelected : [])
    }
}
