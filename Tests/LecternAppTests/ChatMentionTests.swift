@testable import LecternApp
import Testing

@MainActor
struct ChatMentionTests {
    @Test func scopeChoicesRouteToDistinctActions() {
        let choices = ChatMention.scopeChoices(canPickSources: true)

        #expect(choices.map(\.label) == ["What I’m looking at", "All slides", "All cards", "Sources"])
        #expect(choices.map(\.action) == [.followScreen, .pin(.allSlides), .pin(.allCards), .openSources])
        #expect(Set(choices.map(\.id)).count == choices.count)
    }

    @Test func unavailablePickerLeavesLectureScopesSelectable() {
        let choices = ChatMention.scopeChoices(canPickSources: false)

        #expect(choices.map(\.action) == [.followScreen, .pin(.allSlides), .pin(.allCards)])
    }
}
