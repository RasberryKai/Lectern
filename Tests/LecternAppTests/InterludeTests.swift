@testable import LecternApp
import Testing
import WebKit

@MainActor
struct InterludeTests {
    @Test func bundledGameStartsAtSetupAndReturnsToOverview() async throws {
        var exited = false
        let navigation = InterludeNavigation(onExit: { exited = true }, onFailure: {
            Issue.record("Interlude failed to load")
        })
        let game = navigation.makeGame()
        defer { withExtendedLifetime(navigation) {} }
        game.frame.size = CGSize(width: 1100, height: 700)
        #expect(!game.configuration.websiteDataStore.isPersistent)
        #expect(game.configuration.userContentController.userScripts.isEmpty)
        for _ in 0..<200 where game.isLoading {
            try await Task.sleep(for: .milliseconds(50))
        }
        let track = try await game.evaluateJavaScript("""
            const meta = document.getElementById('trackMeta');
            const initial = meta.textContent;
            document.getElementById('nextLec').click();
            !document.getElementById('setup').hidden &&
                initial.includes('Enzyme kinetics') && meta.textContent.includes('Fourier series')
            """)
        #expect(track as? Bool == true)
        _ = try await game.evaluateJavaScript("document.getElementById('backBtn').click()")
        for _ in 0..<100 where !exited {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(exited)
        #expect(game.url?.absoluteString == "about:blank")
    }
}
