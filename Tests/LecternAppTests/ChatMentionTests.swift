@testable import LecternApp
import LecternCore
import Testing

@MainActor
struct ChatMentionTests {
    @Test(arguments: [false, true])
    func scopeChoicesPrioritizeSlidesInPrepareAndCardsInStudy(cardsFirst: Bool) {
        let choices = ChatMention.scopeChoices(context: ChatContext(followsScreen: false),
                                               cardsFirst: cardsFirst, canPickSources: true)

        let expectedScopes: [ChatMention.Action] = cardsFirst ? [.pin(.allCards), .pin(.allSlides)] : [.pin(.allSlides), .pin(.allCards)]
        #expect(choices.map(\.action) == [.followScreen] + expectedScopes + [.openSources])
        #expect(choices.first?.label == "What I’m looking at")
        #expect(choices.last?.label == "Sources")
        #expect(Set(choices.map(\.id)).count == choices.count)
        #expect(ChatMentionMenu(choices: choices, query: "").highlighted?.id == .followScreen)
    }

    @Test func unavailablePickerLeavesLectureScopesSelectable() {
        let choices = ChatMention.scopeChoices(context: ChatContext(), cardsFirst: false, canPickSources: false)

        #expect(choices.map(\.action) == [.followScreen, .pin(.allSlides), .pin(.allCards)])
    }

    @Test(arguments: [false, true])
    func selectedScreenStaysVisibleWhileFocusStartsOnNextScope(cardsFirst: Bool) {
        let choices = ChatMention.scopeChoices(context: ChatContext(), cardsFirst: cardsFirst, canPickSources: true)
        let menu = ChatMentionMenu(choices: choices, query: "")
        let next: ChatMention.Action = cardsFirst ? .pin(.allCards) : .pin(.allSlides)

        #expect(menu.rows.first?.id == .followScreen)
        #expect(menu.rows.first?.isSelected == true)
        #expect(menu.highlighted?.id == next)
        #expect(menu.enabledRowIDs.first == next)
    }

    @Test(arguments: [false, true])
    func arrowsSkipPinnedScopeAndCanHighlightSources(cardsFirst: Bool) {
        let middleScope: ContextRef = cardsFirst ? .allSlides : .allCards
        let firstScope: ContextRef = cardsFirst ? .allCards : .allSlides
        let choices = ChatMention.scopeChoices(context: ChatContext(pins: [middleScope]),
                                               cardsFirst: cardsFirst, canPickSources: true)
        var navigation = ChatMentionNavigation<ChatMention.ID>()
        let menu = ChatMentionMenu(choices: choices, query: "", navigation: navigation)
        navigation.move(by: 1, query: "", rowIDs: menu.enabledRowIDs)
        let sources = ChatMentionMenu(choices: choices, query: "", navigation: navigation)
        navigation.move(by: -1, query: "", rowIDs: sources.enabledRowIDs)
        let restored = ChatMentionMenu(choices: choices, query: "", navigation: navigation)

        #expect(menu.rows.filter(\.isSelected).map(\.id) == [.followScreen, .pin(middleScope)])
        #expect(menu.highlighted?.id == .pin(firstScope))
        #expect(sources.highlighted?.id == .openSources)
        #expect(restored.highlighted?.id == .pin(firstScope))
    }

    @Test func filteringKeepsSelectedRowsVisibleWithoutAnActivationTarget() {
        let choices = ChatMention.scopeChoices(context: ChatContext(pins: [.allSlides]),
                                               cardsFirst: false, canPickSources: true)
        let allScopes = ChatMentionMenu(choices: choices, query: "all")
        let selectedOnly = ChatMentionMenu(choices: choices, query: "slides")
        let sources = ChatMentionMenu(choices: choices, query: "sou")

        #expect(allScopes.rows.map(\.id) == [.pin(.allSlides), .pin(.allCards)])
        #expect(allScopes.highlighted?.id == .pin(.allCards))
        #expect(selectedOnly.rows.map(\.id) == [.pin(.allSlides)])
        #expect(selectedOnly.highlighted == nil)
        #expect(selectedOnly.enabledRowIDs.isEmpty)
        #expect(sources.highlighted?.id == .openSources)
    }
}
