import AppKit
import LecternCore
import SwiftUI

struct ChatSourcesPicker: View {
    private let model: LectureWindowModel?
    private let store: LibraryStore
    private let overviewID: UUID?
    private let onLinked: ((ChatSources) -> Void)?
    @Binding var isPresented: Bool
    @Binding private var allModules: [ChatSourceModule]
    private var catalog: [ChatSourceModule] { allModules.filter { $0.id != overviewID } }
    @State private var selection: ChatSources
    @State private var query = ""
    @State private var expandedModules: Set<UUID> = []
    @State private var archivedExpanded = false
    @State private var rangeAnchor: UUID?
    @State private var loading = true
    @State private var saving = false
    @State private var error: String?
    private let onSaved: () -> Void
    private let onSupportingSelection: ((ChatSources) -> Void)?
    private var isForGeneration: Bool { onSupportingSelection != nil }

    init(model: LectureWindowModel, isPresented: Binding<Bool>, catalog: Binding<[ChatSourceModule]>,
         initialSelection: ChatSources?, onSaved: @escaping () -> Void = {},
         onSupportingSelection: ((ChatSources) -> Void)? = nil) {
        self.model = model
        store = model.app.store
        overviewID = nil
        onLinked = nil
        self._isPresented = isPresented
        self._allModules = catalog
        self._selection = State(initialValue: initialSelection ?? ChatSources())
        self.onSaved = onSaved
        self.onSupportingSelection = onSupportingSelection
    }

    init(store: LibraryStore, overviewID: UUID, isPresented: Binding<Bool>, catalog: Binding<[ChatSourceModule]>,
         initialSelection: ChatSources, onLinked: @escaping (ChatSources) -> Void) {
        self.store = store
        self.overviewID = overviewID
        self.onLinked = onLinked
        model = nil
        onSupportingSelection = nil
        onSaved = {}
        _isPresented = isPresented
        _allModules = catalog
        _selection = State(initialValue: initialSelection)
    }

