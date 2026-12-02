import Foundation
import Testing
@testable import PacemarkCore

@MainActor
struct CodexRegistryUpgradeTests {
    @Test func discoveryAtCapacityKeepsEveryTrackedAccount() throws {
        let fixture = try LegacyCatalog(.fullCLI)
        defer { fixture.cleanUp() }
        let registry = fixture.upgradedRegistry
        let store = fixture.makeStore(registry: registry)
        store.rescanBorrowedHomes()

        #expect(store.accounts(for: .codex).map(\.id) == fixture.tracked)
        let candidate = try #require(store.availableCodexLogins().first)
        #expect(candidate.id == fixture.pro100)
        #expect(!store.addAvailableCodexLogin(candidate))
        #expect(store.accounts(for: .codex).map(\.id) == fixture.tracked)
    }

    @Test func renamedCLIWithoutSignInEvidenceRemainsTracked() async throws {
        let fixture = try LegacyCatalog(.renamedCLI)
        defer { fixture.cleanUp() }
        let store = fixture.makeStore(registry: fixture.upgradedRegistry)
        store.rescanBorrowedHomes()
        let account = try #require(store.accounts(for: .codex).first)

        #expect(account.id == .primary)
        #expect(account.label == "My CLI")
        #expect(store.codexHasSignIn(for: account) == false)
        #expect(store.availableCodexLogins().isEmpty)
        await store.refreshAccount(account.key)
        #expect(store.snapshot(for: account.key).freshness.needsSignIn)
    }

    @Test(arguments: LegacyCatalog.Shape.allCases)
    fileprivate func discoveryAndRelaunchPreserveTheLegacyTrackedSet(shape: LegacyCatalog.Shape) async throws {
        let fixture = try LegacyCatalog(shape)
        defer { fixture.cleanUp() }
        let registry = fixture.upgradedRegistry
        registry.recordT3CodexScan(fixture.scan)
        let relaunched = fixture.upgradedRegistry
        relaunched.recordT3CodexScan(fixture.scan)
        let store = fixture.makeStore(registry: relaunched)
        let tracked = Set(store.accounts(for: .codex).map(\.id))
        #expect(tracked.isSuperset(of: fixture.tracked))
        #expect(tracked.count <= AccountRegistry.testedEnvelope)

        if shape == .realShape {
            await store.refreshAll()
            let projection = store.displayProjection(for: .codex)
            #expect(projection.mergeMap[AccountKey(providerID: .codex, accountID: .primary)]?.accountID == fixture.pro100)
            let disabled = try #require(store.accounts(for: .codex).first { $0.label == "200" })
            #expect(store.codexHomesDisabledInT3.contains(disabled.id))
            #expect(store.availableCodexLogins().map(\.label) == ["Local"])
        }
    }
}

@MainActor
private struct LegacyCatalog {
    enum Shape: CaseIterable, Sendable {
        case fullCLI, renamedCLI, realShape, reservedT3AtCapacity, stoppedCLI
    }

    let root: URL
    let defaults = DemoMemoryDefaults()
    let tracked: [AccountID]
    let scan: T3CodexScan
    let pro100: AccountID
    let cli: URL

    var upgradedRegistry: AccountRegistry { AccountRegistry(defaults: defaults, codexDefaultHome: cli) }

    init(_ shape: Shape) throws {
        root = try fixtureDirectory()
        cli = root.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: cli, withIntermediateDirectories: false)
        if shape == .realShape { try Data().write(to: cli.appendingPathComponent("auth.json")) }

