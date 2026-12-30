import AppKit
import LecternCore
import SwiftUI

struct ModuleNotesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduce
    let moduleID: UUID
    let messageDraft: String
    let freshNoteIDs: Set<UUID>
    let hintStep: Int?
    let onAdvanceHint: () -> Void
    let narrow: Bool
    let edit: () -> Void

    @State private var selected: UUID?
    private struct Undo {
        let receipt: ModuleNoteReceipt
        let snapshot: [ModuleNote]
    }
    @State private var undo: Undo?
    @State private var removing: UUID?
    @State private var copied = false

    private var module: Module? { model.module(moduleID) }
    private var failed: Bool { model.knowledgeWriter.failed.contains(moduleID) }

    var body: some View {
        if let module {
            let notes = module.activeNotes
            let text = module.knowledgeText
            let metrics = KnowledgeMetrics(many: notes.count >= 13, narrow: narrow)
            VStack(alignment: .leading, spacing: 18) {
                Text("Every card, answer and practice question in this module follows this.")
                    .font(.system(size: 15)).foregroundStyle(Theme.quiet)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if notes.isEmpty {
                            VStack(alignment: .leading, spacing: 16) {
                                ModuleGoodToTell(messageDraft: messageDraft)
                                copyPrompt
                            }.padding(.horizontal, metrics.inset).padding(.vertical, 30)
                        } else if !text.hasPreviousText && failed {
                            plainNotes(module, metrics: metrics)
                        } else {
                            Group {
                                if !text.hasPreviousText {
                                    KnowledgeSkeleton(gap: metrics.gap)
                                } else {
                                    KnowledgeProse(text: text, metrics: metrics, failed: failed,
                                        fresh: freshNoteIDs, selected: selected, removing: removing, toggle: toggle)
                                        .id(module.noteUndoCount)
                                }
                            }.padding(.horizontal, metrics.inset)
                                .padding(.top, metrics.many ? 28 : 34).padding(.bottom, metrics.many ? 24 : 30)
                                .frame(maxWidth: metrics.many ? 1090 : 1010, alignment: .leading)
                        }
                        if !module.isArchived {
                            Rectangle().fill(Theme.border).frame(height: 1)
                            footer(metrics)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .panel(padding: 0)
                }
                .scrollBounceBehavior(.basedOnSize)
                .overlayPreferenceValue(KnowledgeAnchors.self) { anchors in
                    GeometryReader { proxy in
                        overlay(module, text: text, anchors: anchors, proxy: proxy)
                    }
                }
            }
            .onChange(of: notes) { _, latest in
                selected = nil
                if undo?.snapshot != latest { undo = nil }
            }
            .task(id: model.topicRecoveryComplete) {
                if model.topicRecoveryComplete { model.knowledgeWriter.open(module, app: model) }
            }
        }
    }

    @ViewBuilder private func overlay(_ module: Module, text: KnowledgeText,
                                      anchors: [UUID: Anchor<CGRect>], proxy: GeometryProxy) -> some View {
        if let selected, let location = anchors[selected],
           let sentence = text.sentences.first(where: { $0.id == selected }) {
            let current = Dictionary(uniqueKeysWithValues: module.activeNotes.map { ($0.id, $0) })
            let notes = sentence.noteIDs.compactMap { current[$0] }
            let anchor = proxy[location]
            if anchor.intersects(CGRect(origin: .zero, size: proxy.size)) {
                KnowledgePopover(notes: notes, archived: module.isArchived, anchor: anchor,
                                  viewport: proxy.size, close: close) { note, value in
                    if value == nil && notes.count == 1 && !reduce {
                        withAnimation(.easeOut(duration: 0.2)) { removing = selected }
                        try? await Task.sleep(for: .milliseconds(200))
                    }
                    defer { removing = nil }
                    let receipt = try await model.editNote(moduleID: moduleID, note: note, text: value)
                    close()
                    if let receipt, let latest = self.module?.activeNotes {
                        withAnimation(reduce ? nil : .easeOut(duration: 0.24)) {
                            undo = Undo(receipt: receipt, snapshot: latest)
                        }
                    }
                }
                .id(selected)
                .transition(reduce ? .identity : .asymmetric(insertion: .opacity.combined(with: .offset(y: -6))
                    .combined(with: .scale(scale: 0.97, anchor: UnitPoint(x: 36.0 / 460, y: 0))),
                    removal: .opacity.combined(with: .offset(y: -4))))
            }
        } else if let hintStep, text.hasPreviousText, let first = text.sentences.first, let location = anchors[first.id] {
            let anchor = proxy[location]
            ModuleMoveHint(step: hintStep, onNext: onAdvanceHint)
                .offset(x: max(0, min(anchor.minX - 14, proxy.size.width - 296)), y: anchor.maxY + 10)
        }
    }

    private func toggle(_ id: UUID) {
        if selected == id { close() }
        else { withAnimation(reduce ? nil : .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.2)) { selected = id } }
    }

    private func close() {
        withAnimation(reduce ? nil : .easeIn(duration: 0.12)) { selected = nil }
    }

    private func footer(_ metrics: KnowledgeMetrics) -> some View {
        HStack(spacing: 14) {
            Button("Edit") { close(); edit() }.buttonStyle(SecondaryButtonStyle(size: .sm))
            Spacer(minLength: 0)
            if let undo {
                HStack(spacing: 10) {
                    Text(undo.receipt.notes.first?.removed == true ? "Note removed." : "Note changed.")
                        .font(.system(size: 13)).foregroundStyle(Theme.quiet)
                    Button("Undo") {
                        Task {
                            do { try await model.undoNotes(moduleID: moduleID, receipt: undo.receipt); self.undo = nil }
                            catch { model.errorMessage = error.localizedDescription }
                        }
                    }.buttonStyle(QuietButtonStyle(color: Theme.ink, size: .sm))
                }.transition(reduce ? .identity : .opacity.combined(with: .offset(y: 7)))
            }
        }.frame(minHeight: 30).padding(.horizontal, metrics.inset).padding(.vertical, 12)
    }

    private func plainNotes(_ module: Module, metrics: KnowledgeMetrics) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Text("\(Text("Couldn’t write the summary.").fontWeight(.semibold).foregroundStyle(Theme.ink)) These are your notes as they are.")
                    .font(.system(size: 14)).foregroundStyle(Theme.quiet)
                Spacer(minLength: 0)
                Button("Try again") { close(); model.knowledgeWriter.update(module, app: model) }
                    .buttonStyle(SecondaryButtonStyle(size: .sm))
            }.padding(.horizontal, 44).padding(.vertical, 13)
            Rectangle().fill(Theme.border).frame(height: 1)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(module.activeNotes) { note in
                    if note.id != module.activeNotes.first?.id { Divider() }
                    Button { toggle(note.id) } label: {
                        Text(verbatim: note.text).font(.system(size: 15)).lineSpacing(4).foregroundStyle(Theme.ink)
                            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                            .padding(.vertical, 9).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .anchorPreference(key: KnowledgeAnchors.self, value: .bounds) { [note.id: $0] }
                }
            }.padding(.horizontal, metrics.inset).padding(.vertical, 14)
        }
    }

    private var copyPrompt: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Already told Claude all this?").font(Theme.body.weight(.semibold))
                Text("Copy a message that tells Claude to pass it on through the Lectern tools.")
                    .font(Theme.body).foregroundStyle(Theme.quiet)
            }
            Spacer(minLength: 0)
            Button(copied ? "Copied" : "Copy for Claude", action: copyForClaude)
                .buttonStyle(SecondaryButtonStyle())
        }.padding(.top, 16).overlay(alignment: .top) { Divider() }
    }

    private func copyForClaude() {
        let name = model.module(moduleID)?.name ?? "my module"
        let message = """
        Please use the Lectern tool add_module_notes to tell Lectern what you know about my module \(name).

        Go through what I told you about this module and the files I gave you. Write short sentences, one fact each: how the exam works, what my professor focused on, how I want my cards and practice questions, tips from other students.

        Only pass on what I actually told you or what is in the files. Don't guess.
        """
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(message, forType: .string)
    }
}

