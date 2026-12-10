import Darwin
import Foundation
import Testing
@testable import PacemarkCore

struct StdioChildProcessTests {
    @Test func aChildHandedToTheReaperIsCollectedAfterExit() async throws {
        let pid = try spawnChild("exec /bin/sleep 300")
        var status = siginfo_t()
        try #require(waitid(P_PID, id_t(pid), &status, WEXITED | WNOHANG | WNOWAIT) == 0)
        try #require(status.si_pid == 0, "The child must still be running at handoff")

        ChildProcessReaper.reapWhenExited(pid)
        try #require(kill(pid, SIGTERM) == 0)

        let deadline = ContinuousClock.now + .seconds(30)
        while !isReaped(pid), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(isReaped(pid))
    }

    @Test func theReaperAcceptsAnAlreadyReapedChild() throws {
        let pid = try spawnChild("exit 0")
        var result: pid_t
        repeat { result = waitpid(pid, nil, 0) } while result == -1 && errno == EINTR
        try #require(result == pid)

        ChildProcessReaper.reapWhenExited(pid)
        ChildProcessReaper.reapWhenExited(0)
    }

    @Test func terminateReapsTheLeaderBeforeReturningWhenItExitsOnTerm() throws {
        let process = try #require(StdioChildProcess.spawn(
            path: "/bin/sh",
            arguments: ["sh", "-c", "echo $$; exec sleep 30"],
            environment: ["PATH": "/usr/bin:/bin"],
            workingDirectory: NSTemporaryDirectory()
        ))
        var output = Data()
        let deadline = Date().addingTimeInterval(30)
        while !output.contains(UInt8(ascii: "\n")), Date() < deadline {
            guard process.readOutput(into: &output, deadline: deadline) else { break }
        }

        process.terminate()

        let leader = try #require(pid_t(String(decoding: output, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(isReaped(leader))
    }

    @Test func collectingOutputDoesNotWaitForAWorkersOpenStdout() throws {
        let process = try #require(StdioChildProcess.spawn(
            path: "/bin/sh", arguments: ["sh", "-c", "sleep 300 & printf 'report:%s\\n' \"$!\"; exit 0"],
            environment: ["PATH": "/usr/bin:/bin"], workingDirectory: NSTemporaryDirectory()
        ))
        defer { process.terminate() }

        let output = process.collectOutput(within: 30)

        #expect(!output.timedOut)
        let report = String(decoding: output.data, as: UTF8.self).trimmingCharacters(in: .newlines)
        #expect(report.hasPrefix("report:"))
        let worker = try #require(pid_t(report.dropFirst("report:".count)))
        #expect(kill(worker, 0) == 0)
    }

    @Test func quitKillsActiveGroupsAndClosesTheLaunchGate() async throws {
        let groups = CLIProcessGroups()
        func spawn() -> StdioChildProcess? {
            StdioChildProcess.spawn(
                path: "/bin/sh", arguments: ["sh", "-c", "sleep 300 & echo $!; wait"],
                environment: ["PATH": "/usr/bin:/bin"], workingDirectory: NSTemporaryDirectory(), groups: groups
            )
        }
        let process = try #require(spawn())
        defer { process.terminate() }
        var output = Data()
        let deadline = Date().addingTimeInterval(30)
        while !output.contains(UInt8(ascii: "\n")), Date() < deadline {
            guard process.readOutput(into: &output, deadline: deadline) else { break }
        }
        let worker = try #require(pid_t(String(decoding: output, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)))

        groups.stopForTermination()

        #expect(spawn() == nil)
        #expect(await processHasExited(worker))
    }

    @Test func aWorkerThatIgnoresTermIsKilledAfterItsLeaderHasExited() async throws {
        let script = """
        sh -c 'trap "" TERM; echo $$; exec sleep 300' &
        exit 0
        """
        let process = try #require(StdioChildProcess.spawn(
            path: "/bin/sh",
            arguments: ["sh", "-c", script],
            environment: ["PATH": "/usr/bin:/bin"],
            workingDirectory: NSTemporaryDirectory()
        ))

        var output = Data()
        let deadline = Date().addingTimeInterval(30)
        while !output.contains(UInt8(ascii: "\n")), Date() < deadline {
            guard process.readOutput(into: &output, deadline: deadline) else { break }
        }
        let line = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        // Wait for the leader without reaping it, leaving the worker in its group.
        let exited = process.exitCode(within: 30)

        process.terminate()

        #expect(exited == 0)
        let worker = try #require(pid_t(line))
        #expect(await processHasExited(worker))
    }

    @Test func exitCodeReportsTheLeadersStatusAndNilWhileItRuns() throws {
        func spawn(_ script: String) throws -> StdioChildProcess {
            try #require(StdioChildProcess.spawn(
                path: "/bin/sh", arguments: ["sh", "-c", script],
                environment: ["PATH": "/usr/bin:/bin"], workingDirectory: NSTemporaryDirectory()
            ))
        }
        let ok = try spawn("exit 0")
        defer { ok.terminate() }
        #expect(ok.exitCode(within: 30) == 0)

        let failing = try spawn("exit 3")
        defer { failing.terminate() }
        #expect(failing.exitCode(within: 30) == 3)

        let running = try spawn("exec sleep 300")
        defer { running.terminate() }
        #expect(running.exitCode(within: 0) == nil)

        let killed = try spawn("kill -9 $$")
        defer { killed.terminate() }
        #expect(killed.exitCode(within: 30) == nil)
    }

    /// `exitCode` must not reap: the leader keeps its pid until `terminate()`, so a worker it
    /// left behind is still signalled through the group.
    @Test func exitCodeLeavesTheLeaderForTerminateToReap() async throws {
        let process = try #require(StdioChildProcess.spawn(
            path: "/bin/sh",
            arguments: ["sh", "-c", "sh -c 'trap \"\" TERM; echo $$; exec sleep 300' & exit 0"],
            environment: ["PATH": "/usr/bin:/bin"],
            workingDirectory: NSTemporaryDirectory()
        ))
        var output = Data()
        let deadline = Date().addingTimeInterval(30)
        while !output.contains(UInt8(ascii: "\n")), Date() < deadline {
            guard process.readOutput(into: &output, deadline: deadline) else { break }
        }
        #expect(process.exitCode(within: 30) == 0)

        process.terminate()

        let worker = try #require(pid_t(String(decoding: output, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(await processHasExited(worker))
    }

    private func spawnChild(_ script: String) throws -> pid_t {
        let arguments = ["/bin/sh", "-c", script].map { strdup($0) } + [nil]
        defer { arguments.forEach { free($0) } }
        var pid: pid_t = 0
        try #require(posix_spawn(&pid, "/bin/sh", nil, nil, arguments, nil) == 0)
        return pid
    }

    private func isReaped(_ pid: pid_t) -> Bool {
        var info = siginfo_t()
        return waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == -1 && errno == ECHILD
    }
}

func processHasExited(_ pid: pid_t) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(30)
    repeat {
        if kill(pid, 0) == -1 && errno == ESRCH { return true }
        try? await Task.sleep(for: .milliseconds(20))
    } while ContinuousClock.now < deadline
    return kill(pid, 0) == -1 && errno == ESRCH
}