        let path100 = try #require(CanonicalHomePath(trustedCanonical: root.appendingPathComponent("pro100").path))
        let path200 = try #require(CanonicalHomePath(trustedCanonical: root.appendingPathComponent("pro200").path))
        let pathLocal = try #require(CanonicalHomePath(trustedCanonical: root.appendingPathComponent("local").path))
        let home100 = T3CodexHome(instanceID: "100", displayName: "100", path: path100,
                                  binaryPath: nil, hasSignInFile: true)
        let home200 = T3CodexHome(instanceID: "200", displayName: "200", path: path200,
                                  binaryPath: nil, isEnabledInT3: false, hasSignInFile: true)
        let local = T3CodexHome(instanceID: "local", displayName: "Local", path: pathLocal,
                                binaryPath: nil, hasSignInFile: false)
        pro100 = .borrowedHome(path100)
        let pro200 = AccountID.borrowedHome(path200)
        let alongside = shape == .fullCLI || shape == .realShape
        let full = shape == .fullCLI || shape == .reservedT3AtCapacity
        let owned = (1...(full ? 19 : 1)).map { index in
            ProviderAccount(id: AccountID("extra-\(index)"), providerID: .codex, label: "Extra \(index)")
        }
        let builtIn = ProviderAccount(id: .primary, providerID: .codex,
                                      label: shape == .renamedCLI ? "My CLI" : "Default", isBuiltIn: true)
        let catalog = [builtIn] + (shape == .renamedCLI ? [] : owned)
        defaults.set(try JSONEncoder().encode(catalog.compactMap(PersistedAccount.init)), forKey: "providerAccounts.v1")
        if shape != .renamedCLI {
            defaults.set(Data("""
            {"manualHomes":[],"labels":[],"menuBarBadges":[],"hidden":[],"tracksCLIDefaultAlongsideT3":\(alongside)}
            """.utf8), forKey: "borrowedCodexHomes.v1")
        }

        // Build the discovery cache with the fields 1.3.1 wrote after a successful scan.
        let cache = T3DiscoveryCache(defaults: defaults)
        switch shape {
        case .fullCLI:
            tracked = [.primary] + owned.map(\.id)
            scan = .found([home100])
        case .renamedCLI:
            tracked = [.primary]
            scan = .notInstalled
        case .realShape:
            cache.record(.found([home100, home200, local]))
            tracked = [.primary] + owned.map(\.id) + [pro100, pro200]
            scan = .found([home100, home200, local])
        case .reservedT3AtCapacity:
            cache.record(.found([home200]))
            // 1.3.1 reserved one slot for a future CLI resume and one for the existing T3 row.
            tracked = Array(owned.dropLast()).map(\.id) + [pro200]
            scan = .found([home100, home200])
        case .stoppedCLI:
            defaults.set(try JSONEncoder().encode(Set([ProviderID.codex])), forKey: "stoppedCLISources.v1")
            tracked = owned.map(\.id)
            scan = .found([home100])
        }
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }

    func makeStore(registry: AccountRegistry) -> UsageStore {
        let pro100 = pro100
        let provider: @Sendable (ProviderAccount) -> any UsageProvider = { account in
            let snapshot: UsageSnapshot
            if account.label == "My CLI" {
                snapshot = .stale(for: .codex, reason: .providerSetup(.codexAuthAbsent))
            } else {
                let subject = account.isBuiltIn || account.id == pro100 ? "same-login" : account.id.raw
                snapshot = UsageSnapshot(
                    providerID: .codex, windows: DemoFixture.codexSnapshot.windows,
                    planLabel: "Pro", capturedAt: Date(), freshness: .live,
                    identity: AccountIdentity.codex(accountID: subject).map(AccountIdentityOutcome.known)
                )
            }
            return DemoUsageProvider(id: .codex, displayName: "Codex", snapshot: snapshot, accountID: account.id)
        }
        let accounts = registry.accounts(for: .codex)
        let preferences = Preferences(defaults: defaults)
        preferences.setSurfaceEnabled(true, for: .codexSubscription)
        return UsageStore(
            providers: accounts.map(provider), preferences: preferences, accounts: accounts,
            accountRegistry: registry, accountStorage: DemoAccountStorage(),
            borrowedHomes: .init(scanT3: { [scan] in scan }, canonicalize: { _ in .failure(.notADirectory) }),
            providerFactory: { provider($0) }, defaultLoginRecords: DemoDefaultLoginRecordStore()
        )
    }
}
