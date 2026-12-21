import LecternCore
import SwiftUI

// MARK: - Shared chat card chrome

private struct ChatChangeCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.l)
        VStack(alignment: .leading, spacing: 0) { content }
            .background(Theme.surface, in: shape)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Theme.borderStrong).allowsHitTesting(false))
    }
}

private struct ChatChangeHeader<Title: View>: View {
    var reason: String? = nil
    @ViewBuilder var title: Title

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Theme.ink)
                .frame(width: 7, height: 7)
                .padding(.top, 5)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                title.font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink)
                if let reason, !reason.isEmpty {
                    Text(reason).font(Theme.small).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .chatChangeSection()
    }
}

struct ChatChangeDivider: View {
    var body: some View { Rectangle().fill(Theme.border).frame(height: 1).accessibilityHidden(true) }
}

extension View {
    func chatChangeSection() -> some View {
        frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 10)
    }
}

private struct ChatChangeButtons<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ChatChangeDivider()
        ChatChipFlow(horizontalSpacing: 12, verticalSpacing: 7) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
    }
}

/// Wrap chat controls at narrow sidebar widths.
struct ChatChipFlow: Layout {
    var horizontalSpacing: CGFloat = 7
    var verticalSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrange(width: bounds.width, subviews: subviews)
        for (subview, frame) in zip(subviews, layout.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var rowStart = 0
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        func centerRow() {
            for index in rowStart..<frames.count {
                frames[index].origin.y += (rowHeight - frames[index].height) / 2
            }
        }
        for subview in subviews {
            let ideal = subview.sizeThatFits(.unspecified)
            let size = ideal.width > width ? subview.sizeThatFits(ProposedViewSize(width: width, height: nil)) : ideal
            if x > 0, x + size.width > width {
                centerRow()
                rowStart = frames.count
                y += rowHeight + verticalSpacing
                x = 0
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        centerRow()
        return (CGSize(width: usedWidth, height: y + rowHeight), frames)
    }
}

private struct ChatChangeWarning: View {
    let text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "circle.fill").font(.system(size: 6)).accessibilityHidden(true)
            Text(text).font(Theme.small).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Theme.amber)
    }
}

private struct ChatCardChip: View {
    let model: LectureWindowModel
    let cardID: UUID
    let number: Int

    var body: some View {
        if model.cardNumbers[cardID] != nil {
            Button { model.openChatCard(cardID) } label: { badge }
                .buttonStyle(.plain)
                .accessibilityLabel("Open card \(number)")
                .help("Open card \(number)")
        } else {
            badge.accessibilityLabel("Card \(number)")
        }
    }

    private var badge: some View {
        Tag("C\(number)", tone: .ai, shape: .square)
    }
}

private func chatCardNumber(_ id: UUID, job: Job?, model: LectureWindowModel) -> Int? {
    let frozen = job?.chatCitationCardIDs ?? job?.chatCardVersions?.map(\.cardID)
    return frozen?.firstIndex(of: id).map { $0 + 1 } ?? model.cardNumbers[id]
}

private struct ChatChangeReceipt<Content: View>: View {
    var symbol = "checkmark"
    @ViewBuilder var content: Content

