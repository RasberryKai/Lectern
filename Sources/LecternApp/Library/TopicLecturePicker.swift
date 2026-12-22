import LecternCore
import SwiftUI

struct TopicLecturePicker: View {
    @Environment(AppModel.self) private var app
    let controller: TopicController
    @State private var excluded: Set<UUID>

    init(controller: TopicController) {
        self.controller = controller
        _excluded = State(initialValue: controller.workspace.excluded)
    }

    private func impact(_ map: TopicMap?) -> String {
        let before = controller.workspace.excluded
        guard let map, before != excluded else { return "" }
        var result: [String] = []
        let added = before.subtracting(excluded).count
        if !excluded.isSubset(of: before) {
            let removed = map.topics.filter { !$0.hidden }.count - map.leavingOut(excluded).topics.filter { !$0.hidden }.count
            result.append("\(Format.count(removed, "topic")) will go.")
        }
        if added > 0 { result.append("Read \(Format.count(added, "lecture")).") }
        return result.joined(separator: " ")
    }

    var body: some View {
        let active = app.lectureRows(in: controller.moduleID).filter { !$0.isArchived }
        let slots = app.module(controller.moduleID)?.resolvedLectureSlots(for: active.map(\.id)) ?? [:]
        let rows = active.filter { $0.pageCount > 0 }.sorted { slots[$0.id, default: 0] < slots[$1.id, default: 0] }
        let count = rows.filter { !excluded.contains($0.id) }.count
        let map = controller.workspace.map
        GeometryReader { proxy in
            ZStack {
                Theme.dialogScrim.ignoresSafeArea()
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(map == nil ? "Generate topic map" : "Choose lectures").font(Theme.heading(26))
                        Text("Untick what won’t be in your exam. New lectures go in automatically.")
                            .font(Theme.selectionLabel).foregroundStyle(Theme.quiet).frame(minHeight: 20)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 28).padding(.top, 26).padding(.bottom, 14)
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(rows) { row in
                                rowToggle(row, slot: slots[row.id] ?? 0)
                            }
                        }
                    }.frame(maxHeight: CGFloat(rows.count) * 38).padding(.horizontal, 18)
                    HStack(spacing: 10) {
                        Text(count == 0 ? "Choose at least one lecture." : impact(map))
                            .font(Theme.body).frame(maxWidth: .infinity, alignment: .leading)
                        Button("Cancel") { app.choosingTopicLectures = nil }
                            .buttonStyle(SecondaryButtonStyle(size: .lg)).keyboardShortcut(.cancelAction)
                        Button(map == nil ? "Generate from \(Format.count(count, "lecture"))" : "Update topic map") {
                            app.choosingTopicLectures = nil
                            controller.choose(app, excluding: excluded)
                        }.buttonStyle(PrimaryButtonStyle(size: .lg)).keyboardShortcut(.defaultAction)
                            .disabled(count == 0 || controller.working || controller.generating ||
                                      (map != nil && excluded == controller.workspace.excluded))
                    }.padding(.horizontal, 28).padding(.top, 18).padding(.bottom, 24)
                }.frame(width: 560).frame(maxHeight: min(836, proxy.size.height - 64))
                    .panel(padding: 0, stroke: Theme.borderStrong)
                    .shadow(color: Theme.shadow.opacity(0.3), radius: 35, y: 24)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func rowToggle(_ row: LectureRowSummary, slot: Int) -> some View {
        let selected = !excluded.contains(row.id)
        return Toggle(isOn: Binding(get: { selected }, set: { on in
            if on { excluded.remove(row.id) } else { excluded.insert(row.id) }
        })) {
            HStack(spacing: 10) {
                Text(String(format: "%02d", slot)).frame(width: 24, alignment: .leading)
                Text(row.name).font(Theme.selectionLabel.weight(.medium))
                    .foregroundStyle(selected ? Theme.ink : Theme.quiet).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(Format.count(row.pageCount, "slide"))
            }.font(Theme.selectionDetail).monospacedDigit().foregroundStyle(Theme.quiet)
        }.toggleStyle(SelectionCheckbox())
    }
}