struct ModuleGoodToTell: View {
    var messageDraft: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let prompts: [(String, String, String)] = [
        ("How does the exam work?", "How long is it, which tasks come up, what can you bring?", #"exam (is|has|takes|will)|\d+ min|closed book|open book|multiple choice|klausur"#),
        ("What did the professor focus on?", "And what never comes up?", #"\bprof(essor)?\b|lecturer|never|stressed|focus"#),
        ("How should your cards be?", "Short or detailed? What annoys you?", #"\bcards?\b"#),
        ("How should practice questions be?", "Like in old exams? With a case, or just numbers?", #"practi[cs]e|exercises"#),
        ("What do other students say?", "Tips from people who took this exam.", #"friend|other students|last year|took (it|the exam)"#)
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Good to tell").font(Theme.heading(18)).padding(.bottom, 10)
            ForEach(Array(prompts.enumerated()), id: \.offset) { _, prompt in
                let checked = messageDraft.range(of: prompt.2, options: [.regularExpression, .caseInsensitive]) != nil
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: checked ? "checkmark" : "")
                        .font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.onAccent)
                        .frame(width: 18, height: 18)
                        .background(checked ? Theme.accent : .clear, in: Circle())
                        .overlay(Circle().strokeBorder(checked ? .clear : Theme.borderStrong, lineWidth: 1.5))
                        .padding(.top, 2)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: checked)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(prompt.0).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink)
                        Text(prompt.1).font(.system(size: 13.5)).foregroundStyle(Theme.quiet)
                    }
                }.padding(.vertical, 11).frame(maxWidth: .infinity, alignment: .leading).overlay(alignment: .top) { Divider() }
            }
        }
    }
}

