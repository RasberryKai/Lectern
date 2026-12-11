import AppKit
import LecternCore
import SwiftUI

struct ChatSourcesPicker: View {
    @Bindable var model: LectureWindowModel
    @Binding var isPresented: Bool
    @Binding var catalog: [ChatSourceModule]
    @State private var selection: ChatSources
    @State private var query = ""
    @State private var expandedModules: Set<UUID> = []
    @State private var archivedExpanded = false
    @State private var rangeAnchor: UUID?
    @State private var hoveredLectureID: UUID?
    @FocusState private var focusedLectureID: UUID?
    @State private var detailLectureID: UUID?
    @State private var pendingScrollToID: UUID?
    @State private var sourceDetails: [UUID: ChatSourceDetail] = [:]
    @State private var loadingDetailIDs: Set<UUID> = []
    @State private var detailErrors: [UUID: String] = [:]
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
        self._isPresented = isPresented
        self._catalog = catalog
        self._selection = State(initialValue: initialSelection ?? ChatSources())
        self.onSaved = onSaved
        self.onSupportingSelection = onSupportingSelection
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
        let compactDetail = detailLecture.map { selection.fullLectures[$0.id] == nil } ?? false
        VStack(spacing: 0) {
            if let lecture = detailLecture {
                fullSourceDetail(lecture)
            } else {
                sourceList
            }

            Divider()
            footer.padding(.horizontal, 12).padding(.vertical, 9)
        }
        .frame(width: 450, height: compactDetail ? 245 : 540)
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
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.border))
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
            ScrollViewReader { proxy in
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
                .onAppear {
                    guard let pendingScrollToID else { return }
                    DispatchQueue.main.async {
                        proxy.scrollTo(pendingScrollToID, anchor: .center)
                        self.pendingScrollToID = nil
                    }
                }
            }
        }
    }

    private var detailLecture: ChatSourceLecture? {
        guard let detailLectureID else { return nil }
        return catalog.lazy.flatMap(\.lectures).first { $0.id == detailLectureID }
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

                if module.id == model.ref.moduleID && !isForGeneration {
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
        let isCurrent = lecture.id == model.ref.lectureID
        let selectable = canSelect(lecture)
        let chosen = isCurrent ? !isForGeneration : selectable && isSelected(lecture)
        let summary = isCurrent && isForGeneration ? "Primary lecture" : lectureSummary(lecture)
        let isFull = selection.fullLectures[lecture.id] != nil
        let showsDetailButton = !isCurrent && selectable &&
            (hoveredLectureID == lecture.id || focusedLectureID == lecture.id || isFull)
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
                        .font(.system(size: 10.5, weight: isFull ? .medium : .regular))
                        .foregroundStyle(isFull ? Theme.aiStrong : Theme.quiet).lineLimit(1)
                }
                .padding(.leading, 36).padding(.trailing, 5).padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!selectable || saving)
            .accessibilityLabel("\(lecture.name), \(isCurrent && !isForGeneration ? "current lecture, always included" : summary)")
            .accessibilityValue(chosen ? "Selected" : "Not selected")
            .accessibilityAddTraits(.isToggle)
            .accessibilityAction(named: Text("Configure full source")) { openDetail(lecture) }
            .help(isCurrent ? (isForGeneration ? "Use the slide checkboxes to choose primary slides." : "The current lecture is always included.") : lecture.name)

            if !isCurrent {
                Button {
                    openDetail(lecture)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.quiet)
                        .frame(width: 24, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(showsDetailButton ? 1 : 0)
                .disabled(!selectable || saving)
                .focused($focusedLectureID, equals: lecture.id)
                .accessibilityHidden(!selectable)
                .accessibilityLabel("Configure full source for \(lecture.name)")
                .help("Choose which content to read in full")
            }
        }
        .onHover { hovering in
            if hovering { hoveredLectureID = lecture.id }
            else if hoveredLectureID == lecture.id { hoveredLectureID = nil }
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
        if selection.fullLectures[lecture.id] != nil {
            if let detail = sourceDetails[lecture.id], let full = selection.fullLectures[lecture.id] {
                let slides = full.includeSlides ? detail.slideCount : 0
                let cards = selectedCardCount(in: detail, lectureID: lecture.id)
                return "in full · \(slides) slides · \(cards) cards"
            }
            return "in full · loading details…"
        }
        let slideText = "\(lecture.slideCount) slides"
        let cards = lecture.approvedCardCount == 0 ? "no approved cards" : "\(lecture.approvedCardCount) approved cards"
        let textState = lecture.hasSearchableSlideText == false ? " · no text" : ""
        if isForGeneration, !canSelect(lecture) { return "No readable text or approved cards" }
        return "\(slideText) · \(cards)\(textState)"
    }

    private var selectedLectures: [ChatSourceLecture] {
        let chosen = selection.selectedLectures(in: catalog, excluding: model.ref.lectureID)
        return isForGeneration ? chosen.filter(canSelect) : chosen
    }

    private var fullLectureIDs: Set<UUID> {
        let selectedIDs = Set(selectedLectures.map(\.id))
        return Set(selection.fullLectures.keys).intersection(selectedIDs)
    }

    private var fullTokenEstimate: Int {
        fullLectureIDs.reduce(0) { total, id in
            guard let detail = sourceDetails[id], let full = selection.fullLectures[id] else { return total }
            return total + detail.estimatedTokens(for: full)
        }
    }

    private var hasPendingFullEstimates: Bool {
        fullLectureIDs.contains { sourceDetails[$0] == nil }
    }

    private var isOverTokenLimit: Bool {
        fullTokenEstimate > ChatSourceFullSelection.tokenLimit
    }

    private var canFinish: Bool {
        !loading && !saving && !hasPendingFullEstimates && !isOverTokenLimit
    }

    private func fullSourceDetail(_ lecture: ChatSourceLecture) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Button {
                detailLectureID = nil
            } label: {
                Label("Sources", systemImage: "chevron.left")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(LinkButtonStyle(color: Theme.quiet))
            .accessibilityLabel("Back to Sources")

            VStack(alignment: .leading, spacing: 3) {
                Text(String(format: "%02d · %@", lecture.number, lecture.name))
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
                    .lineLimit(2)
                Text("\(lecture.moduleName) · \(Format.count(lecture.slideCount, "slide")) · \(Format.count(lecture.approvedCardCount, "approved card"))")
                    .font(Theme.caption).foregroundStyle(Theme.quiet)
                    .lineLimit(1)
            }

            Divider()
            readInFullControl(lecture)

            if selection.fullLectures[lecture.id] != nil {
                if let detail = sourceDetails[lecture.id] {
                    ScrollView {
                        fullSelectionControls(lecture, detail: detail)
                    }
                } else if let detailError = detailErrors[lecture.id] {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(detailError).font(Theme.small).foregroundStyle(Theme.bad)
                        Button("Try again") { Task { await loadDetail(lecture) } }
                            .buttonStyle(LinkButtonStyle(color: Theme.aiStrong))
                    }
                    .padding(11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.badWash, in: RoundedRectangle(cornerRadius: 9))
                    Spacer(minLength: 0)
                } else {
                    ProgressView("Calculating full source…")
                        .font(Theme.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)
    }

    private func readInFullControl(_ lecture: ChatSourceLecture) -> some View {
        let enabled = selection.fullLectures[lecture.id] != nil
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Read in full").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink)
                Text(isForGeneration
                     ? "Off uses the usual automatic source excerpts. On sends the content you tick below."
                     : "Off lets chat search this lecture. On sends the content you tick below.")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Toggle("Read in full", isOn: Binding(
                get: { enabled },
                set: { setFullMode($0, for: lecture) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityLabel("Read \(lecture.name) in full")
        }
        .padding(11)
        .background(Theme.inset, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.border))
    }

    @ViewBuilder
    private func fullSelectionControls(_ lecture: ChatSourceLecture, detail: ChatSourceDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                updateFullSelection(for: lecture.id) { $0.includeSlides.toggle() }
            } label: {
                HStack(spacing: 8) {
                    selectionMark(selected: selection.fullLectures[lecture.id]?.includeSlides == true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Slide text and notes").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.ink)
                        Text("\(detail.slideCount) slides · \(Format.count(detail.slideTokens, "token"))")
                            .font(.system(size: 10.5)).foregroundStyle(Theme.quiet)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Include all \(detail.slideCount) slides and notes")
            .accessibilityValue(selection.fullLectures[lecture.id]?.includeSlides == true ? "Selected" : "Not selected")
            .accessibilityAddTraits(.isToggle)

            Divider()

            HStack(spacing: 8) {
                Button {
                    toggleAllCards(for: lecture.id, detail: detail)
                } label: {
                    selectionMark(selected: !detail.cards.isEmpty && selectedCardCount(in: detail, lectureID: lecture.id) == detail.cards.count,
                                  partial: selectedCardCount(in: detail, lectureID: lecture.id) > 0
                                    && selectedCardCount(in: detail, lectureID: lecture.id) < detail.cards.count)
                }
                .buttonStyle(.plain)
                .disabled(detail.cards.isEmpty)
                .accessibilityLabel("Select all approved cards")
                .accessibilityValue(cardSelectionDescription(in: detail, lectureID: lecture.id))
                .accessibilityAddTraits(.isToggle)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Approved cards").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.ink)
                    Text("\(selectedCardCount(in: detail, lectureID: lecture.id)) of \(detail.cards.count) · \(Format.count(detail.cardTokens(for: selection.fullLectures[lecture.id] ?? ChatSourceFullSelection()), "token"))")
                        .font(.system(size: 10.5)).foregroundStyle(Theme.quiet)
                }
                Spacer()
            }

            if detail.cards.isEmpty {
                Text("No approved cards in this lecture.")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.quiet)
                    .padding(.leading, 28).padding(.vertical, 4)
            } else {
                ForEach(detail.cards) { card in
                    cardRow(card, lectureID: lecture.id, detail: detail)
                }
            }
        }
        .padding(11)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.border))
    }

    private func cardRow(_ card: ChatSourceCardOption, lectureID: UUID, detail: ChatSourceDetail) -> some View {
        let selection = self.selection.fullLectures[lectureID] ?? ChatSourceFullSelection()
        let isSelected = selection.cardIDs?.contains(card.id) ?? true
        return Button {
            toggleCard(card.id, for: lectureID, detail: detail)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                selectionMark(selected: isSelected)
                Text(String(format: "%02d", card.number))
                    .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Theme.quiet)
                    .frame(width: 22, alignment: .leading).padding(.top, 1)
                Text(card.front)
                    .font(.system(size: 11.5)).foregroundStyle(Theme.ink)
                    .lineLimit(2).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 28).padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Approved card \(card.number): \(card.front)")
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(.isToggle)
    }

    private func selectionMark(selected: Bool, partial: Bool = false) -> some View {
        Image(systemName: selected ? "checkmark.square.fill" : partial ? "minus.square.fill" : "square")
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(selected || partial ? Theme.ai : Theme.borderStrong)
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)
    }

    private func selectedCardCount(in detail: ChatSourceDetail, lectureID: UUID) -> Int {
        guard let full = selection.fullLectures[lectureID] else { return 0 }
        return detail.cards.filter { full.cardIDs?.contains($0.id) ?? true }.count
    }

    private func cardSelectionDescription(in detail: ChatSourceDetail, lectureID: UUID) -> String {
        let count = selectedCardCount(in: detail, lectureID: lectureID)
        if count == 0 { return "None selected" }
        if count == detail.cards.count { return "All selected" }
        return "\(count) of \(detail.cards.count) selected"
    }

    private var tokenBudgetSummary: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.amber)
            Text("Over by \(Format.count(fullTokenEstimate - ChatSourceFullSelection.tokenLimit, "token")). Remove some full content to continue.")
                .foregroundStyle(Theme.amber)
            Spacer(minLength: 0)
        }
        .font(.system(size: 10.5, weight: .medium))
        .padding(.horizontal, 9).padding(.vertical, 7)
        .background(Theme.amberWash, in: RoundedRectangle(cornerRadius: 7))
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        let selected = selectedLectures
        let slides = selected.reduce(0) { $0 + $1.slideCount }
        let cards = selected.reduce(0) { $0 + $1.approvedCardCount }
        return VStack(alignment: .leading, spacing: 7) {
            if let error { Text(error).font(Theme.caption).foregroundStyle(Theme.bad).lineLimit(2) }
            if let lecture = detailLecture {
                if isOverTokenLimit { tokenBudgetSummary }
                HStack {
                    if let detail = sourceDetails[lecture.id], let full = selection.fullLectures[lecture.id] {
                        let unit = isForGeneration ? "request" : "message"
                        Text("≈ \(Format.count(detail.estimatedTokens(for: full), "token")) per \(unit)")
                            .font(.system(size: 11.5)).foregroundStyle(Theme.quiet)
                    }
                    Spacer(minLength: 0)
                    Button("Done") { detailLectureID = nil }
                        .buttonStyle(.borderedProminent).tint(Theme.ink)
                        .keyboardShortcut(.return, modifiers: [])
                }
            } else {
                HStack(spacing: 3) {
                    Text(Format.count(selected.count, "lecture")).fontWeight(.semibold)
                    if !fullLectureIDs.isEmpty {
                        Text("· \(fullLectureIDs.count) full · \(Format.count(fullTokenEstimate, "token")) / 40,000")
                            .font(.system(size: 10.5, weight: isOverTokenLimit ? .semibold : .regular))
                            .foregroundStyle(isOverTokenLimit ? Theme.amber : Theme.quiet)
                            .lineLimit(1)
                    }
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
                    Text("· \(slides) slides · \(cards) approved cards").foregroundStyle(Theme.quiet)
                    Spacer(minLength: 8)
                    Text("⇧-click: range").font(.system(size: 10.5)).foregroundStyle(Theme.quiet).fixedSize()
                }
                if hasPendingFullEstimates {
                    Text("Calculating full source token estimate…")
                        .font(.system(size: 10.5)).foregroundStyle(Theme.quiet)
                } else if isOverTokenLimit {
                    tokenBudgetSummary
                }
            }
        }
    }

    private func loadCatalog() async {
        do {
            catalog = try await model.app.store.chatSourceCatalog()
            expandedModules = [model.ref.moduleID]
            loading = false
            for lecture in selectedLectures where selection.fullLectures[lecture.id] != nil {
                await loadDetail(lecture)
            }
        } catch {
            self.error = error.localizedDescription
            loading = false
        }
    }

    private func openDetail(_ lecture: ChatSourceLecture) {
        guard canSelect(lecture), !saving else { return }
        pendingScrollToID = lecture.id
        detailLectureID = lecture.id
        if selection.fullLectures[lecture.id] != nil {
            Task { await loadDetail(lecture) }
        }
    }

    private func loadDetail(_ lecture: ChatSourceLecture) async {
        guard sourceDetails[lecture.id] == nil, !loadingDetailIDs.contains(lecture.id) else { return }
        loadingDetailIDs.insert(lecture.id)
        detailErrors.removeValue(forKey: lecture.id)
        defer { loadingDetailIDs.remove(lecture.id) }
        do {
            sourceDetails[lecture.id] = try await model.app.store.chatSourceDetail(lecture)
        } catch {
            detailErrors[lecture.id] = error.localizedDescription
        }
    }

    private func setFullMode(_ enabled: Bool, for lecture: ChatSourceLecture) {
        if enabled {
            if !isSelected(lecture) { setLecture(lecture, selected: true) }
            // A new full selection starts with all available content checked.
            selection.fullLectures[lecture.id] = ChatSourceFullSelection(includeSlides: true, cardIDs: nil)
            Task { await loadDetail(lecture) }
        } else {
            selection.fullLectures.removeValue(forKey: lecture.id)
        }
    }

    private func updateFullSelection(for lectureID: UUID, _ update: (inout ChatSourceFullSelection) -> Void) {
        guard var full = selection.fullLectures[lectureID] else { return }
        update(&full)
        selection.fullLectures[lectureID] = full
    }

    private func toggleAllCards(for lectureID: UUID, detail: ChatSourceDetail) {
        let allIDs = Set(detail.cards.map(\.id))
        guard !allIDs.isEmpty else { return }
        updateFullSelection(for: lectureID) { full in
            let selectedIDs = (full.cardIDs ?? allIDs).intersection(allIDs)
            full.cardIDs = selectedIDs == allIDs ? [] : nil
        }
    }

    private func toggleCard(_ cardID: UUID, for lectureID: UUID, detail: ChatSourceDetail) {
        let allIDs = Set(detail.cards.map(\.id))
        updateFullSelection(for: lectureID) { full in
            var selectedIDs = (full.cardIDs ?? allIDs).intersection(allIDs)
            if selectedIDs.contains(cardID) { selectedIDs.remove(cardID) }
            else { selectedIDs.insert(cardID) }
            full.cardIDs = selectedIDs == allIDs ? nil : selectedIDs
        }
    }

    private func saveSelection() {
        guard canFinish else { return }
        let selected = selectedLectures
        var savedSelection = selection
        let selectedIDs = Set(selected.map(\.id))
        savedSelection.fullLectures = selection.fullLectures.filter { selectedIDs.contains($0.key) }
        if let onSupportingSelection {
            savedSelection.lectureIDs = selected.map(\.id)
            savedSelection.wholeModuleIDs = []
            onSupportingSelection(savedSelection)
            isPresented = false
            return
        }
        guard model.pendingNewChat == nil else { return }
        saving = true
        error = nil
        let chatID = model.displayedChat.id
        let selectionToSave = savedSelection
        Task {
            do {
                let searchLectures = selected.filter { selectionToSave.fullLectures[$0.id] == nil }
                try await model.app.store.prepareChatSources(searchLectures)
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
        guard lecture.id != model.ref.lectureID else { return false }
        return !isForGeneration || lecture.hasSearchableSlideText != false || lecture.approvedCardCount > 0
    }

    private func selectableLectures(in module: ChatSourceModule) -> [ChatSourceLecture] {
        isForGeneration ? module.lectures.filter(canSelect) : module.lectures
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
            for sibling in module.lectures where sibling.id != lecture.id && sibling.id != model.ref.lectureID {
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

    static func groups(_ sources: ChatSources?, catalog: [ChatSourceModule], currentLectureID: UUID) -> [Group] {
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

    static func selection(_ sources: ChatSources?, catalog: [ChatSourceModule], currentLectureID: UUID) -> String {
        groups(sources, catalog: catalog, currentLectureID: currentLectureID)
            .map { "\($0.moduleName) \($0.range)" }.joined(separator: " · ")
    }

    static func messages(_ lectures: [ChatSourceLecture]) -> String {
        ChatSourceLecture.selectionLabel(lectures)
    }
}
