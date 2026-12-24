import Foundation
import Testing
@testable import LecternCore

struct MapLookupTests {
    @Test func scopedToolsAndCLI() throws {
        var map = TopicMap()
        let topics = (1...21).map { i in
            TopicMap.Topic(title: "Topic \(i)", parts: [.init(title: "Regular", sources: []),
                .init(title: "Secret", sources: [], hidden: true), .init(title: "Priority", sources: [], pinned: true)])
        }
        map.contents.topics = topics
        let group = TopicMap.Group(name: "Theme", topicIDs: topics.map(\.id))
        map.contents.themes = [group]
        let lookup = MapLookup(map, module: UUID())
        let first = topics[0].id
        #expect(try lookup.call("list_themes", [:]).contains("Theme"))
        #expect(try lookup.call("list_topics", ["themeID":group.id.uuidString]).contains("nextOffset"))
        #expect(try lookup.call("list_topics", ["themeID":group.id.uuidString,"offset":20]).contains("Topic 21"))
        let skills = try lookup.call("list_skills", ["topicID":first.uuidString])
        #expect(!skills.contains("Secret"))
        #expect(lookup.skills[first]?.map(\.title) == ["Priority", "Regular"])
        #expect(throws: AIError.self) { try lookup.call("list_themes", ["moduleID":UUID().uuidString]) }
        #expect(throws: AIError.self) { try lookup.call("list_topics", ["themeID":first.uuidString]) }
        #expect(throws: AIError.self) { try lookup.call("list_skills", ["topicID":UUID().uuidString]) }
        #expect(throws: AIError.self) { try lookup.call("list_themes", ["offset": -1]) }
        #expect(throws: AIError.self) { try lookup.call("read_lecture", [:]) }
        var request = AIRequest(jobID: UUID(), kind: .generate, model: "opus", prompt: "Map", pdf: nil,
                                workingDirectory: FileManager.default.temporaryDirectory)
        request.mapLookup = lookup
        let args = try ClaudeCLIProvider.arguments(for: request, model: "opus", pdfURL: nil,
                                                    sourceMCPExecutableURL: URL(fileURLWithPath: "/tmp/fixture"))
        #expect(args.contains("--strict-mcp-config") && args.contains("mcp__lectern__list_skills"))
        #expect(!args.contains("mcp__lectern__read_lecture") && !args.contains("WebSearch"))
        #expect(args.joined().contains("mcp-map"))
    }
}
