import Foundation
import Testing
@testable import PacemarkCore

@MainActor
struct RealShapeFixtureTests {
    @Test func accountsLayoutIncludesLongCLIFieldsAndAnActionableReading() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let fixture = try RealShapeFixture(home: home, layoutMerge: .t3)
        let store = try fixture.store(preferences: .init(defaults: DemoMemoryDefaults()))
        let rows = store.displayAccounts(for: .grok)

        let builtIn = try #require(rows.first { $0.account.isBuiltIn })
        let snapshot = store.appDisplaySnapshot(for: builtIn.key)
        #expect(snapshot.planLabel == RealShapeFixture.longGrokPlan)
        #expect(store.observedCLIVersions[builtIn.key] == RealShapeFixture.longGrokVersion)

        let restricted = try #require(rows.first { !$0.account.isBuiltIn })
        let health = store.appDisplaySnapshot(for: restricted.key).readingHealth.status
        #expect(health.showsLastReadStatus)
        #expect(health.shortLabel == "Needs action")
    }

    @Test func codexPathsAndSignInChecksRejectOtherProvidersWithAConfiguredDefault() throws {
        let temp = try #require(BorrowedHomePaths.existingDirectory(FileManager.default.temporaryDirectory))
        let userHome = temp.url.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: userHome) }
        let fixture = try RealShapeFixture(home: userHome)
        let store = try fixture.store(preferences: .init(defaults: DemoMemoryDefaults()))
        let codex = ProviderAccount.builtIn(for: .codex)
        #expect(store.codexFolderPath(for: codex) == "~/.codex")
        #expect(store.codexHasSignIn(for: codex) == true)
        for provider in [ProviderID.claude, .grok, .cursor, .antigravity, .copilot, .opencode] {
            let account = ProviderAccount.builtIn(for: provider)
            #expect(store.codexFolderPath(for: account) == nil)
            #expect(store.codexHasSignIn(for: account) == nil)
        }
    }

    @Test(arguments: ["keyring", "auto", "file"])
    func builtInRegistrationAndVerificationRequireTheAuthFile(_ storage: String) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try "cli_auth_credentials_store = \"\(storage)\"".write(
            to: home.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8
        )
        let account = ProviderAccount.builtIn(for: .codex)
        let defaults = DemoMemoryDefaults()
        let registry = AccountRegistry(defaults: defaults, codexDefaultHome: home)
        #expect(registry.accounts(for: .codex).isEmpty)
        let environment = BorrowedHomeEnvironment.live(
            t3: .init(userHome: home), codexDefaultHome: home
        )
        let store = UsageStore(
            providers: [], preferences: .init(defaults: defaults), accountRegistry: registry,
            accountStorage: DemoAccountStorage(), borrowedHomes: environment
        )
        store.setSurfaceEnabled(false, for: .codexSubscription)
        #expect(store.availableCodexLogins().contains(account))
        #expect(store.codexHasSignIn(for: account) == false)
        for completion: SetupHandoffCompletion in [.succeeded, .failed, .unknown] {
            #expect(store.rescanAfterCodexSignIn(account.key, completion: completion) == .signedOut)
        }
        #expect(registry.accounts(for: .codex).isEmpty)
    }

    @Test(arguments: [".codex", ".codex-custom"])
    func usageResetAndWarmUpPinEachFixtureAccountToItsOwnHome(defaultFolder: String) async throws {
        let temp = try #require(BorrowedHomePaths.existingDirectory(FileManager.default.temporaryDirectory))
        let userHome = temp.url.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: userHome) }
        let configuredDefaultPath = userHome.appendingPathComponent(defaultFolder).path
        let fixture = try RealShapeFixture(home: userHome, configuredCodexHome: configuredDefaultPath)
        let store = try fixture.store(preferences: .init(defaults: DemoMemoryDefaults()))
        let accountsBase = fixture.installation.accountsBase
        let expectedFolders = [
            "Main": defaultFolder, RealShapeFixture.shadowLabel: ".codex-t3/pro100",
            RealShapeFixture.disabledLabel: ".codex-t3/pro200", RealShapeFixture.localLabel: ".codex-local",
            RealShapeFixture.folderLabel: ".codex-studio", RealShapeFixture.ownedLabel: "owned/codex/fixture-owned",
        ]
        let accounts = store.accounts(for: .codex) + store.availableCodexLogins()
        #expect(Set(accounts.map(\.label)) == Set(expectedFolders.keys))
        let builtIn = ProviderAccount.builtIn(for: .codex).key
        let merged = try #require(accounts.first { $0.label == RealShapeFixture.shadowLabel }?.key)
        #expect(store.displayGroupKeys(for: builtIn) == [builtIn, merged])
        #expect(store.displayGroupKeys(for: merged) == [builtIn, merged])
        #expect(store.strongAccountIdentity(for: builtIn) != nil)
        #expect(store.strongAccountIdentity(for: builtIn) == store.strongAccountIdentity(for: merged))

        let resolve: @Sendable (ProviderAccount) -> CodexHome? = { account in
            CodexHome.resolve(
                for: account, defaultHome: CodexCLI.defaultHome(userHome: userHome, configuredHome: configuredDefaultPath),
                ownedHome: { AccountStorage.accountDirectoryURL(for: $0.account, baseDirectoryURL: accountsBase) }
            )
        }
        let owner = try #require(AccountIdentity.codex(accountID: "routing-fixture"))
        let automaticOperation = CodexResetOperation(event: .init(owner: owner, expiry: .distantFuture)) { _, _ in
            Issue.record("A routing fixture should never authorize a reset")
            return .resolved(.declined)
        }
        for account in accounts {
            let suffix = try #require(expectedFolders[account.label])
            let expected = userHome.appendingPathComponent(suffix).path
            try FileManager.default.createDirectory(atPath: expected, withIntermediateDirectories: true)
            let configuration = ProviderAccountConfiguration.make(
                for: account, userHome: userHome, accountsBase: accountsBase, configuredCodexHome: configuredDefaultPath
            )
            if account.isBuiltIn || account.borrowedHome != nil {
                #expect(store.codexFolderPath(for: account) == "~/" + suffix)
            }
            let command = try #require(WarmUpCLICommand(account: account, configuration: configuration))
            let warmUpEnvironment = command.environment(
                userHome: userHome.path, loginPath: "/fixture/bin", workingDirectory: "/tmp"
            )
            let warmUpHome = try #require(warmUpEnvironment["CODEX_HOME"])
            #expect(BorrowedHomePaths.existingDirectory(URL(fileURLWithPath: warmUpHome))?.rawPath == expected)

            let conversation = CodexRoutingConversation(expectedHome: expected)
            switch try #require(configuration.codexTransport) {
            case .authFile(let file):
                #expect(file.lastPathComponent == "auth.json")
                #expect(BorrowedHomePaths.existingDirectory(file.deletingLastPathComponent())?.rawPath == expected)
            case .appServer(let borrowed):
                let provider = CodexAppServerProvider(
                    accountID: account.id, home: borrowed, resolveExecutable: { _ in "/fixture/bin/codex" },
                    conversation: conversation, now: { .distantPast }
                )
                _ = await provider.fetchResult()
            }
            let manual = CodexManualResetTransport(
                conversation: conversation, loginPath: { $0 }, resolveHome: resolve, resolveExecutable: { _ in "/fixture/bin/codex" }
            )
            #expect(await manual.consume(account: account, key: UUID()) == .success(.nothingToReset))
            let automatic = CodexExpiringResetTransport(
                conversation: conversation, loginPath: { $0 }, resolveExecutable: { _ in "/fixture/bin/codex" }, resolveHome: resolve
            )
            #expect(await automatic.attempt(automaticOperation, account: account) == .declined)
            let expectedCalls = account.borrowedHome == nil ? 2 : 3
            #expect(await conversation.launches == expectedCalls)
        }
    }

    @MainActor @Test(arguments: [RealShapeFixture.LayoutMerge.t3, .separate])
    func layoutFixtureExposesTheRequestedMergedSourceAndLongMetadata(merge: RealShapeFixture.LayoutMerge) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let fixture = try RealShapeFixture(home: home, layoutMerge: merge)
        let store = try fixture.store(preferences: Preferences(defaults: DemoMemoryDefaults()))
        let projection = store.displayProjection(for: .codex)
        let builtIn = AccountKey(providerID: .codex, accountID: .primary)
        let merged = try #require(projection.rows.first { $0.key == projection.mergeMap[builtIn] })
        #expect(merged.label == (merge == .t3 ? RealShapeFixture.shadowLabel : RealShapeFixture.ownedLabel))
        let longAccount = try #require(projection.rows.first { $0.label == RealShapeFixture.longOwnedLabel })
        #expect(store.snapshot(for: longAccount.key).accountEmail == RealShapeFixture.longEmail)
        let available = try #require(store.availableCodexLogins().first { $0.label == RealShapeFixture.longAvailableLabel })
        #expect(store.codexFolderPath(for: available) == "~/" + RealShapeFixture.longFolder)
    }

    @Test func accountsAndPopoverOfferResetAcrossHomeSources() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let fixture = try RealShapeFixture(home: home)
        let store = try fixture.store(preferences: .init(defaults: DemoMemoryDefaults()))
        await store.refreshAll()
        #expect(fixture.installation.claudeInstanceName() == "Fixture Claude")
        let logins = store.discoveredT3CodexAccounts()
        #expect(logins.map(\.label).sorted()
                == [RealShapeFixture.shadowLabel, RealShapeFixture.disabledLabel, RealShapeFixture.localLabel])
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
        let fixture = try RealShapeFixture(home: home)
        let store = try fixture.store(preferences: .init(defaults: DemoMemoryDefaults()))
        let projection = store.displayProjection(for: .codex)
        let defaultKey = AccountKey(providerID: .codex, accountID: .primary)
        #expect(store.accounts(for: .codex).count == 5)
        #expect(projection.rows.map(\.label) == [RealShapeFixture.ownedLabel, "100", "200", "Studio"])
        #expect(projection.mergeMap[defaultKey] == projection.rows.first { $0.label == "100" }?.key)
        #expect(store.menuBarMeters.contains { $0.badge == "100" })
        let local = try #require(store.availableCodexLogins().first)
        #expect(local.label == "Local")
        #expect(store.codexHasSignIn(for: local) == false)
        #expect(store.codexFolderPath(for: local) == "~/.codex-local")
        #expect(store.addAvailableCodexLogin(local))
        await store.waitForAccountProbesToFinish()
        #expect(store.snapshot(for: local.key).accountHealth.needsSignIn)
        #expect(store.expiringResetRows.first { $0.id == local.key }?.label == "Local (T3 Code)")
        let meterRow = try #require(store.menuBarMeterRows.first { $0.key == local.key })
        store.setMenuBarShown(true, for: meterRow)
        #expect(store.menuBarMeters.first { $0.sourceAccountKey == local.key }?.badge == "Local (T3 Code)")
        store.setMeterLabel("WORK", for: meterRow)
        #expect(store.menuBarMeters.first { $0.sourceAccountKey == local.key }?.badge == "WORK")
        store.setMeterLabel("", for: meterRow)
        #expect(store.menuBarMeters.first { $0.sourceAccountKey == local.key }?.badge == "Local (T3 Code)")
    }

    @Test func codexHandoffRescansBeforeReadingUsageAndHonorsStoppedTracking() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let fixture = try RealShapeFixture(home: home)
        let store = try fixture.store(preferences: .init(defaults: DemoMemoryDefaults()))
        let local = try #require(store.availableCodexLogins().first { $0.label == RealShapeFixture.localLabel })
        #expect(store.rescanAfterCodexSignIn(local.key, completion: .failed) == .signedOut)
        #expect(!store.accounts(for: .codex).contains(local))
        let marker = try #require(local.borrowedHome).path.url.appendingPathComponent("auth.json")
        try Data().write(to: marker)
        #expect(store.rescanAfterCodexSignIn(local.key, completion: .succeeded) == .readUsage)
        #expect(store.accounts(for: .codex).contains(local))
        store.setSurfaceEnabled(false, for: .codexSubscription)
        #expect(store.rescanAfterCodexSignIn(local.key, completion: .succeeded) == .signedInWithoutUsageRead)

        #expect(await store.removeAccount(local.key) == .removed)
        #expect(store.rescanAfterCodexSignIn(local.key, completion: .succeeded) == .signedInWithoutUsageRead)
        #expect(!store.accounts(for: .codex).contains(local))
        #expect(store.availableCodexLogins().contains(local))
    }

    @Test func codexRescanDistinguishesARemovedT3LoginFromAnInconclusiveRead() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let fixture = try RealShapeFixture(home: home)
        let store = try fixture.store(preferences: .init(defaults: DemoMemoryDefaults()))
        let local = try #require(store.availableCodexLogins().first { $0.label == "Local" })

        let settings = home.appendingPathComponent(".t3/userdata/settings.json")
        try Data(#"{"providerInstances":{}}"#.utf8).write(to: settings, options: .atomic)

        #expect(store.rescanAfterCodexSignIn(local.key, completion: .failed) == .missing)
        #expect(!store.availableCodexLogins().contains(local))
    }

    @Test func ownedCodexLoginRequiresItsOwnFileBeforeRequestingUsage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let account = ProviderAccount(id: AccountID("fixture-owned"), providerID: .codex, label: "Owned")
        let home = AccountStorage.accountDirectoryURL(for: account, baseDirectoryURL: root)
        let marker = home.appendingPathComponent("auth.json")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try #"cli_auth_credentials_store = "keyring""#.write(
            to: home.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8
        )
        let provider = DemoUsageProvider(id: .codex, displayName: "Codex",
                                         snapshot: .pending(for: .codex), accountID: account.id)
        let store = UsageStore(
            providers: [provider], preferences: .init(defaults: DemoMemoryDefaults()),
            accounts: [account], accountStorage: CodexFixtureAccountStorage(root: root)
        )
        store.setSurfaceEnabled(true, for: .codexSubscription)
        #expect(store.schedulerIsEligible(account.key))
        for completion: SetupHandoffCompletion in [.succeeded, .failed, .unknown] {
            #expect(store.rescanAfterCodexSignIn(account.key, completion: completion) == .signedOut)
        }
        try Data().write(to: marker)
        #expect(store.codexHasSignIn(for: account) == true)
        #expect(store.rescanAfterCodexSignIn(account.key, completion: .succeeded) == .readUsage)
        store.setSurfaceEnabled(false, for: .codexSubscription)
        #expect(store.rescanAfterCodexSignIn(account.key, completion: .succeeded) == .signedInWithoutUsageRead)
    }

    @Test func attachedKeychainHomeRemainsInconclusiveWithFetchingOff() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try RealShapeFixture(home: root)
        let store = try fixture.store(preferences: .init(defaults: DemoMemoryDefaults()))
        let local = try #require(store.availableCodexLogins().first { $0.label == RealShapeFixture.localLabel })
        let directory = try #require(local.borrowedHome?.path.url)
        try #"cli_auth_credentials_store = "auto""#.write(
            to: directory.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8
        )
        store.setSurfaceEnabled(false, for: .codexSubscription)
        #expect(store.rescanAfterCodexSignIn(local.key, completion: .failed) == .undetermined)
        #expect(store.codexHasSignIn(for: local) == nil)
        #expect(store.rescanAfterCodexSignIn(local.key, completion: .succeeded) == .signedInWithoutUsageRead)
    }

    @Test func defaultMigrationRespectsChoicesAndDeduplicatesTheEffectiveHome() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try RealShapeFixture(home: root)
        let defaults = DemoMemoryDefaults()
        let cli = root.appendingPathComponent(".codex")
        let legacy = AccountRegistry(defaults: defaults)
        legacy.recordT3CodexScan(fixture.installation.scanCodexHomes())
        let local = try #require(legacy.hiddenBorrowedAccounts(for: .codex).first { $0.label == "Local" })
        #expect(legacy.restoreBorrowedAccount(local.key))

        let upgraded = AccountRegistry(defaults: defaults, codexDefaultHome: cli)
        upgraded.recordT3CodexScan(fixture.installation.scanCodexHomes())
        #expect(upgraded.accounts(for: .codex).filter(\.isBuiltIn).count == 1)
        #expect(upgraded.accounts(for: .codex).contains(local))
        let shared = try #require(upgraded.accounts(for: .codex).first { $0.label == "100" }?.borrowedHome)
        let alternate = AccountRegistry(defaults: defaults, codexDefaultHome: shared.path.url)
        #expect(alternate.accounts(for: .codex).filter(\.isBuiltIn).count == 1)
        #expect(!alternate.discoveredT3CodexAccounts().contains { $0.label == "100" })
        #expect(upgraded.accounts(for: .codex).contains { $0.label == "100" })

        #expect(upgraded.stopTrackingCLISource(for: .codex))
        upgraded.recordT3CodexScan(fixture.installation.scanCodexHomes())
        #expect(upgraded.accounts(for: .codex).filter(\.isBuiltIn).isEmpty)
        #expect(upgraded.accounts(for: .codex).contains(local))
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

