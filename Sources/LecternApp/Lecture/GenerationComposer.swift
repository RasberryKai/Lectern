import Foundation
import LecternCore

extension LectureWindowModel {
    var generationPages: [Int] { lecture.slides.filter(\.isSelected).map { $0.pageIndex + 1 } }
    var usesTickedSlides: Bool { !isStudyChat && displayedChat.draftUsesTickedSlides == true }

    func openGenerationComposer() async {
        guard !readOnly, lecture.pageCount > 0, !isStartingChat, !isImportingChatImages else { return }
        // Always a new chat. Only one that is still untouched, or already holds the unsent slides draft, is reused.
        let isNew = displayedChat.messages.isEmpty && runningChat == nil
            && (usesTickedSlides || (chatDraft.isEmpty && chatDraftAttachments.isEmpty))
        if !isNew {
            let leaving = displayedChat.id
            await newChat()
            guard pendingNewChat == nil, displayedChat.id != leaving else { return }
        }
        showAsk()
        guard !usesTickedSlides else { return }
        await setSlideDraft(enabled: true)
    }

    func setSlideDraft(enabled: Bool) async {
        let text = enabled ? "Make cards from the ticked slides." : chatDraft
        let id = displayedChat.id
        chatDraftSaveTask?.cancel()
        await run {
            try await session.setSlideDraft(text, enabled: enabled, chatID: id)
            if displayedChat.id == id { setChatDraft(text) }
        }
    }
}
