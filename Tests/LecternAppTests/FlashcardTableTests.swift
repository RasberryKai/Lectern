import Testing
@testable import LecternApp

@MainActor
struct FlashcardTableTests {
    @Test func detectsTableOnCardAndPreservesTeX() {
        let back = #"""
        | Problem | Constraint | Term added to \(f\) |
        |---|---|---|
        | Maximum | \(g(x,y) \ge 0\) | \(+\lambda g(x,y)\) |
        | Maximum | \(g(x,y) \le 0\) | \(-\lambda g(x,y)\) |
        | Minimum | \(g(x,y) \le 0\) | \(+\lambda g(x,y)\) |
        | Minimum | \(g(x,y) \ge 0\) | \(-\lambda g(x,y)\) |

        Use \(\lambda \ge 0\) throughout.
        """#
        #expect(RenderedCardText(text: back, size: 17, emphasized: false).showsRenderedPreview)
        #expect(ChatMarkdown.containsTable(back))
        let html = ChatMarkdown.html(back)
        #expect(html.components(separatedBy: "<tr>").count == 6)
        #expect(html.contains(#"\(+\lambda g(x,y)\)"#))
        #expect(html.contains("Use "))
    }

    @Test func doesNotTreatPipeProseOrCodeAsTables() {
        #expect(!ChatMarkdown.containsTable("A | B"))
        #expect(!ChatMarkdown.containsTable("```\n| A | B |\n|---|---|\n|C|D|\n```"))
        #expect(!RenderedCardText(text: "Ordinary front", size: 20, emphasized: true).showsRenderedPreview)
    }
}