    var body: some View {
        ChatChipFlow {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).accessibilityHidden(true)
            content
        }
        .font(Theme.small)
        .foregroundStyle(Theme.quiet)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ChatChangeChevron: View {
    let expanded: Bool
    var body: some View {
        Image(systemName: expanded ? "chevron.down" : "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(Theme.faint)
            .frame(width: 16, height: 16)
            .accessibilityHidden(true)
    }
}

struct ChatAddedCardsReceipt: View {
    let model: LectureWindowModel
    let messageID: UUID
    let cardIDs: [UUID]
    let job: Job?
    @State private var showsSkips = false

    var body: some View {
        let numbers = model.cardNumbers
        let live = cardIDs.filter { numbers[$0] != nil }
        let skipped = job?.creationSkips ?? []
        if let first = live.first {
            Banner(.good, title: "Added \(Format.count(cardIDs.count, "card"))", message: summary(skipped)) {
                HStack(spacing: 4) {
                    ForEach(live.count > 4 ? Array(live.prefix(3)) : live, id: \.self) { id in
                        if let number = numbers[id] { ChatCardChip(model: model, cardID: id, number: number) }
                    }
                    if live.count > 4, let last = live.last, let number = numbers[last] {
                        Text("… C\(number)").font(Theme.caption).foregroundStyle(Theme.quiet)
                    }
                }
                HStack(spacing: 10) {
                    Button("Review them") { model.showReviewCard(first) }.buttonStyle(SecondaryButtonStyle(size: .sm))
                    Button("Undo") { Task { await model.dispatch(.undoCreation(messageID: messageID)) } }
                        .buttonStyle(QuietButtonStyle(color: Theme.ink, size: .sm))
                        .disabled(model.readOnly || live.count != cardIDs.count)
                    if !skipped.isEmpty {
                        Button("Why skipped?") { showsSkips.toggle() }.buttonStyle(LinkButtonStyle(size: .sm))
                    }
                }.padding(.top, 4)
                if showsSkips {
                    ForEach(skipped.indices, id: \.self) { i in
                        Text("Slide \(skipped[i].slide) · \(skipped[i].reason)").font(Theme.small)
                    }
                }
            }
        } else {
            Text("Cards removed").font(Theme.small).foregroundStyle(Theme.quiet)
        }
    }

    private func summary(_ skipped: [SkippedSlide]) -> String {
        let origin = job.map { "From \(model.runOrigin($0)), in Just added." } ?? "In Just added."
        return skipped.isEmpty ? origin : origin + " \(Format.count(skipped.count, "slide")) skipped."
    }
}

// MARK: - Edits and replacements

struct ChatEditBlock: View {
    let model: LectureWindowModel
    let job: Job
    let folded: Bool
    @State private var showsHistory = false
    @State private var showsConflictedEdits = false
    @State private var resolving = false

    var body: some View {
        let diffs = model.chatEditDiffs(job)
        let pending = model.chatEditPending(job)
        let undone = job.chatEditsUndoneAt != nil
        let dismissed = job.chatEditDisposition == .dismissed
        let compact = !pending && (folded || undone || dismissed)

        if compact {
            receipt(diffs: diffs, undone: undone, dismissed: dismissed)
            if showsHistory && !diffs.isEmpty {
                details(diffs: diffs, pending: false, showsReceiptActions: false)
            }
        } else {
            details(diffs: diffs, pending: pending, showsReceiptActions: !pending)
        }
    }

    private var reviewStatus: String? {
        let changes = job.chatEditUndo ?? []
        if changes.contains(where: { ($0.appliedVerdict ?? .unreviewed).isAwaitingReview }) { return "to review" }
        if model.chatEditHasFlipReplacement(job) && !changes.isEmpty { return "approved" }
        return nil
    }

    private var canShowUndo: Bool {
        job.chatEditsUndoneAt == nil && job.chatEditUndo?.isEmpty == false
    }

    private var undo: some View {
        Button("Undo") { perform { await model.undoChatEdits(jobID: job.id) } }
            .buttonStyle(QuietButtonStyle(color: Theme.ink, size: .sm))
            .disabled(resolving || model.readOnly || (job.studyEditTarget == nil && !model.lecture.canUndoChatEdits(jobID: job.id)))
    }

    private func receipt(diffs: [ChatEditDiff], undone: Bool, dismissed: Bool) -> some View {
        ChatChangeReceipt(symbol: undone ? "arrow.uturn.backward" : dismissed ? "xmark" : "checkmark") {
            if undone || dismissed {
                Text(undone ? "Changes undone" : "Dismissed changes").fontWeight(.semibold)
            } else {
                if let diff = diffs.first, diffs.count == 1, diff.replacement != nil {
                    Text("Turned").fontWeight(.semibold)
                    chip(diff)
                    Text("into a solve card").fontWeight(.semibold)
                } else {
                    Text(diffs.count > 1 ? "Edited \(Format.count(diffs.count, "card"))" : "Edited")
                        .fontWeight(.semibold)
                    ForEach(diffs) { diff in chip(diff) }
                    if let diff = diffs.first, diffs.count == 1, let caseLabel = caseLabel(diff) {
                        Text(caseLabel).fontWeight(.semibold)
                    }
                }
                if let reviewStatus { Text("· \(reviewStatus)") }
                if canShowUndo { undo }
            }
            if !diffs.isEmpty {
                Button { showsHistory.toggle() } label: {
                    ChatChangeChevron(expanded: showsHistory)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showsHistory ? "Hide card changes" : "Show card changes")
            }
        }
    }

    private func details(diffs: [ChatEditDiff], pending: Bool, showsReceiptActions: Bool) -> some View {
        let conflict = pending && model.chatEditConflicted(job)
        let preventsApply = conflict && (model.chatEditHasCaseConflict(job) || model.chatEditHasFlipReplacement(job)
                                        || diffs.contains { !$0.isAvailable })
        let canInspectConflict = conflict && !preventsApply

        return ChatChangeCard {
            ChatChangeHeader {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if diffs.count == 1, let diff = diffs.first {
                        title(diff, pending: pending)
                    } else {
                        Text(pending ? "Edit \(Format.count(diffs.count, "card"))?" : "Edited \(Format.count(diffs.count, "card"))")
                    }
                    if canInspectConflict {
                        Spacer(minLength: 0)
                        Button { showsConflictedEdits.toggle() } label: {
                            ChatChangeChevron(expanded: showsConflictedEdits)
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(showsConflictedEdits ? "Hide proposed edits" : "Show proposed edits")
                    }
                }
            }
            if !conflict || (canInspectConflict && showsConflictedEdits) {
                if diffs.count == 1, let diff = diffs.first {
                    ChatChangeDivider()
                    ChatEditContent(diff: diff)
                } else if !pending && diffs.count <= 3 {
                    ForEach(diffs) { diff in
                        ChatChangeDivider()
                        if diff.number != nil {
                            chip(diff).chatChangeSection()
                            ChatChangeDivider()
                        }
                        ChatEditContent(diff: diff)
                    }
                } else {
                    ForEach(diffs) { diff in
                        ChatChangeDivider()
                        ChatEditRow(model: model, diff: diff)
                    }
                }
            }
            if pending {
                ChatChangeButtons {
                    if conflict { ChatChangeWarning(text: conflictText(diffs)) }
                    if !preventsApply {
                        if conflict {
                            Button("Apply anyway") { perform { await model.resolveChatEdits(job, apply: true, force: true) } }
                                .buttonStyle(SecondaryButtonStyle())
                                .disabled(resolving || model.readOnly)
                        } else {
                            Button(applyLabel(diffs)) { perform { await model.resolveChatEdits(job, apply: true) } }
                                .buttonStyle(PrimaryButtonStyle())
                                .disabled(resolving || model.readOnly)
                        }
                    }
                    Button("Dismiss") { perform { await model.resolveChatEdits(job, apply: false) } }
                        .buttonStyle(QuietButtonStyle(size: .sm))
                        .disabled(resolving || model.readOnly)
                }
            } else if showsReceiptActions {
                ChatChangeDivider()
                HStack {
                    Label(reviewStatus.map { "Applied · \($0)" } ?? "Applied", systemImage: "checkmark")
                        .font(Theme.small).foregroundStyle(Theme.faint)
                    Spacer(minLength: 5)
                    if canShowUndo { undo }
                }
                .frame(minHeight: 18)
                .padding(.horizontal, 12).padding(.vertical, 6)
            }
        }
    }

    @ViewBuilder private func title(_ diff: ChatEditDiff, pending: Bool) -> some View {
        if diff.replacement != nil {
            Text(pending ? "Turn" : "Turned")
            chip(diff)
            Text(pending ? "into a solve card?" : "into a solve card").fixedSize(horizontal: false, vertical: true)
        } else if pending, !diff.isAvailable {
            Text("Edit a card that’s gone?")
        } else {
            Text(pending ? "Edit" : "Edited")
            chip(diff)
            if let label = caseLabel(diff) {
                Text(pending ? label + "?" : label)
            } else if pending {
                Text("?")
            }
        }
    }

    @ViewBuilder private func chip(_ diff: ChatEditDiff) -> some View {
        if let target = job.studyEditTarget {
            Text("\(target.label) · C\(target.number)").fixedSize(horizontal: false, vertical: true)
        } else if let number = diff.number {
            ChatCardChip(model: model, cardID: diff.cardID, number: number)
        }
    }

    private func caseLabel(_ diff: ChatEditDiff) -> String? {
        if diff.caseEdits.count > 1 { return Format.count(diff.caseEdits.count, "case") }
        return diff.caseEdits.first?.ordinal.map { "case \($0)" }
    }

    private func conflictText(_ diffs: [ChatEditDiff]) -> String {
        if model.chatEditHasFlipReplacement(job), job.pdfLayoutRevision != model.lecture.pdfLayoutRevision {
            return "The slide order changed. Dismiss and ask again."
        }
        if diffs.contains(where: { !$0.isAvailable }) {
            return diffs.count == 1 ? "The card was deleted or replaced." : "A card was deleted or replaced."
        }
        if model.chatEditHasCaseConflict(job) { return "A targeted case changed. Dismiss and ask again." }
        if model.chatEditHasFlipReplacement(job) { return "A card changed. Dismiss and ask again." }
        let changed = diffs.filter { model.chatEditTargetChanged(job, cardID: $0.cardID) }
        if changed.count == 1, let number = changed.first?.number { return "C\(number) changed since this was suggested." }
        return "Cards changed since this was suggested."
    }

    private func applyLabel(_ diffs: [ChatEditDiff]) -> String {
        let replacements = diffs.filter { $0.replacement != nil }.count
        if replacements > 0 {
            if replacements != diffs.count { return "Replace and apply edits" }
            return replacements == 1 ? "Replace card" : "Replace cards"
        }
        return diffs.count <= 1 ? "Apply" : "Apply \(diffs.count) edits"
    }

    private func perform(_ action: @escaping @MainActor () async -> Void) {
        guard !resolving else { return }
        resolving = true
        Task {
            defer { resolving = false }
            await action()
        }
    }
}

private struct ChatEditContent: View {
    let diff: ChatEditDiff

    var body: some View {
        if let replacement = diff.replacement {
            ChatSolveReplacementBody(diff: diff, replacement: replacement)
        } else if !diff.caseEdits.isEmpty {
            ForEach(diff.caseEdits) { edit in
                if edit.id != diff.caseEdits.first?.id { ChatChangeDivider() }
                if diff.caseEdits.count > 1, let ordinal = edit.ordinal {
                    Text("Case \(ordinal)").eyebrow().chatChangeSection()
                    ChatChangeDivider()
                }
                ChatSolveCaseEditBody(diff: edit)
            }
        } else {
            ChatFlipCardContent(oldFront: diff.oldFront, newFront: diff.newFront, oldBack: diff.oldBack, newBack: diff.newBack)
            if diff.solveChanged && diff.oldFront == diff.newFront && diff.oldBack == diff.newBack {
                ChatChangeDivider()
                Text("Exercise settings changed").font(Theme.small).foregroundStyle(Theme.quiet).chatChangeSection()
            }
        }
    }
}

private struct ChatFlipCardContent: View {
    var oldFront: String? = nil
    let newFront: String
    var oldBack: String? = nil
    let newBack: String

    var body: some View {
        ChatWordDiff(before: oldFront ?? newFront, after: newFront, weight: .semibold)
            .chatChangeSection()
        ChatChangeDivider()
        ChatWordDiff(before: oldBack ?? newBack, after: newBack, color: Theme.quiet)
            .chatChangeSection()
    }
}

private struct ChatEditRow: View {
    let model: LectureWindowModel
    let diff: ChatEditDiff
    @State private var expanded = false

    private var hasDetails: Bool { diff.replacement != nil || !diff.caseEdits.isEmpty || diff.solveChanged }
    private var hint: String {
        if diff.replacement != nil { return " · solve" }
        if !diff.caseEdits.isEmpty { return " · " + Format.count(diff.caseEdits.count, "case") }
        return diff.oldBack != diff.newBack && diff.oldFront == diff.newFront && !expanded ? " · answer" : ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 8) {
                if let number = diff.number {
                    ChatCardChip(model: model, cardID: diff.cardID, number: number)
                }
                Button { expanded.toggle() } label: {
                    HStack(alignment: .top, spacing: 6) {
                        ChatWordDiff(before: diff.oldFront, after: hasDetails ? diff.oldFront : diff.newFront,
                                     suffix: hint, selectable: false)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        ChatChangeChevron(expanded: expanded)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(expanded ? "Hide details" : "Show details")
            }
            if expanded && !hasDetails {
                ChatWordDiff(before: diff.oldBack, after: diff.newBack, color: Theme.quiet)
                    .padding(.leading, diff.number == nil ? 0 : 30)
            }
        }
        .chatChangeSection()
        if expanded && hasDetails {
            ChatChangeDivider()
            ChatEditContent(diff: diff)
        }
    }
}

// MARK: - Delete confirmations

struct ChatDeletionBlock: View {
    let model: LectureWindowModel
    let chatID: UUID
    let message: ChatMessage
    let requests: [ChatDeletionRequest]
    @State private var kept = Set<UUID>()
    @State private var resolving = false

    var body: some View {
        let pending = requests.filter { $0.state == .pending }
        let cards = Dictionary(uniqueKeysWithValues: model.activeCards.map { ($0.id, $0) })
        let stale = Set(pending.filter { request in cards[request.id].map(request.version.matches) != true }.map(\.id))
        let pendingIDs = Set(pending.map(\.id))
        let selected = pendingIDs.subtracting(stale).subtracting(kept)

        if pending.isEmpty {
            receipt
        } else {
            ChatChangeCard {
                ChatChangeHeader { Text("Delete \(Format.count(pending.count, "card"))?") }
                ForEach(pending) { request in
                    ChatChangeDivider()
                    ChatDeleteRow(model: model, request: request, number: number(request.id),
                                  selected: selected.contains(request.id), stale: stale.contains(request.id),
                                  unavailable: cards[request.id] == nil, disabled: resolving || model.readOnly) {
                        if kept.contains(request.id) { kept.remove(request.id) } else { kept.insert(request.id) }
                    }
                }
                ChatChangeButtons {
                    Button(deleteLabel(selected.count, pending: pending.count), role: .destructive) {
                        resolve(pending: pendingIDs, deleting: selected)
                    }
                    .buttonStyle(SecondaryButtonStyle(foreground: Theme.bad))
                    .disabled(selected.isEmpty || resolving || model.readOnly)
                    Button("Keep all") { resolve(pending: pendingIDs, deleting: []) }
                        .buttonStyle(QuietButtonStyle(size: .sm))
                        .disabled(resolving || model.readOnly)
                }
            }
        }
    }

    private var receipt: some View {
        let deleted = requests.filter { $0.state == .deleted }
        let kept = requests.filter { $0.state == .kept }
        return ChatChangeReceipt {
            if deleted.isEmpty {
                Text(kept.count == 1 ? "Kept the card" : "Kept all \(Format.count(kept.count, "card"))")
                    .fontWeight(.semibold)
            } else {
                Text("Deleted").fontWeight(.semibold)
                references(deleted)
                if !kept.isEmpty {
                    Text("· kept")
                    references(kept)
                }
            }
        }
    }

    @ViewBuilder private func references(_ requests: [ChatDeletionRequest]) -> some View {
        ForEach(requests) { request in
            if let number = number(request.id) { ChatCardChip(model: model, cardID: request.id, number: number) }
        }
        let unavailable = requests.count(where: { number($0.id) == nil })
        if unavailable > 0 { Text(Format.count(unavailable, "card")) }
    }

    private func number(_ id: UUID) -> Int? {
        let job = model.lecture.jobs.first { $0.id == message.editJobID }
        return chatCardNumber(id, job: job, model: model)
    }

    private func deleteLabel(_ selected: Int, pending: Int) -> String {
        if pending == 1 { return "Delete card" }
        return selected == pending ? "Delete all \(selected)" : "Delete \(selected)"
    }

    private func resolve(pending: Set<UUID>, deleting: Set<UUID>) {
        guard !resolving else { return }
        resolving = true
        Task {
            defer { resolving = false }
            await model.resolveChatDeletionSelection(chatID: chatID, messageID: message.id,
                                                     pendingCardIDs: pending, deleteCardIDs: deleting)
        }
    }
}

private struct ChatDeleteRow: View {
    let model: LectureWindowModel
    let request: ChatDeletionRequest
    let number: Int?
    let selected: Bool
    let stale: Bool
    let unavailable: Bool
    let disabled: Bool
    let toggle: () -> Void
    @State private var expanded = false

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Toggle(isOn: Binding(get: { selected }, set: { _ in toggle() })) { Text("Delete \(request.front)") }
                .toggleStyle(ChatDeleteCheckboxStyle())
                .disabled(disabled || stale)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 6) {
                    if let number { ChatCardChip(model: model, cardID: request.id, number: number) }
                    if stale {
                        prompt
                    } else {
                        Button { expanded.toggle() } label: {
                            HStack(alignment: .top, spacing: 6) {
                                prompt
                                ChatChangeChevron(expanded: expanded)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(expanded ? "Hide answer" : "Show answer")
                    }
                }
                if stale {
                    ChatChangeWarning(text: unavailable ? "This card is already gone." : "Changed since, so it stays.")
                } else if expanded {
                    Text(request.back).font(Theme.small).foregroundStyle(Theme.quiet)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .chatChangeSection()
    }

    private var prompt: some View {
        Text(request.front)
            .font(Theme.body).foregroundStyle(stale ? Theme.faint : Theme.ink)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ChatDeleteCheckboxStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            let shape = RoundedRectangle(cornerRadius: Radius.s)
            ZStack {
                if configuration.isOn {
                    shape.fill(Theme.ink)
                    Image(systemName: "checkmark")
                        .font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.surface)
                } else {
                    shape.strokeBorder(Theme.borderStrong, lineWidth: 1.25)
                }
            }
            .frame(width: 15, height: 15)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.checkbox)
        }
    }
}