struct ModuleNotesReceipt: View {
    let receipt: ModuleNoteReceipt
    var onOpenNotes: (() -> Void)? = nil
    var onUndo: () -> Void
    var undone = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var landed = false

    var body: some View {
        Group {
            if undone {
                Text("Undone. I won’t note this again.").font(Theme.small).foregroundStyle(Theme.quiet)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: Radius.s).fill(Theme.ink).frame(width: 7, height: 7)
                        Text("Noted").font(Theme.body.weight(.semibold))
                    }.padding(.horizontal, 12).padding(.vertical, 10)
                    Divider()
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(visibleNotes.enumerated()), id: \.element.id) { index, note in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(note.text).font(Theme.body).foregroundStyle(Theme.ink)
                                Text(note.sourceLabel).font(Theme.small).foregroundStyle(Theme.quiet)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 9)
                                .overlay(alignment: .top) { if index > 0 { Divider() } }
                        }
                        if receipt.notes.count > 6 {
                            Text("and \(receipt.notes.count - 4) more").font(Theme.small).foregroundStyle(Theme.quiet)
                                .padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading).overlay(alignment: .top) { Divider() }
                        }
                    }.padding(.horizontal, 12)
                    Divider()
                    HStack {
                        if let onOpenNotes { Button("See all notes", action: onOpenNotes).buttonStyle(LinkButtonStyle(size: .sm)) }
                        Spacer(minLength: 0)
                        Button("Undo", action: onUndo).buttonStyle(QuietButtonStyle(size: .sm))
                    }.padding(.horizontal, 12).padding(.vertical, 5).frame(minHeight: 36)
                }
                .foregroundStyle(Theme.ink).panel(padding: 0, stroke: Theme.borderStrong)
                .opacity(landed || reduceMotion ? 1 : 0).offset(y: landed || reduceMotion ? 0 : -6)
                .onAppear { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.3)) { landed = true } }
                .accessibilityElement(children: .contain).accessibilityLabel("Noted")
            }
        }
    }
    private var visibleNotes: [ModuleNote] { Array(receipt.notes.prefix(receipt.notes.count > 6 ? 4 : 6)) }
}

extension ModuleNote {
    var visibleEvidence: [String] { evidence.filter { !$0.hasPrefix("Before: ") } }
    var sourceLabel: String {
        guard let before = evidence.first(where: { $0.hasPrefix("Before: ") }) else { return source }
        return source + ", before: " + before.dropFirst("Before: ".count)
    }
}

private struct KnowledgeSkeleton: View {
    let gap: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var pulse = false
    private let lengths: [[CGFloat]] = [[0.96, 0.88, 0.41], [0.92, 0.97, 0.63], [0.94, 0.38]]
    var body: some View {
        VStack(alignment: .leading, spacing: gap) {
            ForEach(lengths, id: \.self) { lines in
                VStack(alignment: .leading, spacing: 11) {
                    ForEach(lines, id: \.self) { length in
                        GeometryReader { proxy in
                            RoundedRectangle(cornerRadius: Radius.s).fill(Theme.borderStrong)
                                .frame(width: proxy.size.width * length)
                        }.frame(height: 15)
                    }
                }.padding(.vertical, 11)
            }
        }
        .opacity(reduce ? 0.6 : pulse ? 1 : 0.25)
        .onAppear { if !reduce { withAnimation(.easeInOut(duration: 1).repeatForever()) { pulse = true } } }
        .accessibilityElement(children: .ignore).accessibilityLabel("Writing the summary")
    }
}
