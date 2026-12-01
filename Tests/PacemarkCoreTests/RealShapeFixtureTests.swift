import Foundation
import Testing
@testable import PacemarkCore

@MainActor
struct RealShapeFixtureTests {
    @Test func accountsAndPopoverOfferResetAcrossHomeSources() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let fixture = try RealShapeFixture(home: home)
        let store = try fixture.store(preferences: .init(defaults: DemoMemoryDefaults()))
        await store.refreshAll()
        #expect(fixture.installation.claudeInstanceName() == "Fixture Claude")
        let logins = store.discoveredT3CodexAccounts()
        #expect(logins.map(\.label).sorted()
                == [RealShapeFixture.shadowLabel, RealShapeFixture.disabledLabel])
        let disabled = try #require(logins.first { $0.label == RealShapeFixture.disabledLabel })
        #expect(store.codexHomesDisabledInT3 == [disabled.id])
        for label in [RealShapeFixture.ownedLabel, RealShapeFixture.shadowLabel, RealShapeFixture.folderLabel] {
            let row = try #require(store.displayAccounts(for: .codex).first { $0.label == label })
            #expect(store.snapshot(for: row.key).bankedResets == 3)
            guard case .available = store.manualResetStatus(for: row.key) else {
                Issue.record("Missing reset offer for \(label)")
                continue
            }
        }
    }
}
