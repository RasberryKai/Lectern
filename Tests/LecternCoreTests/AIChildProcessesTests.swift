import Foundation
import Testing
@testable import LecternCore

@Suite struct AIChildProcessesTests {
    @Test func terminateStopsATrackedChildAndForgetsIt() async throws {
        let child = try Self.sleeper()
        defer { if child.isRunning { child.terminate() } }
        let pid = child.processIdentifier
        AIChildProcesses.register(child)
        #expect(AIChildProcesses.running.contains(pid))

        #expect(AIChildProcesses.terminate([pid], grace: 2) == 1)
        child.waitUntilExit()
        #expect(child.terminationReason == .uncaughtSignal)
        #expect(!AIChildProcesses.running.contains(pid))
    }

    @Test func childThatIgnoresSIGTERMIsKilledAfterGrace() async throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", "trap '' TERM; exec sleep 30"]
        child.terminationHandler = { AIChildProcesses.unregister($0.processIdentifier) }
        try child.run()
        defer { if child.isRunning { kill(child.processIdentifier, SIGKILL) } }
        // Give the shell time to ignore SIGTERM and exec sleep, which inherits that.
        try await Task.sleep(for: .milliseconds(200))
        AIChildProcesses.register(child)

        AIChildProcesses.terminate([child.processIdentifier], grace: 0.3)
        child.waitUntilExit()
        #expect(child.terminationStatus == SIGKILL)
    }

    @Test func exitedChildIsNotTracked() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try child.run()
        child.waitUntilExit()
        AIChildProcesses.register(child)
        #expect(!AIChildProcesses.running.contains(child.processIdentifier))
    }

    private static func sleeper() throws -> Process {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        child.terminationHandler = { AIChildProcesses.unregister($0.processIdentifier) }
        try child.run()
        return child
    }
}