// MARK: - Review suggestions

struct CardSuggestionBlock: View {
    let model: LectureWindowModel
    let message: ChatMessage
    let suggestion: CardSuggestion
    @State private var expanded = false
    @State private var resolving = false

    var body: some View {
        switch suggestion.state {
        case .pending:
            preview(readOnly: false)
        case .applied:
            if let id = suggestion.cardID ?? suggestion.createdCardID, !suggestion.isEdit {
                ChatChangeReceipt {
                    Text("Added")
                    if let number = model.cardNumbers[id] { ChatCardChip(model: model, cardID: id, number: number) }
                }
            } else {
                ChatChangeReceipt {
                    Text(suggestion.isEdit ? "Edited" : "Added a card").fontWeight(.semibold)
                    if let id = suggestion.cardID, let number = model.cardNumbers[id] {
                        ChatCardChip(model: model, cardID: id, number: number)
                    }
                    if let target, model.lecture.needsReview(target) { Text("· to review") }
                }
            }
        case .dismissed:
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 5) {
                    Text(suggestion.isEdit ? "Dismissed card edit" : "Dismissed new card")
                        .font(Theme.small).foregroundStyle(Theme.quiet)
                    ChatChangeChevron(expanded: expanded)
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint(expanded ? "Hide dismissed suggestion" : "Show dismissed suggestion")
            if expanded { preview(readOnly: true) }
        }
    }

