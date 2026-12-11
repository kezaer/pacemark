import Foundation
import Testing
@testable import PacemarkCore

struct GrokUsageProbeStateTests {
    @Test func recoverySkipsLiveSessionsAndRetriesFailedDeletions() throws {
        let root = temporaryState()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = GrokUsageProbeState(directory: root)
        let restarted = GrokUsageProbeState(directory: root)
        let id = UUID()
        let session = GrokUsageProbeState.Session(executable: "/fixture/grok", grokHome: "/fixture/home")
        let handle = try #require(original.register(id, session: session))
        restarted.recover { _, _ in
            Issue.record("A live probe still holds the record lock")
            return false
        }
        original.finish(id, handle: handle, deleted: false)

        let file = root.appendingPathComponent(id.uuidString).appendingPathExtension("pending")
        restarted.recover { recoveredID, record in
            #expect(recoveredID == id)
            #expect(record.executable == session.executable)
            #expect(record.grokHome == session.grokHome)
            return false
        }
        #expect(FileManager.default.fileExists(atPath: file.path))
        restarted.recover { recoveredID, _ in
            GrokUsageCLIProbe.sessionIsMissing(Data("No session found with ID: \(recoveredID)".utf8), id: id)
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(!GrokUsageCLIProbe.sessionIsMissing(Data("Session \(UUID()) not found.".utf8), id: id))
    }

    @Test func cooldownIsSharedAcrossInstancesAndIndependentForOtherHomes() {
        let root = temporaryState()
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        let other = root.appendingPathComponent("other")
        let now = Date(timeIntervalSinceReferenceDate: 0)
        let first = GrokUsageProbeState(directory: root)
        let relaunched = GrokUsageProbeState(directory: root)
        #expect(first.reserveAttempt(for: home, at: now, interval: 1800))
        #expect(!relaunched.reserveAttempt(for: home, at: now.addingTimeInterval(1799), interval: 1800))
        #expect(relaunched.reserveAttempt(for: other, at: now, interval: 1800))
        #expect(relaunched.reserveAttempt(for: home, at: now.addingTimeInterval(1800), interval: 1800))
    }

    private func temporaryState() -> URL {
        FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("pacemark-grok-state-\(UUID().uuidString)", isDirectory: true)
    }
}
