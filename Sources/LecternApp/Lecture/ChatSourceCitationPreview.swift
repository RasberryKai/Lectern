import AppKit
import LecternCore
import PDFKit
import SwiftUI

struct ChatSourceCitationPreview: Identifiable {
    let id = UUID()
    let citation: String
    let reference: ChatSourceReference?
    let moduleName: String?
    let lectureName: String?
    let lectureNumber: Int?
    let slideText: String?
    let card: Card?
    let sourceURL: URL?
    let issue: String?
    let notice: String?
}

extension LectureWindowModel {
    func loadChatSourceCitationPreview(ref: String, jobID: UUID?) async -> ChatSourceCitationPreview {
        let chats = [lecture.currentChat] + lecture.archivedChats
        let messages = chats.flatMap(\.messages)
        let message = messages.first { message in
            (jobID == nil || message.editJobID == jobID)
                && message.sourceReceipt?.references[ref] != nil
        }
        guard let message, let reference = message.sourceReceipt?.references[ref] else {
            return ChatSourceCitationPreview(citation: ref, reference: nil, moduleName: nil, lectureName: nil,
                                            lectureNumber: nil, slideText: nil, card: nil, sourceURL: nil,
                                            issue: "This source reference is unavailable.", notice: nil)
        }

        do {
            guard try await app.store.isChatSourceReferenceCurrent(reference) else {
                let messageText = reference.kind == .slide
                    ? "This slide or PDF changed after the answer was generated."
                    : "This card changed or is no longer approved."
                let capturedLecture = message.sourceLectures?.first { $0.id == reference.lectureID }
                return ChatSourceCitationPreview(citation: ref, reference: reference,
                                                moduleName: capturedLecture?.moduleName, lectureName: capturedLecture?.name,
                                                lectureNumber: capturedLecture?.number, slideText: nil, card: nil,
                                                sourceURL: nil, issue: messageText, notice: nil)
            }
            let sourceLecture = try await app.store.loadLecture(moduleID: reference.moduleID, lectureID: reference.lectureID)
            let capturedLecture = message.sourceLectures?.first { $0.id == reference.lectureID }
            let catalogLecture: ChatSourceLecture?
            if let capturedLecture {
                catalogLecture = capturedLecture
            } else {
                catalogLecture = try await app.store.chatSourceCatalog()
                    .lazy.flatMap(\.lectures).first { $0.id == reference.lectureID }
            }
            let moduleName = catalogLecture?.moduleName ?? app.module(reference.moduleID)?.name
            let lectureName = catalogLecture?.name ?? sourceLecture.name
            let lectureNumber = catalogLecture?.number

            if let page = reference.page {
                guard reference.pdfLayoutRevision == sourceLecture.pdfLayoutRevision else {
                    return ChatSourceCitationPreview(citation: ref, reference: reference, moduleName: moduleName,
                                                    lectureName: lectureName, lectureNumber: lectureNumber,
                                                    slideText: nil, card: nil, sourceURL: nil,
                                                    issue: "This slide changed after the answer was generated.", notice: nil)
                }
                guard page > 0, page <= sourceLecture.pageCount else {
                    return ChatSourceCitationPreview(citation: ref, reference: reference, moduleName: moduleName,
                                                    lectureName: lectureName, lectureNumber: lectureNumber,
                                                    slideText: nil, card: nil, sourceURL: nil,
                                                    issue: "This slide is no longer available.", notice: nil)
                }
                let sourceURL = app.store.sourceURL(moduleID: reference.moduleID, lectureID: reference.lectureID)
                let slideText = await Task.detached(priority: .userInitiated) {
                    PDFDocument(url: sourceURL)?.page(at: page - 1)?.string ?? ""
                }.value
                return ChatSourceCitationPreview(citation: ref, reference: reference, moduleName: moduleName,
                                                lectureName: lectureName, lectureNumber: lectureNumber,
                                                slideText: slideText, card: nil, sourceURL: sourceURL, issue: nil, notice: nil)
            }

            if let cardID = reference.cardID,
               let card = sourceLecture.cards.first(where: { $0.id == cardID }) {
                return ChatSourceCitationPreview(citation: ref, reference: reference, moduleName: moduleName,
                                                lectureName: lectureName, lectureNumber: lectureNumber,
                                                slideText: nil, card: card, sourceURL: nil, issue: nil, notice: nil)
            }
            return ChatSourceCitationPreview(citation: ref, reference: reference, moduleName: moduleName,
                                            lectureName: lectureName, lectureNumber: lectureNumber,
                                            slideText: nil, card: nil, sourceURL: nil,
                                            issue: "This card is no longer available.", notice: nil)
        } catch {
            return ChatSourceCitationPreview(citation: ref, reference: reference, moduleName: nil, lectureName: nil,
                                            lectureNumber: nil, slideText: nil, card: nil, sourceURL: nil,
                                            issue: error.localizedDescription, notice: nil)
        }
    }

