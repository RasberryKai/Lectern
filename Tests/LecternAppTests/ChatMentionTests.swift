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
        let menu = ChatMentionMenu(choices: choices, query: "", preferred: .followScreen)
        let next: ChatMention.Action = cardsFirst ? .pin(.allCards) : .pin(.allSlides)

        #expect(menu.rows.first?.id == .followScreen)
        #expect(menu.rows.first?.isSelected == true)
        #expect(menu.highlighted?.id == next)
        #expect(menu.moving(by: -1)?.id == next)
    }

    @Test(arguments: [false, true])
    func arrowsSkipPinnedScopeAndCanHighlightSources(cardsFirst: Bool) {
        let middleScope: ContextRef = cardsFirst ? .allSlides : .allCards
        let firstScope: ContextRef = cardsFirst ? .allCards : .allSlides
        let choices = ChatMention.scopeChoices(context: ChatContext(pins: [middleScope]),
                                               cardsFirst: cardsFirst, canPickSources: true)
        let menu = ChatMentionMenu(choices: choices, query: "", preferred: .pin(firstScope))
        let sources = ChatMentionMenu(choices: choices, query: "", preferred: .openSources)

        #expect(menu.rows.filter(\.isSelected).map(\.id) == [.followScreen, .pin(middleScope)])
        #expect(menu.highlighted?.id == .pin(firstScope))
        #expect(menu.moving(by: 1)?.id == .openSources)
        #expect(sources.highlighted?.id == .openSources)
        #expect(sources.moving(by: -1)?.id == .pin(firstScope))
    }

    @Test func filteringKeepsSelectedRowsVisibleWithoutAnActivationTarget() {
        let choices = ChatMention.scopeChoices(context: ChatContext(pins: [.allSlides]),
                                               cardsFirst: false, canPickSources: true)
        let allScopes = ChatMentionMenu(choices: choices, query: "all", preferred: .pin(.allSlides))
        let selectedOnly = ChatMentionMenu(choices: choices, query: "slides", preferred: .pin(.allSlides))
        let sources = ChatMentionMenu(choices: choices, query: "sou", preferred: .pin(.allSlides))

        #expect(allScopes.rows.map(\.id) == [.pin(.allSlides), .pin(.allCards)])
        #expect(allScopes.highlighted?.id == .pin(.allCards))
        #expect(selectedOnly.rows.map(\.id) == [.pin(.allSlides)])
        #expect(selectedOnly.highlighted == nil)
        #expect(selectedOnly.moving(by: 1) == nil)
        #expect(sources.highlighted?.id == .openSources)
    }
}
