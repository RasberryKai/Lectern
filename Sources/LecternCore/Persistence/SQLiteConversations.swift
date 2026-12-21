import Foundation

extension LibrarySQLite {
  // The points owner is separate because migrated thread points and lecture-wide
  // points may share an ID but have diverged since the original import.
  private enum Owner: Equatable {
    case chat(LectureChat)
    case thread(SlideThread)
    case points(UUID)

    var id: UUID {
      switch self {
      case .chat(let chat): chat.id
      case .thread(let thread): thread.id
      case .points(let id): id
      }
    }

    func encoded() throws -> Data {
      switch self {
      case .chat(let chat): try JSONEncoder().encode(chat)
      case .thread(let thread): try JSONEncoder().encode(thread)
      case .points: Data()
      }
    }
  }

  private struct Conversation: Equatable {
    var header: Owner
    var messages: [ChatMessage]
    var points: [LearningPoint]

    static func groups(_ lecture: Lecture) -> [String: [Self]] {
      let chats = ([lecture.currentChat] + lecture.archivedChats).map { chat in
        var value = chat
        value.messages = []
        return Self(header: .chat(value), messages: chat.messages, points: [])
      }
      let threads = lecture.threads.map { thread in
        var value = thread
        value.messages = []
        value.learningPoints = []
        return Self(
          header: .thread(value), messages: thread.messages, points: thread.learningPoints)
      }
      return [
        "chat": chats, "thread": threads,
        "points": [Self(header: .points(lecture.id), messages: [], points: lecture.learningPoints)],
      ]
    }
  }

  func writeConversations(_ lecture: Lecture, _ previous: Lecture?, _ key: [Value]) throws {
    let before = previous.map(Conversation.groups) ?? [:]
    for (kind, group) in Conversation.groups(lecture) {
      guard Set(group.map { $0.header.id }).count == group.count else { throw Self.inconsistent }
      let scope = key + [.text(kind)]
      let old = before[kind] ?? []
      guard old != group else { continue }
      for (i, item) in old.enumerated()
      where i >= group.count || group[i].header.id != item.header.id {
        try execute(
          "DELETE FROM conversations WHERE module_id=? AND lecture_id=? AND kind=? AND id=?",
          scope + [.text(item.header.id.uuidString)])
      }
      for (i, item) in group.enumerated() {
        let prior = i < old.count && old[i].header.id == item.header.id ? old[i] : nil
        guard prior != item else { continue }
        let owner = scope + [.text(item.header.id.uuidString)]
        if prior?.header != item.header || prior?.messages.count != item.messages.count
          || prior?.points.count != item.points.count
        {
          try execute(
            """
            INSERT INTO conversations VALUES (?,?,?,?,?,?,?,1,?)
            ON CONFLICT(module_id,lecture_id,kind,id) DO UPDATE SET payload=excluded.payload,
            message_count=excluded.message_count,point_count=excluded.point_count
            """,
            owner + [
              .integer(i), .integer(item.messages.count), .integer(item.points.count),
              .blob(try item.header.encoded()),
            ])
        }
        try sync(.messages, owner, prior?.messages ?? [], item.messages)
        try sync(.learning_points, owner, prior?.points ?? [], item.points)
      }
    }
  }

  func readConversations(_ l: inout Lecture, _ key: [Value], chats: Int, threads: Int) throws {
    var chatCount = 0
    var pointOwners = 0
    let groups = try rows(
      """
      SELECT kind,id,ordinal,message_count,point_count,payload,payload_version FROM conversations
      WHERE module_id=? AND lecture_id=? ORDER BY kind,ordinal
      """, key
    ) { row -> (String, Int, Conversation) in
      let kind = try row.text(0)
      let id = try row.id(1)
      let header: Owner
      switch kind {
      case "chat": header = .chat(try row.decode(LectureChat.self, column: 5, version: 6))
      case "thread": header = .thread(try row.decode(SlideThread.self, column: 5, version: 6))
      case "points":
        guard row.int(6) == 1, try row.data(5).isEmpty else { throw Self.inconsistent }
        header = .points(id)
      default: throw Self.inconsistent
      }
      guard header.id == id else { throw Self.inconsistent }
      let owner = key + [.text(kind), .text(id.uuidString)]
      let messages: [ChatMessage] = try entities(.messages, owner, count: row.int(3))
      let points: [LearningPoint] = try entities(.learning_points, owner, count: row.int(4))
      return (kind, row.int(2), Conversation(header: header, messages: messages, points: points))
    }
    for (_, ordinal, item) in groups {
      switch item.header {
      case .chat(var chat):
        guard chat.messages.isEmpty, item.points.isEmpty, ordinal == chatCount else {
          throw Self.inconsistent
        }
        chat.messages = item.messages
        if ordinal == 0 { l.currentChat = chat } else { l.archivedChats.append(chat) }
        chatCount += 1
      case .thread(var thread):
        guard thread.messages.isEmpty, thread.learningPoints.isEmpty, ordinal == l.threads.count
        else { throw Self.inconsistent }
        thread.messages = item.messages
        thread.learningPoints = item.points
        l.threads.append(thread)
      case .points(let id):
        guard id == l.id, ordinal == 0, item.messages.isEmpty else { throw Self.inconsistent }
        pointOwners += 1
        l.learningPoints = item.points
      }
    }
    guard pointOwners == 1, chatCount > 0, chatCount == chats, l.threads.count == threads else {
      throw Self.inconsistent
    }
  }
}
