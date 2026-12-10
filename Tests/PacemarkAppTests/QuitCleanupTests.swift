import AppKit
import Testing
@testable import Pacemark

@MainActor
@Suite(.sharedAppState)
struct QuitCleanupTests {
    @Test func deadlineRepliesWhileMainActorIsInsideAModalLoop() {
        let cleanup = QuitCleanup()
        var started = false
        var replies = 0
        cleanup.start(timeout: 0.03, cleanup: { started = true }, reply: { replies += 1 })

        // As with terminate: from a main-queue job, this stack cannot suspend while
        // the modal loop is running. Only sources scheduled on the run loop can reply.
        let deadline = ContinuousClock.now + .seconds(30)
        while replies == 0, ContinuousClock.now < deadline {
            RunLoop.main.run(mode: .modalPanel, before: Date().addingTimeInterval(0.05))
        }
        #expect(replies == 1)
        #expect(!started)
    }

    @Test func cleanupCanReplyBeforeDeadline() async throws {
        let cleanup = QuitCleanup()
        var finished = false
        var replies = 0
        cleanup.start(timeout: 60, cleanup: { finished = true }, reply: { replies += 1 })
        let deadline = ContinuousClock.now + .seconds(30)
        while replies == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(finished)
        #expect(replies == 1)
    }
}
