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

    @Test func codexSourcesFixtureMergesDefaultAndKeepsLocalUntracked() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let fixture = try RealShapeFixture(home: home, shape: .codexSources)
        let store = try fixture.store(preferences: .init(defaults: DemoMemoryDefaults()))
        let projection = store.displayProjection(for: .codex)
        let defaultKey = AccountKey(providerID: .codex, accountID: .primary)
        #expect(store.accounts(for: .codex).count == 4)
        #expect(projection.rows.map(\.label) == ["100", "200", "Studio"])
        #expect(projection.mergeMap[defaultKey] == projection.rows.first?.key)
        #expect(store.menuBarMeters.contains { $0.badge == "100" })
        let local = try #require(store.availableCodexLogins().first)
        #expect(local.label == "Local")
        #expect(store.codexHasSignIn(for: local) == false)
        #expect(store.codexFolderPath(for: local) == "~/.codex-local")
        #expect(store.addAvailableCodexLogin(local))
        await store.waitForAccountProbesToFinish()
        #expect(store.snapshot(for: local.key).freshness.needsSignIn)
        #expect(store.expiringResetRows.first { $0.id == local.key }?.label == "Local (T3 Code)")
        let meterRow = try #require(store.menuBarMeterRows.first { $0.key == local.key })
        store.setMenuBarShown(true, for: meterRow)
        #expect(store.menuBarMeters.first { $0.sourceAccountKey == local.key }?.badge == "Local (T3 Code)")
        store.setMeterLabel("WORK", for: meterRow)
        #expect(store.menuBarMeters.first { $0.sourceAccountKey == local.key }?.badge == "WORK")
        store.setMeterLabel("", for: meterRow)
        #expect(store.menuBarMeters.first { $0.sourceAccountKey == local.key }?.badge == "Local (T3 Code)")
    }

    @Test func signedOutDefaultAndFolderAppearWithoutAProbe() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let cli = home.appendingPathComponent(".codex")
        let folder = home.appendingPathComponent("attached")
        for directory in [cli, folder] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let defaults = DemoMemoryDefaults()
        let registry = AccountRegistry(defaults: defaults, codexDefaultHome: cli)
        let environment = BorrowedHomeEnvironment.live(t3: .init(userHome: home, accountsBase: home.appendingPathComponent("owned")))
        let store = UsageStore(
            providers: [], preferences: .init(defaults: defaults), accountRegistry: registry,
            accountStorage: DemoAccountStorage(), borrowedHomes: environment,
            providerFactory: { account in
                DemoUsageProvider(id: .codex, displayName: "Codex", snapshot: DemoFixture.codexSnapshot, accountID: account.id)
            }
        )
        #expect(store.accountSettingsProviderIDs.contains(.codex))
        #expect(store.availableCodexLogins().map(\.id) == [.primary])
        let candidate = try store.addExternalCodexHome(at: folder, label: "Attached", allowSignedOut: false).get()
        #expect(store.availableCodexLogins().map(\.id) == [.primary, candidate.id])
        #expect(store.displayAccounts(for: .codex).isEmpty)

        for directory in [cli, folder] {
            try Data().write(to: directory.appendingPathComponent("auth.json"))
        }
        store.rescanBorrowedHomes()
        #expect(store.availableCodexLogins().isEmpty)
        #expect(store.accounts(for: .codex).map(\.id) == [.primary, candidate.id])
    }
}
