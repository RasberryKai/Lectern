import Darwin
import Foundation
import Synchronization

/// The `claude` and `codex` processes Lectern has started and not yet seen exit.
///
/// Quitting Lectern does not end its children. A one-shot `claude -p` call keeps
/// running until the model answers, then dies writing to a closed pipe: the tokens
/// are spent and the answer is thrown away. The app stops every tracked child on quit.
public enum AIChildProcesses {
    private static let pids = Mutex<Set<pid_t>>([])

    /// Call right after `run()`. A child that already exited is dropped again, so a
    /// termination handler that fired first cannot leave a stale (reusable) pid behind.
    static func register(_ process: Process) {
        let pid = process.processIdentifier
        guard pid > 0 else { return }
        _ = pids.withLock { $0.insert(pid) }
        if !process.isRunning { unregister(pid) }
    }

    static func unregister(_ pid: pid_t) {
        _ = pids.withLock { $0.remove(pid) }
    }

    public static var running: Set<pid_t> { pids.withLock { $0 } }

    /// Sends SIGTERM to every tracked child, waits up to `grace` for their exits to be
    /// observed, then SIGKILLs the rest. Blocks the caller, so it is safe to call from
    /// `applicationWillTerminate`, right before the process exits.
    @discardableResult
    public static func terminateAll(grace: TimeInterval = 1) -> Int {
        terminate(running, grace: grace)
    }

    /// Stops only `targets` that are still tracked. Tests use it so they never signal
    /// children of other tests running in parallel.
    @discardableResult
    static func terminate(_ requested: Set<pid_t>, grace: TimeInterval) -> Int {
        let targets = running.intersection(requested)
        guard !targets.isEmpty else { return 0 }
        for pid in targets { _ = kill(pid, SIGTERM) }
        let deadline = Date().addingTimeInterval(grace)
        while Date() < deadline, !running.isDisjoint(with: targets) {
            Thread.sleep(forTimeInterval: 0.02)
        }
        for pid in running.intersection(targets) { _ = kill(pid, SIGKILL) }
        return targets.count
    }
}
