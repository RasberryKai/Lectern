@testable import LecternApp
import SwiftUI
import Testing
import WebKit

@MainActor
struct InterludeTests {
    private func wait(_ session: InterludeSession, for phase: InterludeSession.Phase) async throws {
        for _ in 0..<200 {
            if session.phase == phase || session.phase == .failed { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        try #require(session.phase == phase)
    }

    private func key(_ code: UInt16, _ text: String, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                      timestamp: 0, windowNumber: 0, context: nil, characters: text,
                                      charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    }

    @Test func guideMatchesPhysicalLaneOrder() {
        #expect(InterludeGuide.lanes == ["a", "s", "d", "f", .space])
        var practice = InterludeGuide.Practice()
        practice.press("x", down: true)
        #expect(practice.tried.isEmpty)
        for key in InterludeGuide.lanes {
            practice.press(key, down: true)
            #expect(practice.held.contains(key))
            practice.press(key, down: false)
        }
        #expect(practice.held.isEmpty)
        #expect(practice.tried.count == 5)
    }

    @Test func nativeSetupUsesTheBundledCharts() async throws {
        let session = InterludeSession()
        try await wait(session, for: .setup)
        #expect(!session.canvas.configuration.websiteDataStore.isPersistent)
        #expect(session.canvas.configuration.userContentController.userScripts.isEmpty)
        let page = try await session.canvas.evaluateJavaScript("typeof window.interlude")
        #expect(page as? String == "undefined")
        #expect(session.tracks.map(\.name) == ["Enzyme kinetics", "Fourier series", "Market equilibrium", "Entropy and the second law"])
        for track in session.tracks {
            #expect(track.counts.count == 3)
            #expect(track.counts[0] > 0 && track.counts[0] < track.counts[1] && track.counts[1] < track.counts[2])
        }
    }

    @Test(arguments: [false, true])
    func completedChartsProduceNativeResults(duel: Bool) async throws {
        let session = InterludeSession()
        session.canvas.frame.size = CGSize(width: 1100, height: 700)
        try await wait(session, for: .setup)
        // Offscreen WebKit throttles animation frames. Capture one in a fresh engine
        // and advance its clock through the whole chart without playing audible music.
        let engine = try String(contentsOf: #require(Bundle.appResources.url(forResource: "Interlude", withExtension: "js")), encoding: .utf8)
        _ = try await session.canvas.callAsyncJavaScript("""
            window.AudioContext = class extends AudioContext {
                get destination() { return this.createGain(); }
                get currentTime() { return window.testTime ?? 0; }
            };
            const requestAnimationFrame = callback => { window.testFrame = callback; };
            class ResizeObserver {
                constructor(callback) { this.update = callback; }
                observe() { this.update(); }
            }
            \(engine)
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        session.settings.duel = duel
        session.start()
        _ = try await session.canvas.callAsyncJavaScript("""
            window.testTime = 95;
            window.testFrame();
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        try await wait(session, for: .results)
        #expect(session.results.count == (duel ? 2 : 1))
        for result in session.results {
            #expect(result.grade == "D")
            #expect(result.score == 0)
            #expect(result.judgments[3] >= session.tracks[0].counts[1])
        }
        #expect(session.best == (duel ? nil : 0))
        let space = try key(Key.space, " ")
        #expect(session.handleShortcut(space))
        #expect(session.phase == .playing)
    }

    @Test func playPauseResumeRestartAndReturnToTracks() async throws {
        let session = InterludeSession()
        session.canvas.frame.size = CGSize(width: 1100, height: 700)
        try await wait(session, for: .setup)
        // Keep real audio scheduling and synthesis but route output into an unconnected gain node.
        _ = try await session.canvas.callAsyncJavaScript("""
            window.AudioContext = class extends AudioContext {
              get destination() { return this.createGain(); }
            };
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        session.settings.track = 2
        session.settings.duel = true
        for (index, code) in [UInt16(18), 19, 20].enumerated() {
            let number = try key(code, String(index + 1))
            #expect(session.handleShortcut(number))
            #expect(session.settings.difficulty == index)
        }
        let modified = try key(18, "1", modifiers: .command)
        #expect(!session.handleShortcut(modified))
        #expect(session.settings.difficulty == 2)
        session.preview()
        let enter = try key(Key.returnKey, "\r")
        #expect(session.handleShortcut(enter))
        #expect(!session.handleShortcut(enter))
        try await Task.sleep(for: .milliseconds(450))
        _ = try await session.canvas.evaluateJavaScript("""
            document.dispatchEvent(new KeyboardEvent("keydown", {code:"Escape"}))
            """)
        try await wait(session, for: .paused)
        let escape = try key(Key.escape, "\u{1B}")
        #expect(session.handleShortcut(escape))
        #expect(session.phase == .countdown(3))
        for n in [3, 2, 1] { session.tick(n) }
        #expect(session.phase == .playing)
        try await Task.sleep(for: .milliseconds(150))
        session.pause()
        try await wait(session, for: .paused)
        session.start()
        try await Task.sleep(for: .milliseconds(150))
        session.pause()
        try await wait(session, for: .paused)
        session.setup()
        #expect(session.phase == .setup)
        #expect(session.settings.duel)
        #expect(session.settings.track == 2)
        #expect(session.canvas.url?.absoluteString == "about:blank")
    }
}
