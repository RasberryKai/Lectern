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
        #expect(args.contains("mcp__lectern__propose_unhide"))
    }

    @Test func hiddenRowsRequireExplicitScopeAndPaginateAfterFiltering() throws {
        var map = TopicMap()
        let topic = TopicMap.Topic(title: "Public", parts: [.init(title: "Shown", sources: []),
            .init(title: "Secret", sources: [], hidden: true)])
        let hidden = (1...21).map { i in TopicMap.Topic(title: "Dormant \(i)", parts: [
            .init(title: "Child", sources: []), .init(title: "Hidden child", sources: [], hidden: true)], hidden: true) }
        map.contents.topics = [topic] + hidden
        let module = UUID()
        let lookup = try JSONDecoder().decode(MapLookup.self, from: JSONEncoder().encode(MapLookup(map, module: module)))
        #expect(try !lookup.focus(topic.id).contains("Secret"))
        #expect(try lookup.focus(hidden[0].id) == "No topic selected")
        #expect(try !lookup.call("list_topics", ["themeID":module.uuidString]).contains("Dormant"))
        #expect(try lookup.call("list_themes", ["visibility":"hidden"]).contains("hasHiddenItems"))
        let first = try lookup.call("list_topics", ["themeID":module.uuidString, "visibility":"hidden"])
        #expect(first.contains("nextOffset") && !first.contains("Dormant 21") && !first.contains("Public"))
        let last = try lookup.call("list_topics", ["themeID":module.uuidString, "visibility":"hidden", "offset":20])
        #expect(!last.contains("nextOffset") && last.contains("Dormant 21"))
        let id = hidden[0].id.uuidString
        #expect(throws: AIError.self) { try lookup.call("list_skills", ["topicID":id]) }
        let rows = try lookup.call("list_skills", ["topicID":id,"visibility":"all"])
        #expect(rows.contains("Child") && rows.contains("Hidden child") && rows.contains("topicHidden"))
        let only = try lookup.call("list_skills", ["topicID":id,"visibility":"hidden"])
        #expect(!only.contains("Child") && only.contains("Hidden child"))
        #expect(throws: AIError.self) { try lookup.call("list_topics", ["themeID":module.uuidString,"visibility":"wrong"]) }
        #expect(throws: AIError.self) { try lookup.call("propose_unhide", ["kind":"theme","topicID":id]) }
        #expect(throws: AIError.self) { try lookup.call("propose_unhide", ["kind":"topic","topicID":topic.id.uuidString]) }
        #expect(throws: AIError.self) { try lookup.call("propose_unhide", ["kind":"skill","topicID":id,"skillID":hidden[0].parts[1].id.uuidString]) }
        #expect(throws: AIError.self) { try lookup.call("propose_unhide", ["kind":"topic","topicID":UUID().uuidString]) }
        #expect(throws: AIError.self) { try lookup.call("propose_unhide", ["kind":"skill","topicID":topic.id.uuidString,"skillID":hidden[0].parts[1].id.uuidString]) }
        let raw = try lookup.call("propose_unhide", ["kind":"topic","topicID":id])
        let edit = try JSONDecoder().decode(TopicMap.Edit.self, from: Data(raw.utf8))
        let original = map
        #expect(throws: LibraryError.self) { try MapLookup(original, module: module).restore([edit], in: &map) }
        #expect(throws: LibraryError.self) { try lookup.restore([edit, edit], in: &map) }
        #expect(map == original)
        map.contents.topics.append(hidden[0])
        #expect(throws: AIError.self) { try MapLookup(map, module: module).call("propose_unhide", ["kind":"topic","topicID":id]) }
    }

    @Test func savedMembershipSurvivesRegroupingAndReordering() throws {
        var map = TopicMap()
        let topics = (1...22).map { TopicMap.Topic(title: "T\($0)", hidden: $0 <= 4) }
        map.contents.topics = topics
        #expect(map.unplaced.isEmpty && map.themes.isEmpty)
        let saved = TopicMap.Group(name: "Dormant", topicIDs: topics.prefix(4).map(\.id))
        map.contents.themes = [saved, .init(name: "Shown", topicIDs: topics.dropFirst(4).map(\.id))]
        let module = UUID()
        var allHidden = map
        for i in allHidden.topics.indices { allHidden.contents.topics[i].hidden = true }
        let empty = MapLookup(allHidden, module: module)
        #expect(try empty.call("list_themes", ["visibility":"hidden"]).contains(saved.id.uuidString))
        #expect(try empty.call("list_topics", ["themeID":saved.id.uuidString, "visibility":"hidden"]).contains(topics[0].id.uuidString))
        map.contents.topics.reverse()
        map.contents.themes?.reverse()
        let newTopic = TopicMap.Topic(title: "T23")
        map.contents.topics.append(newTopic)
        let lookup = MapLookup(map, module: module)
        #expect(try lookup.call("list_themes", ["visibility":"hidden"]).contains(saved.id.uuidString))
        #expect(throws: AIError.self) { try lookup.call("list_topics", ["themeID":saved.id.uuidString]) }
        let placed = map.place([.init(name: "Shown", topics: [23])], numbered: [23:newTopic.id])
        #expect(placed)
        let current = MapLookup(map, module: module)
        let raw = try current.call("propose_unhide", ["kind":"topic", "topicID":topics[1].id.uuidString])
        try current.restore([JSONDecoder().decode(TopicMap.Edit.self, from: Data(raw.utf8))], in: &map)
        #expect(map.contents.themes?.last == saved)
        #expect(map.themes.last?.topicIDs == [topics[1].id])
        #expect(map.topics.dropLast().map(\.id) == Array(topics.reversed()).map(\.id))
    }
}
