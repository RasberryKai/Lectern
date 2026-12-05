import Foundation
import Testing
@testable import LecternCore

struct JobActivityTests {
    private func progress(_ events: [AIEvent]) -> JobProgress {
        var value = JobProgress(moduleID: UUID(), lectureID: UUID(), jobID: UUID(), stage: "Queued", streamedText: "")
        events.forEach { value.apply($0) }
        return value
    }

    @Test func recordsStepsInOrderWithoutBookkeepingStages() {
        let card = UUID()
        let value = progress([.stage("Sending"), .activity(.thinking), .activity(.loading(.slide(4))), .read(.slide(4)),
                              .stage("Reading slides…"), .read(.slide(12)), .read(.card(card)),
                              .activity(.searchingWeb(query: "sample")), .activity(.searchedWeb),
                              .stage("Writing"), .text("Answer"), .stage("Succeeded")])
        #expect(value.activity == [.waitingForProvider, .thinking, .loading(.slide(4)), .reading(.slide(4)), .reading(.slide(12)),
                                   .reading(.card(card)), .searchingWeb(query: "sample"), .searchedWeb, .writing])
        #expect(value.read == [.slide(4), .slide(12), .card(card)])
        #expect(value.stage == "Succeeded")
        #expect(value.streamedText == "Answer")
    }

    @Test func collapsesRepeatsAndIgnoresDuplicateReads() {
        let value = progress([.stage("Starting Claude"), .stage("Sending"), .read(.allCards), .read(.allCards),
                              .stage("Reading uploaded images…"), .stage("Reading uploaded images…")])
        #expect(value.activity == [.waitingForProvider, .reading(.allCards), .images])
        #expect(value.read == [.allCards])
    }
}