    private var archivedModules: [ChatSourceModule] { catalog.filter(\.isArchived) }
    private var searchableModules: [ChatSourceModule] {
        guard !query.isEmpty else { return catalog }
        return catalog.filter { module in
            module.name.localizedCaseInsensitiveContains(query)
                || module.lectures.contains { $0.name.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
                sourceList

            Divider()
            footer.padding(.horizontal, 12).padding(.vertical, 9)
        }
        .frame(width: 450, height: 540)
        .background(Theme.surface)
        .task { await loadCatalog() }
    }

    @ViewBuilder
    private var sourceList: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.quiet)
            TextField("Find a module or lecture", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .accessibilityLabel("Find a module or lecture")
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.m))
        .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Theme.border))
        .padding(10)

        if isForGeneration {
            Text("Supporting lectures can clarify material on the selected slides or guide question style.")
                .font(Theme.small).foregroundStyle(Theme.quiet)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.bottom, 10)
        }

        if loading {
            ProgressView("Loading lectures…").font(Theme.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if catalog.isEmpty {
            Text("No lectures are available.").font(Theme.small).foregroundStyle(Theme.quiet)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(searchableModules.filter { !$0.isArchived }) { module in
                        moduleSection(module)
                    }
                    if !archivedModules.isEmpty {
                        archivedSection
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 8)
            }
        }
    }

    private var archivedSection: some View {
        DisclosureGroup(isExpanded: archivedExpansion) {
            ForEach(searchableModules.filter(\.isArchived)) { module in
                moduleSection(module)
            }
        } label: {
            HStack {
                Text("Archived · \(archivedModules.count) modules").font(.system(size: 12.5, weight: .medium))
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 7).padding(.vertical, 5)
    }

    private var archivedExpansion: Binding<Bool> {
        Binding(
            get: { archivedExpanded || (!query.isEmpty && searchableModules.contains(where: \.isArchived)) },
            set: { archivedExpanded = $0 }
        )
    }

    private func moduleSection(_ module: ChatSourceModule) -> some View {
        let isExpanded = expandedModules.contains(module.id) || (!query.isEmpty && searchableModules.contains(where: { $0.id == module.id }))
        let selectable = selectableLectures(in: module)
        let selectedCount = selectable.filter(isSelected).count
        let isAllSelected = !selectable.isEmpty && selectedCount == selectable.count
        let isPartiallySelected = selectedCount > 0 && !isAllSelected
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { toggleExpanded(module.id) } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.quiet)
                        .frame(width: 15, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "Collapse \(module.name)" : "Expand \(module.name)")

                Button { toggleModule(module) } label: {
                    Image(systemName: isAllSelected ? "checkmark.square.fill" : isPartiallySelected ? "minus.square.fill" : "square")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(isAllSelected || isPartiallySelected ? Theme.ai : Theme.borderStrong)
                        .frame(width: 20, height: 24)
                }
                .buttonStyle(.plain)
                .disabled(saving || selectable.isEmpty)
                .accessibilityLabel("Select all lectures in \(module.name)")
                .accessibilityValue(isAllSelected ? "Selected" : isPartiallySelected ? "Partially selected" : "Not selected")
                .accessibilityAddTraits(.isToggle)

                Button { toggleExpanded(module.id) } label: {
                    Text(module.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)

                if module.id == model?.ref.moduleID && !isForGeneration {
                    Text("this lecture, always on").font(.system(size: 10.5)).foregroundStyle(Theme.quiet)
                } else {
                    Text("\(selectedCount) of \(selectable.count)").font(.system(size: 10.5)).foregroundStyle(Theme.quiet)
                }
            }
            .padding(.horizontal, 5).padding(.vertical, 3)

            if isExpanded {
                ForEach(visibleLectures(in: module)) { lecture in
                    lectureRow(lecture, module: module).id(lecture.id)
                }
                if module.plannedLectureCount > (module.lectures.map(\.number).max() ?? 0) {
                    unimportedRow(in: module)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func lectureRow(_ lecture: ChatSourceLecture, module: ChatSourceModule) -> some View {
        let isCurrent = lecture.id == model?.ref.lectureID
        let selectable = canSelect(lecture)
        let chosen = isCurrent ? !isForGeneration : selectable && isSelected(lecture)
        let summary = isCurrent && isForGeneration ? "Primary lecture" : lectureSummary(lecture)
        return HStack(spacing: 0) {
            Button {
                toggleLecture(lecture)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: chosen ? "checkmark.square.fill" : "square")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(chosen ? Theme.ai : Theme.borderStrong)
                        .frame(width: 20, height: 20)
                    Text(String(format: "%02d", lecture.number))
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.quiet)
                        .frame(width: 27, alignment: .leading)
                    Text(lecture.name).font(.system(size: 12.5)).lineLimit(1)
                        .foregroundStyle(Theme.ink)
                    Spacer(minLength: 4)
                    Text(summary)
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(Theme.quiet).lineLimit(1)
                }
                .padding(.leading, 36).padding(.trailing, 5).padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!selectable || saving)
            .accessibilityLabel("\(lecture.name), \(isCurrent && !isForGeneration ? "current lecture, always included" : summary)")
            .accessibilityValue(chosen ? "Selected" : "Not selected")
            .accessibilityAddTraits(.isToggle)
            .help(isCurrent ? (isForGeneration ? "Use the slide checkboxes to choose primary slides." : "The current lecture is always included.") : lecture.name)
        }
    }

    private func visibleLectures(in module: ChatSourceModule) -> [ChatSourceLecture] {
        guard !query.isEmpty, !module.name.localizedCaseInsensitiveContains(query) else { return module.lectures }
        return module.lectures.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private func unimportedRow(in module: ChatSourceModule) -> some View {
        let first = (module.lectures.map(\.number).max() ?? 0) + 1
        let last = module.plannedLectureCount
        let range = first == last ? String(format: "%02d", first) : String(format: "%02d–%02d", first, last)
        return HStack(spacing: 8) {
            Image(systemName: "square.dashed").font(.system(size: 14)).foregroundStyle(Theme.borderStrong).frame(width: 20)
            Text(range).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.quiet).frame(width: 27, alignment: .leading)
            Text("not imported yet").font(.system(size: 11.5)).foregroundStyle(Theme.quiet)
            Spacer()
        }
        .padding(.leading, 36).padding(.trailing, 7).padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private func lectureSummary(_ lecture: ChatSourceLecture) -> String {
        if let legacy = selection.fullLectures[lecture.id], !legacy.includeSlides || legacy.cardIDs != nil {
            return "Limited · reattach to include all"
        }
        let slideText = Format.count(lecture.slideCount, "slide")
        let cards = lecture.approvedCardCount == 0 ? "no approved cards" : Format.count(lecture.approvedCardCount, "approved card")
        let textState = lecture.hasSearchableSlideText == false ? " · no text" : ""
        if isForGeneration, !canSelect(lecture) { return "No readable text or approved cards" }
        return "\(slideText) · \(cards)\(textState)"
    }

    private var selectedLectures: [ChatSourceLecture] {
        let chosen = selection.selectedLectures(in: catalog, excluding: model?.ref.lectureID)
        return isForGeneration ? chosen.filter(canSelect) : chosen
    }

    private var canFinish: Bool { !loading && !saving }

    private var footer: some View {
        let selected = selectedLectures
        return VStack(alignment: .leading, spacing: 7) {
            if let error { Text(error).font(Theme.caption).foregroundStyle(Theme.bad).lineLimit(2) }
            HStack(spacing: 3) {
                Text(Format.count(selected.count, "lecture")).fontWeight(.semibold)
                Spacer(minLength: 4)
                Button {
                    saveSelection()
                } label: {
                    if saving { ProgressView().controlSize(.small).frame(width: 48, height: 25) }
                    else { Text("Done").font(.system(size: 12, weight: .semibold)).frame(minWidth: 48, minHeight: 25) }
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.ink)
                .disabled(!canFinish)
                .keyboardShortcut(.return, modifiers: [])
            }
            HStack(spacing: 3) {
                Text("AI reads slides and approved cards as needed.").font(Theme.caption).foregroundStyle(Theme.quiet)
                Spacer(minLength: 8)
                Text("⇧-click: range").font(.system(size: 10.5)).foregroundStyle(Theme.quiet).fixedSize()
            }
        }
    }

    private func loadCatalog() async {
        do {
            allModules = try await store.chatSourceCatalog()
            if let model { expandedModules = [model.ref.moduleID] }
            loading = false
        } catch {
            self.error = error.localizedDescription
            loading = false
        }
    }

    private func saveSelection() {
        guard canFinish else { return }
        let selected = selectedLectures.filter(canSelect)
        var savedSelection = selection
        let selectedIDs = Set(selected.map(\.id))
        savedSelection.fullLectures = selection.fullLectures.filter { selectedIDs.contains($0.key) }
        savedSelection.lectureIDs = selected.map(\.id)
        savedSelection.wholeModuleIDs = []
        if let onSupportingSelection {
            onSupportingSelection(savedSelection)
            isPresented = false
            return
        }
        if let onLinked {
            onLinked(savedSelection)
            isPresented = false
            return
        }
        guard let model, model.pendingNewChat == nil else { return }
        saving = true
        error = nil
        let chatID = model.displayedChat.id
        let selectionToSave = savedSelection
        Task {
            do {
                try await model.session.setChatSources(selectionToSave, chatID: chatID)
                model.app.scheduleReload()
                onSaved()
                isPresented = false
            } catch {
                self.error = error.localizedDescription
                saving = false
            }
        }
    }

    private func toggleExpanded(_ moduleID: UUID) {
        if expandedModules.contains(moduleID) { expandedModules.remove(moduleID) }
        else { expandedModules.insert(moduleID) }
    }

    private func isSelected(_ lecture: ChatSourceLecture) -> Bool {
        selection.wholeModuleIDs.contains(lecture.moduleID) || selection.lectureIDs.contains(lecture.id)
    }

    private func canSelect(_ lecture: ChatSourceLecture) -> Bool {
        guard lecture.id != model?.ref.lectureID else { return false }
        return lecture.slideCount > 0 || lecture.approvedCardCount > 0
    }

    private func selectableLectures(in module: ChatSourceModule) -> [ChatSourceLecture] {
        module.lectures.filter(canSelect)
    }

    private func toggleModule(_ module: ChatSourceModule) {
        let selectable = selectableLectures(in: module)
        let selectedCount = selectable.filter(isSelected).count
        if !selectable.isEmpty && selectedCount == selectable.count {
            selection.wholeModuleIDs.removeAll { $0 == module.id }
            selection.lectureIDs.removeAll { id in module.lectures.contains(where: { $0.id == id }) }
            for lecture in module.lectures { selection.fullLectures.removeValue(forKey: lecture.id) }
        } else {
            if !selection.wholeModuleIDs.contains(module.id) { selection.wholeModuleIDs.append(module.id) }
            selection.lectureIDs.removeAll { id in module.lectures.contains(where: { $0.id == id }) }
        }
    }

    private func toggleLecture(_ lecture: ChatSourceLecture) {
        if let anchor = rangeAnchor, NSEvent.modifierFlags.contains(.shift) {
            selectRange(from: anchor, through: lecture.id)
        } else {
            setLecture(lecture, selected: !isSelected(lecture))
        }
        rangeAnchor = lecture.id
    }

    private func selectRange(from start: UUID, through end: UUID) {
        let ids = displayedLectureRows.filter(canSelect).map(\.id)
        guard let first = ids.firstIndex(of: start), let last = ids.firstIndex(of: end) else {
            if let lecture = displayedLectureRows.first(where: { $0.id == end }) { setLecture(lecture, selected: true) }
            return
        }
        let low = min(first, last), high = max(first, last)
        let range = Set(ids[low...high])
        for lecture in displayedLectureRows where range.contains(lecture.id) {
            setLecture(lecture, selected: true)
        }
    }

    private var displayedLectureRows: [ChatSourceLecture] {
        catalog.flatMap { module -> [ChatSourceLecture] in
            let visibleModule = module.isArchived
                ? (archivedExpanded || (!query.isEmpty && searchableModules.contains(where: { $0.id == module.id })))
                : (expandedModules.contains(module.id) || (!query.isEmpty && searchableModules.contains(where: { $0.id == module.id })))
            guard visibleModule else { return [] }
            return visibleLectures(in: module)
        }
    }

    private func setLecture(_ lecture: ChatSourceLecture, selected shouldSelect: Bool) {
        if !shouldSelect { selection.fullLectures.removeValue(forKey: lecture.id) }
        let isWholeModule = selection.wholeModuleIDs.contains(lecture.moduleID)
        if isWholeModule {
            guard !shouldSelect else { return }
            selection.wholeModuleIDs.removeAll { $0 == lecture.moduleID }
            guard let module = catalog.first(where: { $0.id == lecture.moduleID }) else { return }
            for sibling in module.lectures where sibling.id != lecture.id && sibling.id != model?.ref.lectureID {
                if !selection.lectureIDs.contains(sibling.id) { selection.lectureIDs.append(sibling.id) }
            }
            selection.lectureIDs.removeAll { $0 == lecture.id }
            return
        }
        if shouldSelect {
            if !selection.lectureIDs.contains(lecture.id) { selection.lectureIDs.append(lecture.id) }
        } else {
            selection.lectureIDs.removeAll { $0 == lecture.id }
        }
    }
}

