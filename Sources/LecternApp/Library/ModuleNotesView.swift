import AppKit
import LecternCore
import SwiftUI

/// The flat module memory, shared by every AI entry point. Ordering belongs to Module.activeNotes.
struct ModuleNotesView: View {
    @Environment(AppModel.self) private var model
    let moduleID: UUID
    var messageDraft: String = ""
    var freshNoteIDs: Set<UUID> = []
    var hintStep: Int? = nil
    var onAdvanceHint: () -> Void = {}
    @State private var selection: UUID?
    @State private var query = ""
    @FocusState private var searching: Bool
    @State private var adding = false
    @State private var draft = ""
    @State private var saving = false
    @State private var error: String?
    @State private var copied = false
    @State private var panelWidth: CGFloat = 0
    @FocusState private var draftFocused: Bool

    private var notes: [ModuleNote] { model.module(moduleID)?.activeNotes ?? [] }
    private var archived: Bool { model.module(moduleID)?.isArchived ?? false }

    var body: some View {
        ScrollViewReader { proxy in
            HStack(alignment: .top, spacing: 20) {
                index(proxy).frame(width: 310)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if !notes.isEmpty {
                            Text("Notes").font(Theme.heading(26))
                        }
                        if let hintStep, panelWidth < 720 {
                            ModuleMoveHint(step: hintStep, width: min(296, max(240, panelWidth)),
                                           pointerBelow: true, onNext: onAdvanceHint)
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            if notes.isEmpty && !adding {
                                ModuleGoodToTell(messageDraft: messageDraft)
                            } else {
                                ForEach(Array(notes.enumerated()), id: \.element.id) { index, note in
                                    ModuleEditableNote(note: note, fresh: freshNoteIDs.contains(note.id), disabled: archived,
                                                       first: index == 0, save: { text in
                                        try await model.editNote(moduleID: moduleID, id: note.id, text: text)
                                    })
                                    .background(selection == note.id ? Theme.inset : .clear)
                                    .id(note.id.uuidString)
                                    .modifier(ModuleNoteLanding(active: freshNoteIDs.contains(note.id),
                                        index: notes.prefix(index).count { freshNoteIDs.contains($0.id) }))
                                }
                            }
                            if adding {
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(alignment: .top, spacing: 12) {
                                        TextField("Write a note", text: $draft, axis: .vertical)
                                            .textFieldStyle(.plain).font(.system(size: 15)).lineSpacing(4)
                                            .foregroundStyle(Theme.ink).focused($draftFocused)
                                            .onSubmit { finishAdding() }
                                            .onKeyPress(.return) { finishAdding(); return .handled }
                                        Button { adding = false; draft = "" } label: { Image(systemName: "xmark").frame(width: 28, height: 24) }
                                            .buttonStyle(QuietButtonStyle(color: Theme.faint, size: .sm)).accessibilityLabel("Remove empty note")
                                    }
                                    Text("You").font(.system(size: 12.5)).foregroundStyle(Theme.quiet)
                                }
                                .padding(.vertical, 10).overlay(alignment: .top) { Divider() }.id("new-note")
                            }
                            if !archived {
                                Button("Add a note") {
                                    selection = nil
                                    adding = true
                                    draftFocused = true
                                }
                                .buttonStyle(QuietButtonStyle(color: Theme.accentText))
                                .padding(.top, 12).frame(maxWidth: .infinity, alignment: .leading)
                                .overlay(alignment: .top) { Divider() }
                                .disabled(saving)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { panelWidth = $0 }
                        .overlay(alignment: .topLeading) {
                            if let hintStep, panelWidth >= 720 {
                                ModuleMoveHint(step: hintStep, onNext: onAdvanceHint)
                                    .offset(x: 400, y: hintStep == 0 ? 14 : 88)
                            }
                        }
                        if let error { ErrorBanner(message: error) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 40).padding(.top, 34).padding(.bottom, 44)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).panel(padding: 0)
                .onChange(of: draftFocused) { _, focused in if !focused && adding { finishAdding() } }
                .task(id: adding) {
                    if adding {
                        draftFocused = true
                        proxy.scrollTo("new-note", anchor: .bottom)
                    }
                }
            }
        }
    }

