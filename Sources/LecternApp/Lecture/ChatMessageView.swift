import AppKit
import LecternCore
import SwiftUI

struct ChatMessageView: View {
    let model: LectureWindowModel
    let message: ChatMessage
    let hasLaterUserMessage: Bool
    var revealAfter: Int?
    @State private var hovering = false
    var body: some View {
        Group {
            if message.role == .user {
                HStack {
                    Spacer(minLength: 28)
                    VStack(alignment: .trailing, spacing: 5) {
                        if !message.context.isEmpty || message.sourceLectures?.isEmpty == false {
                            HStack(spacing: 5) {
                                if !message.context.isEmpty { Text("on " + model.chatContextLabel(message.context)) }
                                if message.sourceLectures?.isEmpty == false { Text("with " + ChatSourceLabel.messages(message.sourceLectures ?? [])) }
                            }.font(.system(size: 10.5)).foregroundStyle(Theme.faint)
                        }
                        if !message.attachments.isEmpty { ChatAttachmentStrip(model: model, attachments: message.attachments) }
                        if !message.text.isEmpty { Text(message.text).font(.system(size: 13.5)).lineSpacing(4).textSelection(.enabled)
                            .padding(.horizontal, 12).padding(.vertical, 9).background(Theme.inset, in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    if !message.read.isEmpty || message.sourceReceipt != nil {
                        Label(readReceipt, systemImage: "sparkle").font(.system(size: 10.5)).foregroundStyle(Theme.faint)
                    }
                    ChatCitedMarkdownView(model: model, text: message.text, jobID: message.editJobID,
                                          sourceReferences: Set(message.sourceReceipt?.references.keys.map { $0 } ?? []),
                                          revealAfter: revealAfter)
                    if message.stopped { Text("Stopped").font(Theme.caption).foregroundStyle(Theme.faint) }
                    else if lectureChatJob?.state == .failed {
                        Text("Partial answer").font(Theme.caption).foregroundStyle(Theme.faint)
                    }
                    if message.searchedLecture && message.sourceReceipt == nil { Text("Searched the lecture").font(Theme.caption).foregroundStyle(Theme.faint) }
                    if !message.quiz.isEmpty { quiz }
                    if let ids = message.createdCardIDs, !ids.isEmpty {
                        ChatAddedCardsReceipt(model: model, cardIDs: ids)
                    }
                    if let requests = message.deletionRequests, !requests.isEmpty {
                        ChatDeletionBlock(model: model, chatID: model.displayedChat.id, message: message, requests: requests)
                    }
                    if let id = message.editJobID, let job = model.lecture.jobs.first(where: { $0.id == id }),
                       job.chatEdits?.isEmpty == false || job.chatEditUndo?.isEmpty == false {
                        ChatEditBlock(model: model, job: job, folded: hasLaterUserMessage)
                    }
                    if let suggestion = message.suggestion { CardSuggestionBlock(model: model, message: message, suggestion: suggestion) }
                    HStack(spacing: 14) {
                        action("Copy", "doc.on.doc") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(message.text, forType: .string) }
                            .opacity(hovering ? 1 : 0).accessibilityHidden(!hovering)
                        if lectureChatJob?.state == .succeeded {
                            Button { Task { await model.toggleClicked(message) } } label: {
                                Label("Clicked", systemImage: message.clicked ? "checkmark.circle.fill" : "checkmark.circle").font(.system(size: 10.5, weight: message.clicked ? .semibold : .regular))
                            }
                            .buttonStyle(.plain).foregroundStyle(message.clicked ? Theme.good : Theme.faint)
                            .help(message.clicked ? "Unmark this explanation" : "This explanation worked: use it for your cards")
                            .opacity(hovering || message.clicked ? 1 : 0).accessibilityHidden(!hovering && !message.clicked)
                            .disabled(model.readOnly)
                        }
                        if message.createdCardIDs?.isEmpty != false,
                           message.deletionRequests?.contains(where: { $0.state == .deleted }) != true,
                           canRetryAnswer {
                            action("Retry", "arrow.clockwise") { Task { await model.retryChatAnswer(message) } }
                                .opacity(hovering ? 1 : 0).accessibilityHidden(!hovering)
                                .disabled(model.readOnly || model.runningChat != nil || model.isShowingAskActivity)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).onHover { hovering = $0 }
            }
        }
    }
    private var lectureChatJob: Job? {
        guard let id = message.editJobID else { return nil }
        return model.lecture.jobs.first { $0.id == id && $0.kind == .chat && $0.isLectureChat == true }
    }
    private var readReceipt: String {
        var parts: [String] = []
        if let receipt = message.sourceReceipt,
           let lectures = message.sourceLectures, !lectures.isEmpty {
            let label = ChatSourceLabel.messages(lectures)
            let counts = [Format.count(receipt.slideCount, "slide"), Format.count(receipt.cardCount, "card")]
            parts.append("Read \(label) · \(counts.joined(separator: ", "))")
        }
        if !message.read.isEmpty { parts.append("Read " + model.chatContextLabel(message.read)) }
        return parts.joined(separator: " · ")
    }
    private var canRetryAnswer: Bool {
        guard let job = lectureChatJob else { return false }
        guard model.chatEditHasFlipReplacement(job) else { return true }
        return (job.chatEditDisposition != .applied || job.chatEditsUndoneAt != nil) && !model.chatEditConflicted(job)
    }
    private func action(_ title: String, _ symbol: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) { Label(title, systemImage: symbol).font(.system(size: 10.5)) }.buttonStyle(.plain).foregroundStyle(Theme.faint)
    }
    private var quiz: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(message.quiz.enumerated()), id: \.offset) { index, item in
                DisclosureGroup {
                    ChatCitedMarkdownView(model: model, text: item.answer, jobID: message.editJobID,
                                          sourceReferences: Set(message.sourceReceipt?.references.keys.map { $0 } ?? [])).padding(.top, 6)
                } label: { Text("\(index + 1). \(item.question)").font(.system(size: 13, weight: .medium)) }
                    .padding(10).background(Theme.inset, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}

/// Shared by saved answers, quizzes and streaming answers so citations behave alike.
struct ChatCitedMarkdownView: View {
    let model: LectureWindowModel
    let text: String
    let jobID: UUID?
    var sourceReferences: Set<String> = []
    var streaming = false
    var revealAfter: Int?

    var body: some View {
        ChatMarkdownView(text: text, streaming: streaming, revealAfter: revealAfter, sourceReferences: sourceReferences) { citation in
            if case .source(let ref) = citation {
                Task { sourcePreview = await model.loadChatSourceCitationPreview(ref: ref, jobID: jobID) }
            } else {
                model.openChatCitation(citation, jobID: jobID)
            }
        }
        .popover(item: $sourcePreview, arrowEdge: .bottom) { preview in
            ChatSourceCitationPopover(model: model, preview: preview)
        }
    }
    @State private var sourcePreview: ChatSourceCitationPreview?
}