enum ChatSourceLabel {
    struct Group: Identifiable {
        let id: UUID
        let moduleName: String
        let range: String
    }

    static func groups(_ sources: ChatSources?, catalog: [ChatSourceModule], currentLectureID: UUID?) -> [Group] {
        guard let sources else { return [] }
        let selected = sources.selectedLectures(in: catalog, excluding: currentLectureID)
        let selectedByModule = Dictionary(grouping: selected, by: \.moduleID)
        return catalog.compactMap { module in
            if sources.wholeModuleIDs.contains(module.id) {
                return Group(id: module.id, moduleName: module.name, range: "all lectures")
            }
            guard let lectures = selectedByModule[module.id], !lectures.isEmpty else { return nil }
            return Group(id: module.id, moduleName: module.name, range: ChatSourceLecture.rangeLabel(lectures.map(\.number)))
        }
    }

    static func selection(_ sources: ChatSources?, catalog: [ChatSourceModule], currentLectureID: UUID?) -> String {
        groups(sources, catalog: catalog, currentLectureID: currentLectureID)
            .map { "\($0.moduleName) \($0.range)" }.joined(separator: " · ")
    }

    static func messages(_ lectures: [ChatSourceLecture]) -> String {
        ChatSourceLecture.selectionLabel(lectures)
    }
}
