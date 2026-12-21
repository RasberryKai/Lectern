import AppKit
import LecternCore
import SwiftUI

struct ChatMessageView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var replyRevealed = false
    @State private var showedStream = false
    let model: LectureWindowModel
    let message: ChatMessage
    let hasLaterUserMessage: Bool
    var streaming = false
    let openAttachment: (ChatAttachment) -> Void
    @State private var hovering = false
    var body: some View {
        content.onChange(of: streaming, initial: true) { _, isStreaming in
            if isStreaming {
                showedStream = true
                replyRevealed = false
            }
        }
    }

    @ViewBuilder private var content: some View {
        if message.role == .user { question }
        else { answer }
    }

    private var question: some View {
        HStack {
            Spacer(minLength: 28)
            VStack(alignment: .trailing, spacing: 5) {
                if message.studyFocusLabel != nil || !message.context.isEmpty || message.sourceLectures?.isEmpty == false {
                    HStack(spacing: 5) {
                        if let label = message.studyFocusLabel { Text("on " + label) }
                        if !message.context.isEmpty { Text("on " + (tickedSlidesLabel ?? model.chatContextLabel(message.context))) }
                        if message.sourceLectures?.isEmpty == false { Text("with " + ChatSourceLabel.messages(message.sourceLectures ?? [])) }
                    }.font(.system(size: 10.5)).foregroundStyle(Theme.faint)
                }
                if !message.attachments.isEmpty {
                    ChatAttachmentStrip(model: model, attachments: message.attachments, open: openAttachment)
                }
                if !message.text.isEmpty { Text(message.text).font(.system(size: 13.5)).lineSpacing(4).textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 9).background(Theme.inset, in: RoundedRectangle(cornerRadius: Radius.l))
                }
            }
        }
    }

    private var tickedSlidesLabel: String? {
        guard let job = model.lecture.jobs.first(where: { $0.id == message.editJobID }),
              job.kind == .generate, !job.pages.isEmpty else { return nil }
        return Format.count(job.pages.count, "ticked slide")
    }

    private var answer: some View {
        VStack(alignment: .leading, spacing: 10) {
            receipt
            if streaming || !message.text.isEmpty {
                ChatCitedMarkdownView(model: model, text: message.text, jobID: message.editJobID,
                                      sourceReferences: Set(message.sourceReceipt?.references.keys.map { $0 } ?? []),
                                      streaming: streaming, onRevealCompleted: onRevealCompleted)
            }
            if !streaming { savedDetails }
        }.frame(maxWidth: .infinity, alignment: .leading).onHover { hovering = $0 }
    }

    @ViewBuilder private var receipt: some View {
        if streaming {
            if let progress = message.editJobID.flatMap({ model.progress($0) }) { streamingReceipt(progress) }
        } else if let webReceipt = message.webReceipt {
            let labels = ([readReceipt] + webReceipt.activityLabels).filter { !$0.isEmpty }
            Label(labels.joined(separator: " · "), systemImage: "checkmark")
                .font(.system(size: 11)).foregroundStyle(Theme.faint)
        } else if !readReceipt.isEmpty {
            Label(readReceipt, systemImage: "sparkle").font(.system(size: 10.5)).foregroundStyle(Theme.faint)
        }
    }

    private var onRevealCompleted: (() -> Void)? {
        guard showedStream, message.webReceipt?.sources.isEmpty == false else { return nil }
        return revealSources
    }

    @ViewBuilder private var savedDetails: some View {
        if let sources = message.webReceipt?.sources, !sources.isEmpty, !showedStream || replyRevealed {
            ChatWebSourcesPanel(sources: sources)
                .transition(.offset(y: 3).combined(with: .opacity))
        }
        if message.stopped {
            if lectureChatJob?.runsCardCreation == true {
                Banner(.neutral, title: "Stopped while writing", message: "No cards added. Send again to start over.")
            } else { Text("Stopped").font(Theme.caption).foregroundStyle(Theme.faint) }
        }
        else if lectureChatJob?.state == .failed {
            Text("Partial answer").font(Theme.caption).foregroundStyle(Theme.faint)
        }
        if message.searchedLecture && message.sourceReceipt == nil { Text("Searched the lecture").font(Theme.caption).foregroundStyle(Theme.faint) }
        if !message.quiz.isEmpty { quiz }
        if let ids = message.createdCardIDs, !ids.isEmpty {
            ChatAddedCardsReceipt(model: model, messageID: message.id, cardIDs: ids, job: lectureChatJob)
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
    }

    private func revealSources() {
        withAnimation(showedStream && !reduceMotion ? .easeOut(duration: 0.3) : nil) {
            replyRevealed = true
        }
    }

    @ViewBuilder private func streamingReceipt(_ progress: JobProgress) -> some View {
        let completed = Set(progress.activity.compactMap { step -> ContextRef? in
            if case .reading(let ref) = step { return ref }
            return nil
        })
        let read = progress.read.filter { completed.contains($0) }
        let included = progress.read.filter { !completed.contains($0) }
        let webReceipt = progress.webReceipt?.activityLabels ?? []
        if !progress.read.isEmpty || !webReceipt.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark")
                    receiptContext(read, label: "Read")
                    receiptContext(included, label: "Included")
                    ForEach(webReceipt, id: \.self) { Text($0) }
                }
                let context = [read.isEmpty ? nil : "Read " + model.chatContextLabel(read),
                               included.isEmpty ? nil : "Included " + model.chatContextLabel(included)].compactMap { $0 }
                Text((context + webReceipt).joined(separator: " · "))
            }
            .font(.system(size: 11)).foregroundStyle(Theme.faint)
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private func receiptContext(_ refs: [ContextRef], label: String) -> some View {
        if !refs.isEmpty {
            let chips = refs.compactMap(model.chatActivityChip)
            if chips.count == refs.count {
                Text(label)
                ForEach(chips, id: \.self) { ChatActivityChip(label: $0) }
            } else {
                Text(label + " " + model.chatContextLabel(refs))
            }
        }
    }

    private var lectureChatJob: Job? {
        guard let id = message.editJobID else { return nil }
        return model.lecture.jobs.first { $0.id == id && $0.isLectureChat == true }
    }
    private var readReceipt: String {
        var parts: [String] = []
        if let receipt = message.sourceReceipt {
            if receipt.searchCount > 0 { parts.append("Source searches · \(receipt.searchCount)") }
            if receipt.incompleteLectureRead == true { parts.append("Partial source coverage") }
            if receipt.readCount > 0 {
                let counts = [Format.count(receipt.slideCount, "slide"), Format.count(receipt.cardCount, "card")]
                parts.append("Read from sources · \(counts.joined(separator: ", "))")
            }
        }
        if !message.read.isEmpty { parts.append("Read " + model.chatContextLabel(message.read)) }
        return parts.joined(separator: " · ")
    }
    private var canRetryAnswer: Bool {
        guard let job = lectureChatJob, job.kind == .chat else { return false }
        if job.studyEditTarget != nil, job.chatEditUndo?.isEmpty == false, job.chatEditsUndoneAt == nil { return false }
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
                    .padding(10).background(Theme.inset, in: RoundedRectangle(cornerRadius: Radius.m))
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
    var onRevealCompleted: (() -> Void)? = nil

    var body: some View {
        ChatMarkdownView(text: text, streaming: streaming, sourceReferences: sourceReferences,
                         onRevealCompleted: onRevealCompleted) { citation in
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

extension ChatWebReceipt {
    var activityLabels: [String] {
        var labels: [String] = []
        if searched { labels.append("Searched the web") }
        if !sources.isEmpty {
            labels.append(sources.count == 1 ? "Read 1 page" : "Read \(sources.count) pages")
        }
        return labels
    }
}

private struct ChatWebSourcesPanel: View {
    let sources: [ChatWebSource]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(sources.enumerated()), id: \.element.url) { index, source in
                if let url = source.destination {
                    if index > 0 { Rectangle().fill(Theme.border).frame(height: 1).accessibilityHidden(true) }
                    let title = source.title ?? (url.lastPathComponent.isEmpty ? source.host : url.lastPathComponent)
                    Link(destination: url) {
                        HStack(spacing: 10) {
                            Text("\(index + 1)")
                                .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.quiet)
                                .frame(width: 18, height: 18)
                                .background(Theme.inset, in: RoundedRectangle(cornerRadius: Radius.s))
                                .overlay(RoundedRectangle(cornerRadius: Radius.s).strokeBorder(Theme.border))
                                .accessibilityHidden(true)
                            Text(title)
                                .font(.system(size: 12.5)).foregroundStyle(Theme.ink)
                                .lineLimit(1).layoutPriority(1)
                            Spacer(minLength: 0)
                            Text(source.host)
                                .font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(index + 1). \(title), \(source.host)")
                    .help(url.absoluteString)
                }
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.m))
        .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Theme.border).allowsHitTesting(false))
        .clipShape(RoundedRectangle(cornerRadius: Radius.m))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Web sources")
    }
}
