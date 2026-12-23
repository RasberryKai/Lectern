import Observation
import WebKit

@Observable
final class InterludeSession: NSObject, WKNavigationDelegate {
    enum Phase: Equatable {
        case loading, setup, playing, paused, countdown(Int), results, failed
    }

    struct Track: Decodable {
        let name: String
        let subject: String
        let key: String
        let duration: String
        let bpm: Int
        let counts: [Int]
    }

    struct Result: Decodable {
        let accuracy: Double
        let grade: String
        let score, combo, hits, crashes: Int
        let judgments: [Int]
    }

    struct Settings: Equatable {
        var track = 0
        var difficulty = 1
        var duel = false
        var speed = 2.5
        var offset = 0.0

        var arguments: [String: Any] {
            ["track": track, "difficulty": difficulty, "duel": duel, "speed": speed, "offset": offset]
        }
    }

    let canvas: WKWebView
    private(set) var phase = Phase.loading
    private(set) var tracks: [Track] = []
    private(set) var results: [Result] = []
    private var records: [Int: [Int: Int]] = [:]
    private(set) var previewTrack: Int?
    private var previewGeneration = 0
    var settings = Settings() {
        didSet {
            if oldValue.track != settings.track || oldValue.duel != settings.duel { stopPreview() }
        }
    }
    var best: Int? { records[settings.track]?[settings.difficulty] }

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        // Native Start initiates playback in the isolated content world.
        configuration.mediaTypesRequiringUserActionForPlayback = []
        canvas = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        canvas.navigationDelegate = self
        canvas.loadHTMLString("""
            <!doctype html><meta http-equiv="Content-Security-Policy"
              content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
            <style>body{margin:0;background:#121311}canvas{display:block;width:100vw;height:100vh}</style>
            <canvas id="cv"></canvas>
            """, baseURL: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        do {
            guard let url = Bundle.appResources.url(forResource: "Interlude", withExtension: "js") else {
                phase = .failed
                return
            }
            let engine = try String(contentsOf: url, encoding: .utf8)
            run(engine + "\nreturn window.interlude.catalog;") { value in
                guard let tracks = Self.decode([Track].self, value), tracks.count == 4,
                      tracks.allSatisfy({ $0.counts.count == 3 }) else { self.phase = .failed; return }
                self.tracks = tracks
                self.phase = .setup
            }
        } catch {
            phase = .failed
        }
    }

    // Only native code selects the script. Pass numeric options as structured arguments.
    private func run(_ script: String, completion: @escaping (Any?) -> Void = { _ in }) {
        canvas.callAsyncJavaScript(script, arguments: ["settings": settings.arguments],
                                   in: nil, in: .defaultClient) { [weak self] response in
            switch response {
            case .success(let value): completion(value)
            case .failure: self?.phase = .failed
            }
        }
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ value: Any?) -> T? {
        guard let value, JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    // Secondary shortcuts share the visible controls’ actions. Gameplay keys stay in WebKit.
    func handleShortcut(_ event: NSEvent) -> Bool {
        guard !event.isARepeat, Key.modifiers(event).isEmpty else { return false }
        switch phase {
        case .setup where Key.isReturn(event), .results where event.keyCode == Key.space:
            start()
        case .setup:
            guard let number = Int(Key.letter(event)), (1...3).contains(number) else { return false }
            settings.difficulty = number - 1
        case .paused where event.keyCode == Key.escape:
            resume()
        default:
            return false
        }
        return true
    }

    func preview() {
        guard phase == .setup else { return }
        run("window.interlude.configure(settings)")
    }

    func togglePreview(_ index: Int) {
        guard phase == .setup, tracks.indices.contains(index) else { return }
        if previewTrack == index {
            stopPreview()
            return
        }
        settings.track = index
        previewGeneration += 1
        let generation = previewGeneration
        previewTrack = index
        run("await window.interlude.playPreview(settings)") { [weak self] _ in
            // A stopped clip may finish after another click on the same row.
            if self?.previewGeneration == generation { self?.previewTrack = nil }
        }
    }

    func stopPreview() {
        guard previewTrack != nil else { return }
        previewTrack = nil
        run("window.interlude.stopPreview()")
    }

    func start() {
        guard [.setup, .paused, .results].contains(phase) else { return }
        stopPreview()
        phase = .playing
        canvas.window?.makeFirstResponder(canvas)
        run("await window.interlude.start(settings)")
    }

    func pause() {
        stopPreview()
        if phase == .playing { run("window.interlude.pause()") }
        if case .countdown = phase { phase = .paused }
    }

    func resume() {
        guard phase == .paused else { return }
        phase = .countdown(3)
    }

    func tick(_ number: Int) {
        guard phase == .countdown(number) else { return }
        if number > 1 {
            phase = .countdown(number - 1)
        } else {
            phase = .playing
            canvas.window?.makeFirstResponder(canvas)
            run("await window.interlude.resume()")
        }
    }

    func setup() {
        phase = .setup
        preview()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame == true else { return .cancel }
        let target = action.request.url?.absoluteString
        if target == "about:blank", phase == .loading { return .allow }
        guard phase == .playing else { return .cancel }
        switch target {
        case "interlude:pause":
            phase = .paused
            webView.window?.makeFirstResponder(nil)
        case "interlude:results":
            webView.window?.makeFirstResponder(nil)
            run("return window.interlude.results") { value in
                guard let results = Self.decode([Result].self, value),
                      results.count == (self.settings.duel ? 2 : 1),
                      results.allSatisfy({ $0.judgments.count == 5 }) else { self.phase = .failed; return }
                if results.count == 1 {
                    self.records[self.settings.track, default: [:]][self.settings.difficulty] = max(self.best ?? 0, results[0].score)
                }
                self.results = results
                self.phase = .results
            }
        default: break
        }
        return .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { phase = .failed }
}
