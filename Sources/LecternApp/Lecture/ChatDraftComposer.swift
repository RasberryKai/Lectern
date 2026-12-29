import LecternCore
import SwiftUI

/// Review, Study and the module conversation share the same draft and picker anchor.
/// The owner supplies its extra context chips and decides where to persist selections.
struct ChatDraftComposer<Chips: View, Input: View, Action: View, Picker: View>: View {
    let model: any ChatAttachmentSource
    let attachments: [ChatAttachment]
    let pendingCount: Int
    let error: String?
    let remove: ((UUID) -> Void)?
    let dismissError: () -> Void
    let open: (ChatAttachment) -> Void
    let focused: Bool
    @Binding var pickingSources: Bool
    let refocus: () -> Void
    @ViewBuilder let chips: () -> Chips
    @ViewBuilder let input: () -> Input
    @ViewBuilder let action: () -> Action
    @ViewBuilder let picker: () -> Picker

    var body: some View {
        ChatComposerSurface(focused: focused) {
            if !attachments.isEmpty || pendingCount > 0 || error != nil {
                ChatAttachmentStrip(model: model, attachments: attachments, isDraft: true,
                                    pendingCount: pendingCount, error: error, remove: remove,
                                    dismissError: dismissError, open: open)
                    .padding(.horizontal, 6).padding(.top, 8)
            }
            chips()
            ChatComposerRow(input: input, action: action)
        }
        .onChange(of: pickingSources) { _, showing in if !showing { refocus() } }
        .popover(isPresented: $pickingSources, arrowEdge: .bottom, content: picker)
    }
}

@Observable final class ChatComposerSources {
    var presented = false
    var catalog: [ChatSourceModule] = []
    private(set) var loaded = false
    private(set) var initialSelection: ChatSources?
    private var suggestedDraft: String?
    private var dismissed: String?

    func parse(_ draft: String, overviewID: UUID? = nil) -> ChatSourceRange? {
        guard dismissed != draft else { return nil }
        let result = ChatSourceRange.parse(draft, catalog: catalog)
        // Resolve against the entire catalog to avoid matching an ambiguous prefix to
        // another module. Current-module lectures are already available by default.
        if let overviewID, case let .resolved(range, _) = result,
           let current = catalog.first(where: { $0.id == overviewID }),
           !Set(range.lectureIDs).isDisjoint(with: current.lectures.map(\.id)) { return nil }
        return result
    }

    func draftChanged(_ draft: String) {
        if draft != dismissed { dismissed = nil }
    }

    func load(_ store: LibraryStore, onError: (String) -> Void) async {
        do {
            let modules = try await store.chatSourceCatalog()
            try Task.checkCancellation()
            catalog = modules
            loaded = true
        } catch is CancellationError {
        } catch {
            loaded = false
            onError(LectureWindowModel.describe(error))
        }
    }

    func show(_ selection: ChatSources?, suggestion: ChatSources?, draft: String, preferSuggestion: Bool) {
        initialSelection = (preferSuggestion ? suggestion : nil) ?? selection ?? ChatSources()
        suggestedDraft = suggestion == nil ? nil : draft
        presented = true
    }

    func saved() {
        if let suggestedDraft { dismissed = suggestedDraft }
        suggestedDraft = nil
    }

    func chip(_ sources: ChatSources, currentLectureID: UUID? = nil, suggestedBy draft: String? = nil,
              editable: Bool, remove: @escaping () -> Void, edit: @escaping () -> Void) -> some View {
        let caption = ChatSourceLabel.selection(sources, catalog: catalog, currentLectureID: currentLectureID)
        let title = caption.isEmpty ? "Lecture sources" : caption
        return ChatComposerChip(isSource: true, title: title, remove: editable ? {
            if let draft { self.dismissed = draft } else { remove() }
        } : nil) {
            Button(action: edit) {
                Label(title, systemImage: "books.vertical").lineLimit(1).truncationMode(.middle)
            }
            .buttonStyle(.plain)
            .help(draft == nil ? "Edit lecture sources" : "Review suggested sources")
            .disabled(!editable)
        }
    }

    @ViewBuilder func warning(_ range: ChatSourceRange?, pick: @escaping () -> Void) -> some View {
        if loaded, case .unresolved? = range {
            HStack(spacing: 4) {
                Text("Couldn’t match that lecture range.").foregroundStyle(Theme.quiet)
                Button("Pick sources", action: pick).buttonStyle(.plain).foregroundStyle(Theme.ai)
            }.font(.system(size: 11)).padding(.top, 1)
        }
    }
}

extension ChatSourceRange {
    var highlight: NSRange? {
        guard case let .resolved(_, range) = self else { return nil }
        return range
    }

    func suggestion(inheriting selection: ChatSources?) -> ChatSources? {
        guard case let .resolved(sources, _) = self else { return nil }
        return sources.inheritingFullSelections(from: selection)
    }
}
