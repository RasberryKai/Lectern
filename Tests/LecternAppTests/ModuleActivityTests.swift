import Foundation
import Testing
@testable import LecternApp
@testable import LecternCore

@MainActor
struct ModuleActivityTests {
    @Test func consecutiveCallsStayInOneStep() {
        var state = ModuleWorkProgress()
        let map = TopicMap()
        #expect(state.hint(map: map) == ChatWorkHint(doing: "Thinking about your question"))
        state.receive(.overview(imported: 1, planned: 0))
        #expect(state.hint(map: map).detail == "1 lecture added")
        state.receive(.overview(imported: 9, planned: 12))
        #expect(state.hint(map: map).detail == "9 of 12 lectures added")
        #expect(state.groups == 1 && state.done == nil)
        state.receive(.searching(ideas: ["first"]))
        state.receive(.searching(ideas: ["market", "rates"]))
        #expect(state.hint(map: map) == ChatWorkHint(doing: "Searching your sources", done: "Read your module overview",
                                                  glyph: .sourceSearch, detail: "“market, rates”", groups: 2))
        state.receive(.reading(lectures: [2, 3, 4, 5, 6], slides: true, cards: false))
        #expect(state.hint(map: map).glyph == .slides)
        #expect(state.hint(map: map).chips == ["L3", "L4", "L5", "L6"])
        state.receive(.reading(lectures: [4, 7], slides: false, cards: true))
        #expect(state.hint(map: map) == ChatWorkHint(doing: "Reading your lectures and flashcards",
            done: "Searched your sources", glyph: .both, chips: ["L5", "L6", "L4", "L7"], groups: 3))
        #expect(ChatWorkHint.Glyph.slides.step == ChatWorkHint.Glyph.both.step)
        state.receive(.topicMap)
        state.receive(.topicMap)
        #expect(state.done == "Read your lectures and flashcards" && state.groups == 4)
        state.receive(.reading(lectures: [3], slides: false, cards: true))
        #expect(state.hint(map: map).glyph == .deck)
        #expect(state.hint(map: map).chips == ["L3"])
        state.receive(.writing)
        state.receive(.writing)
        #expect(state.hint(map: map) == ChatWorkHint(doing: "Writing the answer", done: "Read your flashcards",
                                                  glyph: .writing, groups: 6))
    }

    @Test func keyframesAndReducedMotion() {
        func frame(_ time: Double) -> ModuleActivityFrame { .init(elapsed: time, reduceMotion: false) }
        #expect(frame(0).slot(0) == 0.25)
        #expect(frame(0.12).slot(1) == 0.25)
        #expect(frame(0.24).slot(0) == 1)
        #expect(frame(1.68).slot(0) == 0.25)
        #expect(frame(1.68).slot(8) == 1)
        for (t, x, y) in [(0.0, 5.0, 4.0), (0.38, 12, 4), (0.54, 5, 12), (0.84, 12, 12), (1, 5, 4)] {
            let lens = frame(2.8 * t).lens
            #expect(abs(lens.x - x) < 0.001 && abs(lens.y - y) < 0.001)
        }
        #expect(frame(5.8 * 0.224).scan(combined: true) > 0.99)
        #expect(abs(frame(5.8 * 0.4475).slideOpacity - 0.5) < 0.001)
        for t in [0.586, 0.862] {
            let cards = frame(5.8 * t)
            #expect(cards.slideOpacity == 0)
            #expect(cards.fan(combined: true).spread > 0.99)
            #expect(cards.fan(combined: true).lift > 0.99)
        }
        let still = ModuleActivityFrame(elapsed: 4, reduceMotion: true)
        #expect((0..<9).allSatisfy { still.slot($0) == 1 })
        #expect(still.lens == CGPoint(x: 12, y: 12))
        #expect(still.slideOpacity == 1 && still.scan(combined: true) == 0)
    }
}
