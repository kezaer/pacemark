import Darwin
import Foundation
import os

/// Owns only the process groups created for Pacemark's CLI work. Interactive Terminal
/// handoffs and independently launched clients are outside this registry.
public final class CLIProcessGroups: Sendable {
    public static let shared = CLIProcessGroups()
    private static let signalWait: TimeInterval = 0.5
    static let maximumTerminationWait = 2 * signalWait

    private struct State {
        var acceptingLaunches = true
        var leaders: Set<pid_t> = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Launch and register together so quitting cannot miss a child between those steps.
    func spawn(_ launch: (inout pid_t) -> Int32, pid: inout pid_t) -> Int32 {
        state.withLockUnchecked { state in
            guard state.acceptingLaunches else { return ECANCELED }
            let status = launch(&pid)
            if status == 0 { state.leaders.insert(pid) }
            return status
        }
    }

    /// Signal every owned group before allowing AppKit to exit. The transport reaps
    /// its own leader and closes its descriptors when its blocked I/O wakes up.
    public func stopForTermination() {
        if self === Self.shared { GrokUsageProbeState.shared.stopAndWait() }
        state.withLock { state in
            state.acceptingLaunches = false
            for pid in state.leaders { kill(-pid, SIGKILL) }
        }
    }

    func terminate(_ pid: pid_t) {
        kill(-pid, SIGTERM)
        let deadline = ContinuousClock.now + .seconds(Self.signalWait)
        while !Self.hasExited(pid), ContinuousClock.now < deadline { usleep(20_000) }

        // Keep the leader unreaped until after the last group signal. Otherwise its
        // PID could be reused before a concurrent app shutdown signals this group.
        state.withLock { state in
            if state.leaders.remove(pid) != nil { kill(-pid, SIGKILL) }
        }
        let reapDeadline = ContinuousClock.now + .seconds(Self.signalWait)
        repeat {
            let result = waitpid(pid, nil, WNOHANG)
            if result == pid || (result == -1 && errno == ECHILD) { return }
            usleep(20_000)
        } while ContinuousClock.now < reapDeadline
        ChildProcessReaper.reapWhenExited(pid)
    }

    static func hasExited(_ pid: pid_t) -> Bool {
        var info = siginfo_t()
        let result = waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT)
        return info.si_pid == pid || (result == -1 && errno == ECHILD)
    }
}
