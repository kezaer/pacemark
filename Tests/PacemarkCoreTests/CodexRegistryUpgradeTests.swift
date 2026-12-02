import Foundation
import Testing
@testable import PacemarkCore

@MainActor
struct CodexRegistryUpgradeTests {
    @Test func discoveryAtCapacityKeepsEveryTrackedAccountAndRequiresAddAfterRemoval() async throws {
        let fixture = try LegacyCatalog(.fullCLI)
        defer { fixture.cleanUp() }
        let registry = fixture.upgradedRegistry
        let store = fixture.makeStore(registry: registry)
        #expect(store.accounts(for: .codex).map(\.id) == fixture.tracked)
        let candidate = try #require(store.availableCodexLogins().first)
        #expect(candidate.id == fixture.pro100)
        #expect(registry.hiddenBorrowedAccounts(for: .codex).contains(candidate))
        #expect(!store.canAddAccount(for: .codex))
        #expect(!store.addAvailableCodexLogin(candidate))

        let lastOwned = try #require(store.accounts(for: .codex).last)
        #expect(await store.removeAccount(lastOwned.key) == .removed)
        #expect(store.canAddAccount(for: .codex)) // Also gates Add Folder and Create Separate Login.
        let relaunched = fixture.makeStore(registry: fixture.upgradedRegistry)
        relaunched.rescanBorrowedHomes()
        #expect(relaunched.accounts(for: .codex).map(\.id) == Array(fixture.tracked.dropLast()))
        #expect(relaunched.availableCodexLogins() == [candidate])

        let folder = try fixture.makeFolder("Other folder", signedIn: true)
        let attached = try relaunched.addExternalCodexHome(at: folder, label: "Attached").get()
        #expect(relaunched.accounts(for: .codex).contains(attached))
        #expect(await relaunched.removeAccount(attached.key) == .removed)
        #expect(relaunched.addAvailableCodexLogin(candidate))
        relaunched.rescanBorrowedHomes()
        #expect(relaunched.accounts(for: .codex).contains(candidate))
        #expect(relaunched.availableCodexLogins().isEmpty)

        let unlisted = fixture.makeStore(registry: fixture.upgradedRegistry, scan: .found([]))
        #expect(unlisted.accounts(for: .codex).contains(candidate))
    }

    @Test func removingAnUnaddedT3HomeFromT3LeavesNoCatalogRow() async throws {
        let fixture = try LegacyCatalog(.fullCLI)
        defer { fixture.cleanUp() }
        let store = fixture.makeStore(registry: fixture.upgradedRegistry)
        #expect(store.availableCodexLogins().map(\.id) == [fixture.pro100])

        let registry = fixture.upgradedRegistry
        let relaunched = fixture.makeStore(registry: registry, scan: .found([]))
        #expect(registry.t3DiscoveryCache.load().isEmpty)
        #expect(relaunched.discoveredT3CodexAccounts().isEmpty)
        #expect(relaunched.availableCodexLogins().isEmpty)
        let lastOwned = try #require(relaunched.accounts(for: .codex).last)
        #expect(await relaunched.removeAccount(lastOwned.key) == .removed)
        #expect(relaunched.accounts(for: .codex).map(\.id) == Array(fixture.tracked.dropLast()))
    }

    @Test func manualFolderThatSignsInAtCapacityStaysAvailableAndCanBeAdded() async throws {
        let fixture = try LegacyCatalog(.fullCLI)
        defer { fixture.cleanUp() }
        let registry = fixture.upgradedRegistry
        let store = fixture.makeStore(registry: registry, scan: .notInstalled)
        let lastOwned = try #require(store.accounts(for: .codex).last)
        #expect(await store.removeAccount(lastOwned.key) == .removed)
        let folder = try fixture.makeFolder("Manual folder")
        let candidate = try store.addExternalCodexHome(at: folder, label: "Manual", allowSignedOut: false).get()
        #expect(store.availableCodexLogins() == [candidate])
        let replacement = try #require(store.addAccount(for: .codex))

        try Data().write(to: folder.appendingPathComponent("auth.json"))
        store.rescanBorrowedHomes()
        #expect(store.availableCodexLogins() == [candidate])
        #expect(!store.accounts(for: .codex).contains(candidate))
        #expect(!store.addAvailableCodexLogin(candidate))
        #expect(await store.removeAccount(replacement.key) == .removed)
        #expect(store.addAvailableCodexLogin(candidate))
        #expect(store.accounts(for: .codex).contains(candidate))
    }