private actor CodexRoutingConversation: CodexAppServerConversing, CodexResetConsuming {
    let expectedHome: String
    private(set) var launches = 0

    init(expectedHome: String) { self.expectedHome = expectedHome }

    private func record(_ launch: CodexAppServerLaunch) {
        launches += 1
        #expect(launch.home.rawPath == expectedHome)
        #expect(launch.environment["CODEX_HOME"] == expectedHome)
    }

    func converse(_ launch: CodexAppServerLaunch) async -> CodexAppServerTranscript {
        record(launch)
        return .init(redemptionResult: .declined)
    }

    func consume(_ launch: CodexAppServerLaunch, idempotencyKey: UUID) async -> CodexAppServerTranscript {
        record(launch)
        return .init(consumeReply: Data(#"{"result":{"outcome":"nothingToReset"}}"#.utf8))
    }
}

private struct CodexFixtureAccountStorage: AccountStorageManaging {
    let root: URL

    func codexHome(for home: PacemarkOwnedHome) -> URL? {
        AccountStorage.accountDirectoryURL(for: home.account, baseDirectoryURL: root)
    }

    func ensureDirectories(for home: PacemarkOwnedHome) -> Result<Void, AccountStorageFailure> { .success(()) }
    func removeDirectories(for home: PacemarkOwnedHome) async -> Result<Void, AccountStorageFailure> { .success(()) }
}
