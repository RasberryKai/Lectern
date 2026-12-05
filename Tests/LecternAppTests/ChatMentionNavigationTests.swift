import Testing
@testable import LecternApp

@MainActor
struct ChatMentionNavigationTests {
    @Test func filteringHighlightsFirstMatchBeforeArrowNavigation() {
        var navigation = ChatMentionNavigation<String>()
        let allRows = ["all-slides", "slide-1", "slide-2", "slide-12"]
        navigation.move(by: 1, query: "", rowIDs: allRows)
        navigation.move(by: 1, query: "", rowIDs: allRows)
        #expect(navigation.highlight(query: "", rowIDs: allRows)?.rowID == "slide-2")

        let filteredRows = ["slide-1", "slide-12"]
        #expect(navigation.highlight(query: "slide 1", rowIDs: filteredRows)?.rowID == "slide-1")
        navigation.move(by: 1, query: "slide 1", rowIDs: filteredRows)
        navigation.reset(unlessQueryIs: "slide 1")
        #expect(navigation.highlight(query: "slide 1", rowIDs: filteredRows)?.rowID == "slide-12")
        navigation.move(by: -1, query: "slide 1", rowIDs: filteredRows)
        #expect(navigation.highlight(query: "slide 1", rowIDs: filteredRows)?.rowID == "slide-1")
    }

    @Test func navigationStaysWithinMatchesAndHandlesEmptyResults() {
        var navigation = ChatMentionNavigation<String>()
        let rows = ["slide-1", "slide-12"]
        navigation.move(by: -1, query: "1", rowIDs: rows)
        #expect(navigation.highlight(query: "1", rowIDs: rows)?.rowID == "slide-1")
        navigation.move(by: 1, query: "1", rowIDs: rows)
        navigation.move(by: 1, query: "1", rowIDs: rows)
        #expect(navigation.highlight(query: "1", rowIDs: rows)?.rowID == "slide-12")
        navigation.move(by: 1, query: "xyz", rowIDs: [])
        #expect(navigation.highlight(query: "xyz", rowIDs: []) == nil)
        navigation.reset(unlessQueryIs: "xyz")
        #expect(navigation.highlight(query: "1", rowIDs: rows)?.rowID == "slide-1")
    }

    @Test func resultChangesKeepExistingHighlightByRowIdentity() {
        var navigation = ChatMentionNavigation<String>()
        navigation.move(by: 1, query: "1", rowIDs: ["slide-1", "slide-12"])
        #expect(navigation.highlight(query: "1", rowIDs: ["slide-11", "slide-1", "slide-12"])?.rowID == "slide-12")
        #expect(navigation.highlight(query: "1", rowIDs: ["slide-1"])?.rowID == "slide-1")
        navigation.reset()
        #expect(navigation.highlight(query: "1", rowIDs: ["slide-1", "slide-12"])?.rowID == "slide-1")
    }
}