    @Test func addingSeparateLoginBeforeFirstScanDoesNotSeedCLIDefault() throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = DemoMemoryDefaults()
        let registry = AccountRegistry(defaults: defaults, codexDefaultHome: root)
        let owned = try #require(registry.addAccount(for: .codex))
        let data = try #require(defaults.data(forKey: "providerAccounts.v1"))
        #expect(try JSONDecoder().decode([PersistedAccount].self, from: data).map(\.id) == [owned.id])
        registry.recordT3CodexScan(.notInstalled)
        #expect(registry.accounts(for: .codex) == [owned])
    }

    @Test(arguments: LegacyCatalog.Shape.renamedCLIShapes)
    fileprivate func renamedCLIWithoutSignInEvidenceRemainsTracked(shape: LegacyCatalog.Shape) async throws {
        let fixture = try LegacyCatalog(shape)
        defer { fixture.cleanUp() }
        let store = fixture.makeStore(registry: fixture.upgradedRegistry)
        let account = try #require(store.accounts(for: .codex).first)

        #expect(account.id == .primary)
        #expect(account.label == "My CLI")
        #expect(store.codexHasSignIn(for: account) == false)
        #expect(!store.availableCodexLogins().map(\.id).contains(.primary))
        await store.refreshAccount(account.key)
        #expect(store.snapshot(for: account.key).accountHealth.needsSignIn)
    }

    @Test(arguments: LegacyCatalog.Shape.allCases)
    fileprivate func discoveryAndRelaunchPreserveTheLegacyTrackedSet(shape: LegacyCatalog.Shape) async throws {
        let fixture = try LegacyCatalog(shape)
        defer { fixture.cleanUp() }
        let registry = fixture.upgradedRegistry
        let firstLaunch = fixture.makeStore(registry: registry)
        #expect(Set(firstLaunch.accounts(for: .codex).map(\.id)).isSuperset(of: fixture.tracked))
        let store = fixture.makeStore(registry: fixture.upgradedRegistry)
        let tracked = Set(store.accounts(for: .codex).map(\.id))
        #expect(tracked.isSuperset(of: fixture.tracked))
        #expect(tracked.count <= AccountRegistry.testedEnvelope)

        if shape == .stoppedCLI || shape == .hiddenCLI {
            #expect(!tracked.contains(.primary))
        }
        if shape == .hiddenT3 {
            #expect(!tracked.contains(fixture.pro100))
            #expect(store.availableCodexLogins().map(\.id).contains(fixture.pro100))
        }
        if shape.isRealShape {
            await store.refreshAll()
            let projection = store.displayProjection(for: .codex)
            #expect(projection.mergeMap[AccountKey(providerID: .codex, accountID: .primary)]?.accountID == fixture.pro100)
            let disabled = try #require(store.accounts(for: .codex).first { $0.label == "200" })
            #expect(store.codexHomesDisabledInT3.contains(disabled.id))
            #expect(store.availableCodexLogins().map(\.label) == ["Local"])
            let local = try #require(store.availableCodexLogins().first)
            #expect(store.codexHasSignIn(for: local) == false)
        }
    }
}

@MainActor
private struct LegacyCatalog {
    enum Shape: CaseIterable, Sendable {
        case fullCLI, renamedCLI, renamedWithSignedInT3, renamedWithSignedOutT3
        case realShape, realShapeWithLegacyFalse, reservedT3AtCapacity, stoppedCLI, hiddenCLI, hiddenT3

        static let renamedCLIShapes: [Self] = [.renamedCLI, .renamedWithSignedInT3, .renamedWithSignedOutT3]
        var isRealShape: Bool { self == .realShape || self == .realShapeWithLegacyFalse }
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
        if shape.isRealShape || shape == .stoppedCLI || shape == .hiddenCLI {
            try Data().write(to: cli.appendingPathComponent("auth.json"))
        }

