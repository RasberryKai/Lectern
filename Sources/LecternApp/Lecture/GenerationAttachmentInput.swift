import AppKit
import LecternCore
import SwiftUI
import UniformTypeIdentifiers

nonisolated struct GenerationAttachmentFailure: Identifiable {
    let id = UUID()
    let name: String
    let message: String
}

extension ChatImageInput {
    nonisolated var generationFilename: String {
        switch self {
        case .file(let url): url.lastPathComponent
        case .data(_, let filename): filename
        }
    }

    nonisolated func loadForGeneration() throws -> GenerationSupportingFile {
        switch self {
        case .file(let url): try GenerationSupportingFile.load(from: url)
        case .data(let data, let filename): try GenerationSupportingFile.loadImage(data, named: filename)
        }
    }

    static func generationAttachments(on pasteboard: NSPasteboard) -> [Self] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty { return urls.map(Self.file) }
        return attachments(on: pasteboard)
    }
}

/// Receive files across the composer, including over the native instructions editor.
struct GenerationAttachmentDrop: NSViewRepresentable {
    let enabled: Bool
    @Binding var isTargeted: Bool
    let receive: ([ChatImageInput]) -> Bool

    func makeNSView(context: Context) -> DropView {
        let view = DropView()
        view.registerForDraggedTypes([.fileURL, .png, .tiff, NSPasteboard.PasteboardType(UTType.image.identifier)])
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: DropView, context: Context) {
        view.enabled = enabled
        view.target = { isTargeted = $0 }
        view.receive = receive
    }

    final class DropView: NSView {
        var enabled = false
        var target: (Bool) -> Void = { _ in }
        var receive: ([ChatImageInput]) -> Bool = { _ in false }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { updateTarget(sender) }
        override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { updateTarget(sender) }
        override func draggingExited(_ sender: (any NSDraggingInfo)?) { target(false) }
        override func draggingEnded(_ sender: any NSDraggingInfo) { target(false) }

        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            target(false)
            guard enabled else { return false }
            return receive(ChatImageInput.generationAttachments(on: sender.draggingPasteboard))
        }

        private func updateTarget(_ sender: any NSDraggingInfo) -> NSDragOperation {
            let accepted = enabled && sender.draggingSourceOperationMask.contains(.copy)
            target(accepted)
            return accepted ? .copy : []
        }
    }
}

struct GenerationInstructionsEditor: NSViewRepresentable {
    static let fontSize: CGFloat = 15
    @Binding var text: String
    let editable: Bool
    let receive: ([ChatImageInput]) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        let editor = Editor(frame: .zero)
        editor.delegate = context.coordinator
        editor.drawsBackground = false
        editor.isRichText = false
        editor.importsGraphics = false
        editor.font = .systemFont(ofSize: Self.fontSize)
        editor.textColor = .labelColor
        editor.textContainerInset = NSSize(width: 0, height: 3)
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.setAccessibilityLabel("Additional instructions")
        editor.setAccessibilityPlaceholderValue("What should these cards focus on?")
        scroll.documentView = editor
        editor.unregisterDraggedTypes()
        editor.registerForDraggedTypes([.string])
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let editor = scroll.documentView as? Editor else { return }
        if editor.string != text { editor.string = text }
        editor.isEditable = editable
        editor.receive = receive
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: GenerationInstructionsEditor
        init(_ parent: GenerationInstructionsEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            parent.text = editor.string
        }
    }

    final class Editor: NSTextView {
        var receive: ([ChatImageInput]) -> Bool = { _ in false }
        private var focusedOnOpen = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, !focusedOnOpen else { return }
            focusedOnOpen = true
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window, self.isEditable else { return }
                window.makeFirstResponder(self)
            }
        }

        override func paste(_ sender: Any?) {
            let inputs = ChatImageInput.generationAttachments(on: .general)
            if inputs.isEmpty {
                super.paste(sender)
            } else if isEditable, !receive(inputs) {
                NSSound.beep()
            }
        }
    }
}