    private var target: Card? {
        suggestion.cardID.flatMap { id in model.activeCards.first { $0.id == id } }
    }

    private var warning: String? {
        guard suggestion.isEdit else { return nil }
        guard let target else { return "The card was deleted or replaced." }
        guard target.solve == nil, target.currentRevisionID == suggestion.baseRevisionID else {
            if let number = model.cardNumbers[target.id] { return "C\(number) changed since. Dismiss or ask again." }
            return "The card changed. Dismiss or ask again."
        }
        return nil
    }

    private func preview(readOnly: Bool) -> some View {
        let warning = readOnly ? nil : warning
        let historical = target?.history.first { $0.id == suggestion.baseRevisionID }
        return ChatChangeCard {
            ChatChangeHeader(reason: warning == nil ? suggestion.reason : nil) {
                if let id = suggestion.cardID {
                    if let number = model.cardNumbers[id] {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text("Edit")
                            ChatCardChip(model: model, cardID: id, number: number)
                            if !readOnly { Text("?") }
                        }
                    } else {
                        Text(readOnly ? "Card edit" : "Edit a card that’s gone?")
                    }
                } else {
                    Text(readOnly ? "New card" : "Add this card?")
                }
            }
            if warning == nil {
                ChatChangeDivider()
                ChatFlipCardContent(oldFront: historical?.front ?? (readOnly ? nil : target?.front), newFront: suggestion.front,
                                    oldBack: historical?.back ?? (readOnly ? nil : target?.back), newBack: suggestion.back)
            }
            if !readOnly {
                ChatChangeButtons {
                    if let warning {
                        ChatChangeWarning(text: warning)
                    } else {
                        Button(suggestion.isEdit ? "Apply" : "Add card") { resolve(apply: true) }
                            .buttonStyle(PrimaryButtonStyle())
                            .disabled(resolving || model.readOnly)
                    }
                    Button("Dismiss") { resolve(apply: false) }
                        .buttonStyle(QuietButtonStyle(size: .sm))
                        .disabled(resolving || model.readOnly)
                }
            }
        }
    }

    private func resolve(apply: Bool) {
        guard !resolving else { return }
        resolving = true
        Task {
            defer { resolving = false }
            await model.resolveSuggestion(message, apply: apply)
        }
    }
}

