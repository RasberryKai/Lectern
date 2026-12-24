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