    func openChatSourceCitation(_ preview: ChatSourceCitationPreview) async {
        guard preview.issue == nil, let reference = preview.reference else { return }
        let ref = LectureRef(moduleID: reference.moduleID, lectureID: reference.lectureID)
        await app.openLectureSource(ref, page: reference.page, cardID: reference.cardID)
    }
}

struct ChatSourceCitationPopover: View {
    let model: LectureWindowModel
    let preview: ChatSourceCitationPreview

    private var reference: ChatSourceReference? { preview.reference }
    private var title: String {
        guard let reference, let lectureNumber = preview.lectureNumber else { return preview.citation }
        let module = preview.moduleName.map { "\($0) · " } ?? ""
        if let page = reference.page { return "\(module)L\(lectureNumber) · Slide \(page)" }
        return "\(module)L\(lectureNumber) · Card"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.quiet)
                    if let lectureName = preview.lectureName { Text(lectureName).font(.system(size: 14, weight: .semibold)).lineLimit(1) }
                }
                Spacer()
                Text(preview.citation).font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.ai).padding(.horizontal, 7).padding(.vertical, 4).background(Theme.aiWash, in: RoundedRectangle(cornerRadius: 5))
            }
            if let issue = preview.issue {
                Label(issue, systemImage: "exclamationmark.triangle").font(Theme.small).foregroundStyle(Theme.quiet)
                    .frame(maxWidth: .infinity, minHeight: 170, alignment: .center)
            } else if let reference, let page = reference.page, let sourceURL = preview.sourceURL {
                ChatSourcePDFPreview(url: sourceURL, page: page, terms: reference.highlightTerms)
                    .frame(width: 470, height: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.border))
                if let slideText = preview.slideText, !slideText.isEmpty {
                    ScrollView { Text(highlighted(slideText, terms: reference.highlightTerms))
                        .font(Theme.small).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 130)
                } else {
                    Text("No extracted text on this slide.").font(Theme.caption).foregroundStyle(Theme.quiet)
                }
            } else if let reference, let card = preview.card {
                VStack(alignment: .leading, spacing: 10) {
                    if let notice = preview.notice {
                        Label(notice, systemImage: "info.circle").font(Theme.caption).foregroundStyle(Theme.quiet)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Front").font(Theme.caption).foregroundStyle(Theme.quiet)
                        Text(highlighted(card.front, terms: reference.highlightTerms)).font(Theme.body).textSelection(.enabled)
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Back").font(Theme.caption).foregroundStyle(Theme.quiet)
                        Text(highlighted(card.back, terms: reference.highlightTerms)).font(Theme.body).textSelection(.enabled)
                    }
                    if !reference.sourcePages.isEmpty {
                        Text("Source slides · " + ChatSourceLecture.rangeLabel(reference.sourcePages))
                            .font(Theme.caption).foregroundStyle(Theme.quiet)
                    }
                    if let sample = card.solve?.draft.sample.checkedContent {
                        Divider()
                        Text("Solve sample").font(.system(size: 12, weight: .semibold))
                        ScrollView {
                            SolveExerciseView(content: sample, mode: .browse, showAnswerKey: true,
                                              usesKeyboardShortcuts: false)
                                .padding(8).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                        }.frame(maxHeight: 330)
                    }
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.inset, in: RoundedRectangle(cornerRadius: 8))
            }
            HStack {
                Spacer()
                Button("Open in lecture") { Task { await model.openChatSourceCitation(preview) } }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(preview.issue != nil)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(14)
        .frame(width: 500)
        .background(Theme.surface)
    }

    private func highlighted(_ value: String, terms: [String]) -> AttributedString {
        let result = NSMutableAttributedString(string: value)
        let range = NSRange(location: 0, length: result.length)
        for term in Set(terms) where !term.isEmpty {
            guard let regex = try? NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for: term), options: [.caseInsensitive]) else { continue }
            for match in regex.matches(in: value, range: range) {
                result.addAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.34), range: match.range)
            }
        }
        return (try? AttributedString(result, including: \.appKit)) ?? AttributedString(value)
    }
}

private struct ChatSourcePDFPreview: NSViewRepresentable {
    let url: URL
    let page: Int
    let terms: [String]

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView(frame: .zero)
        view.autoScales = true
        view.displayMode = .singlePage
        view.displayDirection = .vertical
        view.displaysPageBreaks = false
        view.backgroundColor = .clear
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if view.document?.documentURL != url { view.document = PDFDocument(url: url) }
        guard let document = view.document, page > 0, page <= document.pageCount,
              let targetPage = document.page(at: page - 1) else { return }
        view.go(to: targetPage)
        // Search phrase plus its words, so line breaks in PDFKit's extracted text do not
        // make a useful match disappear from the visual preview.
        let searchTerms = Set(terms.flatMap { term in
            [term] + term.split(whereSeparator: \.isWhitespace).map(String.init)
        })
        let selections = searchTerms.flatMap { term in
            document.findString(term, withOptions: [.caseInsensitive]).filter { $0.pages.contains(targetPage) }
        }
        for selection in selections { selection.color = NSColor.systemYellow.withAlphaComponent(0.4) }
        view.highlightedSelections = selections
    }
}
