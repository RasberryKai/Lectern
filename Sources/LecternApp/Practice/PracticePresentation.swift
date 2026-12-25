import AppKit
import LecternCore

/// Display-only projection. The original facts and question stay available to the
/// source viewer, worked-answer request, grading and history.
enum PracticePresentation {
    static func context(_ task: PracticeTask) -> String {
        guard task.parts.count > 1 else { return "" }
        // Indexed tasks prepend a generated page label before the shared stem.
        let stem = task.facts.replacing(/^\s*Page \d+\s*(?:\n|$)/, with: "")
        return prompt(stem)
    }

    static func prompt(_ source: String) -> String {
        // A complete, standalone bibliography line only. Keep numbered instructions,
        // in-sentence references and citations that are the only available content.
        guard let citation = source.prefixMatch(of: #/
            (?i) ^ \h* (?: \d+ [.)] \h+ )?
            (?: chapter | ch\. ) \h+ \d+ (?: \. \d+ )* \h* , \h*
            (?: problem | exercise ) \h+ \d+ (?: \. \d+ )* \h* , \h*
            (?: p\. | page ) \h* \d+ \.? \h* \R
            /#) else { return source }
        let rest = source[citation.range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? source : rest
    }

    static func needsPage(_ item: PracticeSession.Item, comparison: PracticeComparison.State) -> Bool {
        let task = item.task
        if task.requiresOriginal == true || comparison == .missingContext || comparison == .failed { return true }
        if PracticeEquation.needsSource(task.facts) || PracticeEquation.needsSource(item.part.prompt) { return true }
        let question = PracticeWorkedQuestion(stem: task.facts, question: item.part.prompt)
        return question.needsSource || (task.facts + "\n" + item.part.prompt).contains(
            /(?i)\b(?:fig\.|figure|diagram|graph|chart|table|illustration|exhibit|plot|image)\s*(?:\d+|below|above|provided|shown)\b/)
    }

    // The screen owns the shortcut so SwiftUI can reuse the footer across visits.
    @MainActor static func handleExerciseKey(
        _ event: NSEvent, editing: Bool, session: PracticeSession,
        select: (Int, PracticeSession.Item) -> Void,
        perform: (PracticeSession.PrimaryAction, PracticeSession.Item) -> Void
    ) -> Bool {
        guard event.keyCode == Key.tab || Key.isReturn(event) else { return false }
        let modifiers = Key.modifiers(event)
        // Holding Return on the final grade must not activate the recap's default button.
        if Key.isReturn(event), modifiers.isEmpty, !editing, event.isARepeat { return true }
        guard let item = session.current, !session.saving,
              !(event.window?.firstResponder is NSPopUpButton),
              (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        if event.keyCode == Key.tab, modifiers.isEmpty || modifiers == .shift {
            // Preserve normal field traversal inside a numeric group before switching parts.
            if editing, item.part.locallyKeyed, let index = session.focusedNumber,
               session.answers.indices.contains(index + (modifiers == .shift ? -1 : 1)) { return false }
            let parts = item.task.visibleParts
            guard parts.count > 1, let position = parts.firstIndex(of: item.index) else { return false }
            let next = position + (modifiers == .shift ? -1 : 1)
            guard parts.indices.contains(next) else { return false }
            if !event.isARepeat { select(parts[next], item) }
            return true
        }
        guard Key.isReturn(event), modifiers.isEmpty, !editing,
              let action = session.primaryAction(for: item) else { return false }
        perform(action, item)
        return true
    }

    // KeyMonitor already scopes events to this window and excludes sheets and modals.
    static func handleEscape(_ event: NSEvent, editing: Bool) -> Bool {
        guard event.keyCode == Key.escape, Key.modifiers(event).isEmpty, let window = event.window else { return false }
        if SolveOrderingDragCancellation.cancel(in: window) { return true }
        if let text = window.firstResponder as? NSTextView, text.hasMarkedText() { return false }
        if window.firstResponder is NSPopUpButton { return false }
        if editing { window.makeFirstResponder(nil) }
        return true
    }
}