// MARK: - Inline changes

struct ChatWordDiff: View {
    let before: String
    let after: String
    var weight: Font.Weight = .regular
    var color = Theme.ink
    var suffix = ""
    var selectable = true

    var body: some View {
        let text = Text(attributed)
            .font(.system(size: 13, weight: weight))
            .foregroundStyle(color)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)

        if selectable { text.textSelection(.enabled) } else { text }
    }

    private var attributed: AttributedString {
        var result = inlineChanges
        var hint = AttributedString(suffix)
        hint.foregroundColor = Theme.faint
        hint.font = .system(size: 11.5, weight: .semibold)
        result += hint
        return result
    }

    private var inlineChanges: AttributedString {
        guard before != after else { return AttributedString(after) }
        let old = tokens(before)
        let new = tokens(after)
        // Keep the longest shared wording, with a work limit for large replacements.
        guard (old.count + 1) <= 40_000 / (new.count + 1) else {
            return styled(before, removed: true) + AttributedString("\n") + styled(after, removed: false)
        }
        var lengths = Array(repeating: Array(repeating: 0, count: new.count + 1), count: old.count + 1)
        for i in old.indices.reversed() {
            for j in new.indices.reversed() {
                lengths[i][j] = old[i] == new[j]
                    ? tokenWeight(old[i]) + lengths[i + 1][j + 1]
                    : max(lengths[i + 1][j], lengths[i][j + 1])
            }
        }

        var result = AttributedString()
        var i = 0
        var j = 0
        while i < old.count || j < new.count {
            if i < old.count, j < new.count, old[i] == new[j] {
                result += AttributedString(new[j])
                i += 1
                j += 1
            } else {
                var removed = ""
                var added = ""
                while i < old.count || j < new.count {
                    if i < old.count, j < new.count, old[i] == new[j] { break }
                    if i < old.count, j == new.count || lengths[i + 1][j] >= lengths[i][j + 1] {
                        removed += old[i]
                        i += 1
                    } else {
                        added += new[j]
                        j += 1
                    }
                }
                result += styled(removed, removed: true)
                if let last = removed.last, let first = added.first,
                   !last.isWhitespace, !first.isWhitespace, !first.isPunctuation {
                    result += AttributedString(" ")
                }
                result += styled(added, removed: false)
            }
        }
        return result
    }

    private func tokens(_ text: String) -> [String] {
        text.matches(of: #/\d+(?:[.,]\d+)+|[\p{L}\p{M}\p{N}_]+|[^\s]|[\t ]+|\s/#).map { String($0.output) }
    }

    private func tokenWeight(_ token: String) -> Int {
        if token.first?.isWhitespace == true { return 1 }
        return token.first?.isPunctuation == true ? 2 : 4
    }

    private func styled(_ source: String, removed: Bool) -> AttributedString {
        guard let start = source.firstIndex(where: { !$0.isWhitespace }),
              let end = source.lastIndex(where: { !$0.isWhitespace }) else { return AttributedString(source) }
        let trailing = source.index(after: end)
        var text = AttributedString(String(source[start..<trailing]))
        text.foregroundColor = removed ? Theme.faint : Theme.solveGreenInk
        if removed { text.strikethroughStyle = .single } else { text.backgroundColor = Theme.goodWash }
        return AttributedString(String(source[..<start])) + text + AttributedString(String(source[trailing...]))
    }
}

struct ChatEditDiff: Identifiable {
    let cardID: UUID
    let number: Int?
    let isAvailable: Bool
    let oldFront: String
    let oldBack: String
    let newFront: String
    let newBack: String
    let solveChanged: Bool
    let caseEdits: [ChatSolveCaseChangeDiff]
    let replacement: SolveDraft?
    var id: UUID { cardID }
}

struct ChatSolveCaseChangeDiff: Identifiable {
    let caseID: UUID
    let ordinal: Int?
    let oldContent: SolveCaseContent?
    let newContent: SolveCaseContent
    var id: UUID { caseID }
}
