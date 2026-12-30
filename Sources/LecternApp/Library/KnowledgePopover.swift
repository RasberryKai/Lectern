import AppKit
import LecternCore
import SwiftUI

struct KnowledgePopover: View {
    let notes: [ModuleNote]
    let archived: Bool
    let anchor: CGRect
    let viewport: CGSize
    let close: () -> Void
    let save: (ModuleNote, String?) async throws -> Void
    @State private var height: CGFloat = 0
    @State private var editing: UUID?
    @State private var draft = ""
    @State private var expanded = Set<UUID>()
    @State private var saving = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        let width = min(460, max(1, viewport.width - 40))
        let left = min(max(20, anchor.height > 45 ? 30 : anchor.minX - 14), viewport.width - width - 20)
        let below = viewport.height - anchor.maxY - 7
        let above = anchor.minY - 7
        let size = min(height, max(100, max(below, above)))
        let y = below >= size || below >= above ? anchor.maxY + 7 : above - size
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(notes) { note in
                    if note.id != notes.first?.id { Rectangle().fill(Theme.border).frame(height: 1) }
                    VStack(alignment: .leading, spacing: 7) {
                        if editing == note.id { editor(note) } else { row(note) }
                    }
                    .padding(.horizontal, 18).padding(.top, 15).padding(.bottom, 10)
                }
                if let error { ErrorBanner(message: error).padding(10) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: width, height: max(1, size))
        .panel(padding: 0, stroke: Theme.borderStrong)
        .shadow(color: Theme.shadow.opacity(0.22), radius: 18, y: 14)
        .disabled(saving)
        .background(KeyMonitor { event, _ in
            guard event.keyCode == Key.escape else { return false }
            if editing != nil { editing = nil } else { close() }
            return true
        })
        .background(OutsideNoteClick(anchor: anchor.offsetBy(dx: -left, dy: -y), close: close))
        .accessibilityElement(children: .contain).accessibilityLabel("Full note")
        .offset(x: left, y: y)
    }

    private func row(_ note: ModuleNote) -> some View {
        Group {
            Text(verbatim: note.text).font(.system(size: 15)).lineSpacing(5)
                .foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 14) {
                if note.visibleEvidence.isEmpty {
                    Text(verbatim: note.sourceLabel).font(.system(size: 12.5)).foregroundStyle(Theme.faint)
                } else {
                    Button {
                        if !expanded.insert(note.id).inserted { expanded.remove(note.id) }
                    } label: {
                        Text(verbatim: note.sourceLabel).font(.system(size: 12.5)).underline(color: Theme.borderStrong)
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(QuietButtonStyle(color: Theme.faint, size: .sm))
                    .accessibilityValue(expanded.contains(note.id) ? "Expanded" : "Collapsed")
                }
                Spacer(minLength: 0)
                if !archived {
                    action("Change") { draft = note.text; editing = note.id; error = nil }
                    action("Remove") { persist(note, nil) }
                }
            }
            if expanded.contains(note.id) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(note.visibleEvidence.enumerated()), id: \.offset) { _, item in
                        Text(verbatim: item).font(.system(size: 13)).lineSpacing(4).frame(minHeight: 20)
                    }
                }
                .foregroundStyle(Theme.quiet).padding(.leading, 14)
                .overlay(alignment: .leading) { Theme.borderStrong.frame(width: 2) }
                .padding(.bottom, 4)
            }
        }
    }

    private func editor(_ note: ModuleNote) -> some View {
        Group {
            TextField("Note", text: $draft, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 15)).lineSpacing(5)
                .padding(.vertical, 5).lecternField(focus: $focused)
                .padding(.horizontal, -8).padding(.top, -5)
                .onKeyPress(.return) { persist(note, draft); return .handled }
                .onSubmit { persist(note, draft) }
                .task { focused = true }
            HStack(spacing: 14) {
                Spacer()
                action("Cancel") { editing = nil }
                Button("Save") { persist(note, draft) }.buttonStyle(PrimaryButtonStyle(size: .sm))
            }
        }
    }

    private func action(_ label: String, perform: @escaping () -> Void) -> some View {
        NoteAction(label: label, perform: perform)
    }

    private struct NoteAction: View {
        let label: String
        let perform: () -> Void
        @State private var hovered = false

        var body: some View {
            Button(action: perform) {
                Text(label).font(.system(size: 12.5)).underline(hovered)
            }
            .buttonStyle(QuietButtonStyle(color: Theme.ink, size: .sm)).fixedSize()
            .onHover { hovered = $0 }
        }
    }

    private func persist(_ note: ModuleNote, _ value: String?) {
        guard !saving else { return }
        let cleaned = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned == note.text { editing = nil; return }
        saving = true
        Task {
            defer { saving = false }
            do { try await save(note, cleaned?.isEmpty == true ? nil : cleaned) }
            catch { self.error = error.localizedDescription }
        }
    }
}

/// Observe clicks without consuming the event, so another highlight or the
/// sidebar still responds on the first click.
private struct OutsideNoteClick: NSViewRepresentable {
    let anchor: CGRect
    let close: () -> Void
    func makeNSView(context: Context) -> Monitor { Monitor() }
    func updateNSView(_ view: Monitor, context: Context) { view.anchor = anchor; view.close = close }
    static func dismantleNSView(_ view: Monitor, coordinator: ()) { view.stop() }

    final class Monitor: NSView {
        var anchor = CGRect.zero
        var close: (() -> Void)?
        var token: Any?
        override var isFlipped: Bool { true }
        override func viewDidMoveToWindow() {
            stop()
            guard window != nil else { return }
            token = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, event.window === self.window else { return }
                    let point = self.convert(event.locationInWindow, from: nil)
                    if !self.bounds.contains(point) && !self.anchor.contains(point) { self.close?() }
                }
                return event
            }
        }
        func stop() {
            if let token { NSEvent.removeMonitor(token); self.token = nil }
        }
    }
}