        let path100 = try #require(CanonicalHomePath(trustedCanonical: root.appendingPathComponent("pro100").path))
        let path200 = try #require(CanonicalHomePath(trustedCanonical: root.appendingPathComponent("pro200").path))
        let pathLocal = try #require(CanonicalHomePath(trustedCanonical: root.appendingPathComponent("local").path))
        let home100 = T3CodexHome(instanceID: "100", displayName: "100", path: path100,
                                  binaryPath: nil, hasSignInFile: true)
        let home200 = T3CodexHome(instanceID: "200", displayName: "200", path: path200,
                                  binaryPath: nil, isEnabledInT3: false, hasSignInFile: true)
        let local = T3CodexHome(instanceID: "local", displayName: "Local", path: pathLocal,
                                binaryPath: nil, isEnabledInT3: false, hasSignInFile: false)
        pro100 = .borrowedHome(path100)
        let pro200 = AccountID.borrowedHome(path200)
        let full = shape == .fullCLI || shape == .reservedT3AtCapacity
        let renamed = Shape.renamedCLIShapes.contains(shape)
        let ownedCount = full ? 19 : (renamed || shape.isRealShape ? 0 : 1)
        let owned = (0..<ownedCount).map { offset in
            let index = offset + 1
            return ProviderAccount(id: AccountID("extra-\(index)"), providerID: .codex, label: "Extra \(index)")
        }
        let builtIn = ProviderAccount(id: .primary, providerID: .codex,
                                      label: renamed ? "My CLI" : "Default", isBuiltIn: true)
        if !shape.isRealShape {
            let catalog = [builtIn] + owned
            defaults.set(try JSONEncoder().encode(catalog.compactMap(PersistedAccount.init)), forKey: "providerAccounts.v1")
        }
        if !renamed && shape != .realShape {
            let hidden: Set<AccountID> = shape == .hiddenT3 ? [pro100] : []
            let hiddenJSON = String(decoding: try JSONEncoder().encode(hidden), as: UTF8.self)
            defaults.set(Data("""
            {"manualHomes":[],"labels":[],"menuBarBadges":[],"hidden":\(hiddenJSON),"tracksCLIDefaultAlongsideT3":\(shape == .fullCLI)}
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
        case .renamedWithSignedInT3:
            tracked = [.primary]
            scan = .found([home100])
        case .renamedWithSignedOutT3:
            tracked = [.primary]
            scan = .found([local])
        case .realShape, .realShapeWithLegacyFalse:
            cache.record(.found([home100, home200, local]))
            // With no opt-in, 1.3.1 shows only the T3 rows even though CLI is signed in.
            tracked = [pro100, pro200]
            scan = .found([home100, home200, local])
        case .reservedT3AtCapacity:
            cache.record(.found([home200]))
            // 1.3.1 reserved one slot for a future CLI resume and one for the existing T3 row.
            tracked = Array(owned.dropLast()).map(\.id) + [pro200]
            scan = .found([home100, home200])
        case .stoppedCLI, .hiddenCLI:
            let key = shape == .stoppedCLI ? "stoppedCLISources.v1" : "hiddenBuiltInAccounts.v1"
            defaults.set(try JSONEncoder().encode(Set([ProviderID.codex])), forKey: key)
            tracked = owned.map(\.id)
            scan = .found([home100])
        case .hiddenT3:
            cache.record(.found([home100, home200]))
            tracked = owned.map(\.id) + [pro200]
            scan = .found([home100, home200])
        }
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }

    func makeFolder(_ name: String, signedIn: Bool = false) throws -> URL {
        let folder = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        if signedIn { try Data().write(to: folder.appendingPathComponent("auth.json")) }
        return folder
    }

    func makeStore(registry: AccountRegistry, scan override: T3CodexScan? = nil) -> UsageStore {
        let scan = override ?? scan
        registry.recordT3CodexScan(scan)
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
        let root = root
        return UsageStore(
            providers: accounts.map(provider), preferences: preferences, accounts: accounts,
            accountRegistry: registry, accountStorage: DemoAccountStorage(),
            borrowedHomes: .init(scanT3: { scan }, canonicalize: { url in
                guard url.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL,
                      let path = BorrowedHomePaths.existingDirectory(url) else { return .failure(.notADirectory) }
                return .success(path)
            }),
            providerFactory: { provider($0) }, defaultLoginRecords: DemoDefaultLoginRecordStore()
        )
    }
}