    private func index(_ proxy: ScrollViewProxy) -> some View {
        let matches = notes.filter { query.isEmpty || $0.text.localizedStandardContains(query) || $0.source.localizedStandardContains(query) }
        return VStack(alignment: .leading, spacing: 0) {
            if !notes.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.quiet)
                    TextField("Find a note or source", text: $query)
                        .textFieldStyle(.plain).font(Theme.selectionLabel).focused($searching)
                }.lecternField(height: 34, focus: $searching, accentFocus: true)
                    .padding([.top, .horizontal], 1).padding(.bottom, 12)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    Text("About your exam and how you learn. Every card, answer and practice question follows all of it.")
                        .font(Theme.selectionLabel).foregroundStyle(Theme.quiet)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.bottom, 12)
                    if notes.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Already told Claude all this?").font(Theme.body.weight(.semibold))
                            Text("Copy a message that tells Claude to pass it on through the Lectern tools.")
                                .font(Theme.body).foregroundStyle(Theme.quiet)
                            Button(copied ? "Copied" : "Copy for Claude", action: copyForClaude)
                                .buttonStyle(SecondaryButtonStyle())
                        }.padding(.horizontal, 12).padding(.top, 12)
                    } else if matches.isEmpty {
                        Text("Nothing found.").font(Theme.selectionLabel).foregroundStyle(Theme.quiet).padding(.horizontal, 12)
                    }
                    ForEach(matches) { note in
                        ModuleIndexLink(title: note.text, subtitle: note.source, current: selection == note.id) {
                            selection = note.id
                            proxy.scrollTo(note.id.uuidString, anchor: .top)
                        }.lineLimit(2)
                    }
                }.padding(1)
            }
        }
    }

    private func finishAdding() {
        guard adding, !saving else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { adding = false; draft = ""; return }
        saving = true
        Task {
            do {
                try await model.editNote(moduleID: moduleID, id: nil, text: text)
                adding = false; draft = ""; draftFocused = false; error = nil
            } catch { self.error = error.localizedDescription }
            saving = false
        }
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

private struct ModuleEditableNote: View {
    let note: ModuleNote
    let fresh: Bool
    let disabled: Bool
    let first: Bool
    let save: (String?) async throws -> Void
    @State private var text = ""
    @State private var evidenceExpanded = false
    @State private var saving = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .top, spacing: 12) {
                TextField("Write a note", text: $text, axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 15)).lineSpacing(4)
                    .foregroundStyle(Theme.ink).focused($focused).disabled(disabled)
                    .onSubmit { focused = false; persist(text) }
                    .onKeyPress(.return) { focused = false; persist(text); return .handled }
                if !disabled {
                    Button { persist(nil) } label: { Image(systemName: "xmark").font(.system(size: 12)).frame(width: 28, height: 24) }
                        .buttonStyle(QuietButtonStyle(color: Theme.faint, size: .sm))
                        .accessibilityLabel("Remove note").disabled(saving)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if fresh { Circle().fill(Theme.ai).frame(width: 6, height: 6) }
                if note.visibleEvidence.isEmpty {
                    Text(note.sourceLabel).font(.system(size: 12.5)).foregroundStyle(fresh ? Theme.ai : Theme.quiet)
                } else {
                    Button { evidenceExpanded.toggle() } label: {
                        Text(note.sourceLabel).font(.system(size: 12.5)).multilineTextAlignment(.leading)
                    }
                    .buttonStyle(LinkButtonStyle(color: fresh ? Theme.ai : Theme.quiet, size: .sm))
                    .accessibilityValue(evidenceExpanded ? "Expanded" : "Collapsed")
                }
            }
            if evidenceExpanded {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(note.visibleEvidence.enumerated()), id: \.offset) { _, item in
                        Text("• \(item)").font(.system(size: 12.5)).foregroundStyle(Theme.ink)
                    }
                }.padding(.leading, 18).padding(.top, 4)
            }
            if let error { Text(error).font(Theme.small).foregroundStyle(Theme.bad) }
        }
        .padding(.vertical, first ? 0 : 10).padding(.bottom, first ? 10 : 0)
        .overlay(alignment: .top) { if !first { Divider().overlay(focused ? Theme.ink : Theme.border) } }
        .onAppear { text = note.text }
        .onChange(of: note.text) { _, value in if !focused { text = value } }
        .onChange(of: focused) { _, value in if !value && text != note.text { persist(text) } }
    }

    private func persist(_ value: String?) {
        guard !saving else { return }
        let cleaned = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned == note.text { return }
        saving = true
        Task {
            do { try await save(cleaned?.isEmpty == true ? nil : cleaned); error = nil }
            catch { self.error = error.localizedDescription }
            saving = false
        }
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

struct ModuleNoteLanding: ViewModifier {
    let active: Bool
    let index: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var landed = false
    func body(content: Content) -> some View {
        content.opacity(!active || landed || reduceMotion ? 1 : 0).offset(y: !active || landed || reduceMotion ? 0 : -6)
            .onAppear { land() }.onChange(of: active) { _, _ in land() }
    }
    private func land() {
        guard active else { landed = false; return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.3).delay(0.7 + Double(index) * 0.26)) { landed = true }
    }
}

private extension ModuleNote {
    var visibleEvidence: [String] { evidence.filter { !$0.hasPrefix("Before: ") } }
    var sourceLabel: String {
        guard let before = evidence.first(where: { $0.hasPrefix("Before: ") }) else { return source }
        return source + ", before: " + before.dropFirst("Before: ".count)
    }
}
