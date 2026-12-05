import Foundation
import Testing
@testable import LecternApp
import LecternCore

@MainActor
struct ChatTranscriptRowTests {
    @Test func streamedAnswerKeepsItsRowWhenTheSavedMessageArrives() throws {
        let jobID = UUID()
        var question = ChatMessage(role: .user, text: "Explain the example")
        question.editJobID = jobID
        let text = "First **paragraph**.\n\nSecond paragraph.\n\nFinal paragraph."
        let streamed = try #require(ChatTranscriptRow.streaming(jobID: jobID, text: text))
        var answer = ChatMessage(role: .assistant, text: text)
        answer.editJobID = jobID
        let saved = ChatTranscriptRow(message: answer)

        #expect(streamed.isStreaming)
        #expect(streamed.message.text == "First **paragraph**.\n\nSecond paragraph.\n")
        #expect(!saved.isStreaming)
        #expect(saved.message.text == text)
        #expect(streamed.message.id != saved.message.id)
        #expect(streamed.id == saved.id)
        #expect(ChatTranscriptRow(message: question).id != saved.id)
        #expect(ChatTranscriptRow.streaming(jobID: jobID, text: "Incomplete paragraph") == nil)
    }

    @Test func olderAnswersWithoutAJobUseTheirMessageIdentity() {
        let first = ChatMessage(role: .assistant, text: "An older answer")
        let second = ChatMessage(role: .assistant, text: first.text)
        #expect(ChatTranscriptRow(message: first).id == .message(first.id))
        #expect(ChatTranscriptRow(message: first).id != ChatTranscriptRow(message: second).id)
    }
}
