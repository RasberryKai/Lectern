import AppKit
import SwiftUI

/// NSTextView keeps normal editing/selection while giving Return one unambiguous meaning.
struct ChatComposerTextView: NSViewRepresentable {
    static let minimumHeight: CGFloat = 28
    static let fontSize: CGFloat = 13.5

    static func owns(_ responder: NSResponder?) -> Bool { responder is ComposerEditor }
    @Binding var text: String
    @Binding var height: CGFloat
    @Binding var hasContentAbove: Bool
    var placeholder: String
    var inputLabel = "Ask AI message"
    var isQuestionAnswer = false
    var sourceRange: NSRange?
    var focused: Bool
    var editable: Bool
    var onFocus: (Bool) -> Void
    var onSend: () -> Void
    var onMenuKey: (UInt16) -> Bool
    var onFlashcardKey: (NSEvent) -> Bool
    /// Without these, a paste goes into the text as usual.
    var onImages: (([ChatImageInput]) -> Void)?
    var onPastedTextAttachment: ((String) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.contentView.postsBoundsChangedNotifications = true
        let editor = ComposerEditor()
        editor.delegate = context.coordinator
        editor.font = .systemFont(ofSize: Self.fontSize)
        editor.textColor = .labelColor
        editor.backgroundColor = .clear
        editor.drawsBackground = false
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.textContainerInset = NSSize(width: 0, height: isQuestionAnswer ? 4 : 5)
        if isQuestionAnswer {
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = Self.fontSize * 1.45
            paragraph.maximumLineHeight = paragraph.minimumLineHeight
            editor.defaultParagraphStyle = paragraph
            editor.typingAttributes[.paragraphStyle] = paragraph
            editor.textColor = NSColor(Theme.ink)
        }
        editor.textContainer?.lineFragmentPadding = 0
        editor.setAccessibilityLabel(inputLabel)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        scroll.documentView = editor
        editor.widthChanged = { [weak coordinator = context.coordinator] in coordinator?.updateMetrics() }
        context.coordinator.observe(scroll)
        // The enclosing right pane owns image drops, including over this editor.
        editor.unregisterDraggedTypes()
        editor.registerForDraggedTypes([.string])
        editor.receiveImages = { [weak coordinator = context.coordinator] images in
            guard let handler = coordinator?.parent.onImages else { return false }
            handler(images)
            return true
        }
        editor.receivePastedTextAttachment = { [weak coordinator = context.coordinator] text in
            guard let handler = coordinator?.parent.onPastedTextAttachment else { return false }
            handler(text)
            return true
        }
        editor.focusChanged = { [weak coordinator = context.coordinator] focused in
            coordinator?.parent.onFocus(focused)
        }
        editor.command = { [weak coordinator = context.coordinator, weak editor] event in
            guard let coordinator, let editor, !editor.hasMarkedText() else { return false }
            if Key.isReturn(event), event.modifierFlags.contains(.shift) { return false }
            let modifiers = Key.modifiers(event)
            if [Key.up, Key.down, Key.escape].contains(event.keyCode), !modifiers.isEmpty { return false }
            if coordinator.parent.onMenuKey(event.keyCode) { return true }
            if coordinator.parent.onFlashcardKey(event) { return true }
            if Key.isReturn(event) {
                coordinator.parent.onSend(); return true
            }
            if event.keyCode == Key.escape {
                editor.window?.makeFirstResponder(nil)
                coordinator.parent.onFocus(false)
                return true
            }
            return false
        }
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let editor = scroll.documentView as? ComposerEditor else { return }
        if editor.string != text { editor.string = text }
        editor.isEditable = editable
        editor.setAccessibilityPlaceholderValue(placeholder)
        editor.unregisterDraggedTypes()
        editor.registerForDraggedTypes([.string])
        editor.wantsFocus = focused
        editor.updateSourceRangeHighlight(sourceRange)
        editor.focusIfNeeded()
        context.coordinator.updateMetrics()
    }
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ChatComposerTextView
        private weak var scroll: NSScrollView?
        private var updateQueued = false

        init(_ parent: ChatComposerTextView) { self.parent = parent }

        func observe(_ scroll: NSScrollView) {
            self.scroll = scroll
            NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged),
                                                   name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        }

        @objc private func boundsChanged() { updateMetrics() }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            parent.text = editor.string
            updateMetrics()
        }

        func updateMetrics() {
            guard !updateQueued else { return }
            updateQueued = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.updateQueued = false
                self.measure()
            }
        }

        private func measure() {
            guard let scroll, let editor = scroll.documentView as? NSTextView, editor.bounds.width > 0,
                  let container = editor.textContainer, let layout = editor.layoutManager,
                  let font = editor.font else { return }
            layout.ensureLayout(for: container)
            let lineHeight = layout.defaultLineHeight(for: font)
            let textHeight = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
            let lines = min(8, max(1, Int((textHeight / lineHeight).rounded())))
            let height = parent.isQuestionAnswer
                ? min(164, max(ChatComposerTextView.minimumHeight, ceil(textHeight + 8)))
                : ChatComposerTextView.minimumHeight + CGFloat(lines - 1) * ceil(lineHeight)
            if parent.height != height { parent.height = height }
            let hasContentAbove = scroll.contentView.bounds.minY > 1
            if parent.hasContentAbove != hasContentAbove { parent.hasContentAbove = hasContentAbove }
        }
    }
}
private final class ComposerEditor: NSTextView {
    var wantsFocus = false
    var widthChanged: (() -> Void)?

    override func setFrameSize(_ newSize: NSSize) {
        let changed = frame.width != newSize.width
        super.setFrameSize(newSize)
        if changed { widthChanged?() }
    }
    var command: ((NSEvent) -> Bool)?
    var focusChanged: ((Bool) -> Void)?
    var receiveImages: (([ChatImageInput]) -> Bool)?
    var receivePastedTextAttachment: ((String) -> Bool)?
    func updateSourceRangeHighlight(_ range: NSRange?) {
        guard let layoutManager, textStorage != nil else { return }
        let fullRange = NSRange(location: 0, length: (string as NSString).length)
        layoutManager.removeTemporaryAttribute(.underlineStyle, forCharacterRange: fullRange)
        layoutManager.removeTemporaryAttribute(.underlineColor, forCharacterRange: fullRange)
        guard let range, range.location >= 0, range.length > 0, NSMaxRange(range) <= fullRange.length else { return }
        layoutManager.addTemporaryAttribute(.underlineStyle,
                                            value: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue,
                                            forCharacterRange: range)
        layoutManager.addTemporaryAttribute(.underlineColor, value: NSColor.systemBlue.withAlphaComponent(0.7), forCharacterRange: range)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusIfNeeded()
    }
    func focusIfNeeded() {
        guard wantsFocus, isEditable else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.wantsFocus, self.isEditable,
                  let window = self.window, window.firstResponder !== self else { return }
            window.makeFirstResponder(self)
        }
    }
    override func paste(_ sender: Any?) {
        let images = ChatImageInput.attachments(on: .general)
        if isEditable, !images.isEmpty, receiveImages?(images) == true { return }
        if isEditable, let pastedText = NSPasteboard.general.string(forType: .string),
           pastedText.count > 500, receivePastedTextAttachment?(pastedText) == true {
            return
        }
        super.paste(sender)
    }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { focusChanged?(true) }
        return accepted
    }
    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { focusChanged?(false) }
        return accepted
    }
    override func keyDown(with event: NSEvent) {
        if command?(event) == true { return }
        super.keyDown(with: event)
    }
}
