import Foundation
import LecternCore

/// Thread-safe holder for the provider configuration the user chose in Settings.
nonisolated final class ProviderConfiguration: @unchecked Sendable {
    private let lock = NSLock()
    private var settings: AISettings
    init(_ settings: AISettings) { self.settings = settings }
    var current: AISettings { lock.withLock { settings } }
    func update(_ settings: AISettings) { lock.withLock { self.settings = settings } }
}

/// The JobRunner owns global concurrency and must live as long as the library, so it is
/// created once. Instead of recreating it when Settings change, each call builds the real
/// provider from the configuration current at that moment. A running call keeps the provider
/// it started with; new calls pick up a changed CLI path, API version or output limit.
nonisolated struct ConfigurableProvider: AIProvider {
    let backend: AIBackend
    let configuration: ProviderConfiguration
    let keychain: KeychainStore

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        let settings = configuration.current
        switch backend {
        case .claudeCLI:
            return try await ClaudeCLIProvider(settings: settings).execute(request, onEvent: onEvent)
        case .codexCLI:
            return try await CodexCLIProvider(settings: settings).execute(request, onEvent: onEvent)
        case .messagesAPI:
            return try await MessagesAPIProvider(settings: settings, keychain: keychain).execute(request, onEvent: onEvent)
        }
    }
}

extension AIBackend {
    var displayName: String {
        switch self {
        case .claudeCLI: "Claude CLI"
        case .codexCLI: "Codex CLI"
        case .messagesAPI: "Anthropic API"
        }
    }
    var billingNote: String {
        switch self {
        case .claudeCLI: "your subscription"
        case .codexCLI: "your ChatGPT account"
        case .messagesAPI: "billed per token"
        }
    }

    var assistantName: String {
        switch self {
        case .claudeCLI: "Claude"
        case .codexCLI: "Codex"
        case .messagesAPI: "AI"
        }
    }

    var iconName: String {
        switch self {
        case .claudeCLI, .codexCLI: "terminal"
        case .messagesAPI: "key"
        }
    }

    var foundStatus: String {
        switch self {
        case .claudeCLI: "Claude CLI found"
        case .codexCLI: "Codex CLI found"
        case .messagesAPI: "Anthropic API key saved"
        }
    }

    var missingStatus: String {
        switch self {
        case .claudeCLI: "Claude CLI not found"
        case .codexCLI: "Codex CLI not found"
        case .messagesAPI: "API key missing"
        }
    }
}

/// Available only with an explicitly selected synthetic fixture library.
nonisolated struct PerformanceFixtureProvider: AIProvider {
    let backend: AIBackend
    let offline: Bool

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        guard !offline else { throw AIError.transport("The fixture provider is offline.") }
        guard request.kind == .chat, request.chatSnapshot != nil else {
            throw AIError.configuration("This fixture provider only answers lecture chat.")
        }
        try await Task.sleep(for: .milliseconds(500))
        onEvent(.text("The fixture slide compares"))
        try await Task.sleep(for: .milliseconds(900))
        onEvent(.text(" relative values in the sample."))
        return AIResponse(content: #"{"message":"The fixture slide compares relative values in the sample.","edits":[]}"#)
    }
}


/// Offline input for Ask QA. The QA app never constructs live providers.
actor AskFixtureProvider: AIProvider {
    nonisolated let backend: AIBackend
    private var failed = Set<UUID>()

    init(backend: AIBackend) { self.backend = backend }

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        if request.kind == .distil { return AIResponse(content: #"{"learningPoints":[]}"#) }
        guard request.kind == .chat, let snapshot = request.chatSnapshot else {
            throw AIError.configuration("The Ask fixture only answers lecture chat.")
        }
        func pause(_ milliseconds: Int) async throws {
            try await Task.sleep(for: .milliseconds(milliseconds))
        }
        let scenario = request.prompt.components(separatedBy: "\nSTUDENT QUESTION:\n").last?.lowercased() ?? ""
        let card = snapshot.initialRefs.first { if case .card = $0 { return true }; return false }
            ?? snapshot.cards.first.map { .card($0.id) }
        let slide = snapshot.slides.first.map { ContextRef.slide($0.page) }
        let ref = scenario.contains("qa-card-only") ? card : slide
        try await pause(500)
        onEvent(.activity(.thinking))
        try await pause(850)
        if let ref {
            onEvent(.activity(.loading(ref)))
            try await pause(1200)
            onEvent(.read(ref))
        }
        let searchesWeb = scenario.contains("qa-web-on") || scenario.contains("qa-search-only")
        if searchesWeb {
            onEvent(.activity(.searchingWeb(query: "GmbH minimum share capital")))
            try await pause(1200)
            onEvent(.activity(.searchedWeb))
        }
        if scenario.contains("qa-web-on") {
            for url in ["https://example.com/company/capital", "https://example.org/study/founding"] {
                guard let source = ChatWebSource(url) else { continue }
                onEvent(.activity(.readingWebPage(host: source.host)))
                try await pause(850)
                onEvent(.activity(.readWebPage(source)))
            }
        }
        if scenario.contains("qa-error"), failed.insert(request.jobID).inserted {
            throw AIError.transport("The fixture provider simulated an error.")
        }
        onEvent(.activity(.writing))
        let citation: String
        switch ref {
        case .card(let id):
            citation = snapshot.cards.firstIndex(where: { $0.id == id }).map { "[C\($0 + 1)]" } ?? ""
        case .slide(let page): citation = "[S\(page)]"
        default: citation = ""
        }
        var chunks = [
            "Limited liability means shareholders ",
            "risk what they put in. \(citation)\n", "\n",
        ]
        if searchesWeb {
            chunks += [
                "The sample uses **share capital**. [Minimum share capital](https://example.com/company/capital) explains the rule.\n\n",
                "See [Founding a company](https://example.org/study/founding) and [Further reading](https://example.net).\n\n",
            ]
        } else {
            chunks += ["The sample uses **share capital**. [Ex",
                       "ample source](https://example.com) explains the rule.\n\n"]
        }
        chunks += [
            "- First",
            " item\n- Second item\n\n```swift\nlet value = 2\n\n",
            "print(value)\n```\n\n", #"The equation is \(x_i + y_i\)."#
        ]
        for chunk in chunks {
            try await pause(450)
            onEvent(.text(chunk))
        }
        try await pause(500)
        let payload = try JSONSerialization.data(withJSONObject: ["message": chunks.joined(), "edits": []])
        var response = AIResponse(content: String(decoding: payload, as: UTF8.self))
        response.read = [ref].compactMap { $0 }
        return response
    }
}
