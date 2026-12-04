import Foundation
import Testing
@testable import PacemarkCore

struct BorrowedHomesTests {
    @Test func ownedAndSetupCapabilitiesAndRelease162RoundTrip() throws {
        let path = try #require(CanonicalHomePath(trustedCanonical: "/fixture/shadow/pro100"))
        let borrowed = ProviderAccount(borrowing: .init(path: path, source: .manual), providerID: .codex, label: "Pro100")
        let cli = ProviderAccount.builtIn(for: .codex)
        let owned = ProviderAccount(id: AccountID("owned"), providerID: .codex, label: "Work")
        #expect(cli.origin == .cliDefault)
        #expect(owned.origin == .pacemarkOwned)
        #expect(borrowed.id == .borrowedHome(path))
        #expect(borrowed.origin == .borrowed(try #require(borrowed.borrowedHome)))
        #expect(!borrowed.isBuiltIn)
        #expect(PacemarkOwnedHome(cli) == nil)
        #expect(PacemarkOwnedHome(owned)?.account == owned)
        #expect(PacemarkOwnedHome(borrowed) == nil)
        #expect(SetupCapableAccount(cli)?.ownedHome == nil)
        #expect(SetupCapableAccount(cli)?.account == cli)
        #expect(SetupCapableAccount(owned)?.ownedHome?.account == owned)
        let borrowedSetup = try #require(SetupCapableAccount(borrowed))
        #expect(borrowedSetup.ownedHome == nil)
        let workspace = URL(fileURLWithPath: "/fixture/support/Claude")
        let marker = AccountStorage.setupCompletionMarker(for: borrowedSetup, builtInClaudeWorkspace: workspace)
        #expect(marker.pendingPath.hasPrefix("/fixture/support/Setup/"))
        #expect(!marker.pendingPath.hasPrefix(path.rawPath))
        let managed = ProviderAccount(
            borrowing: .init(path: path, source: .t3Instance(instanceID: "fixture", displayName: nil)),
            providerID: .codex, label: "Managed"
        )
        #expect(SetupCapableAccount(managed)?.account == managed)
        #expect(SetupCapableAccount(managed)?.ownedHome == nil)
        #expect(PersistedAccount(borrowed) == nil)

        let defaults = try makeDefaults()
        let registry = AccountRegistry(defaults: defaults)
        registry.seed([cli, owned, borrowed])
        let bytes = try #require(defaults.data(forKey: "providerAccounts.v1"))
        let release = try JSONDecoder().decode([Release162ProviderAccount].self, from: bytes)
        // P1: the unnamed CLI account is recreated on read.
        #expect(release.map(\.isBuiltIn) == [false])
        #expect(release.map(\.label) == ["Work"])
        defaults.set(try JSONEncoder().encode(release), forKey: "providerAccounts.v1")
        #expect(registry.accounts(for: .codex) == [cli, owned])
        let config = ProviderAccountConfiguration.make(for: borrowed)
        #expect(config.codexAuthFile == nil && config.codexHomeDirectory?.path == borrowed.borrowedHome?.path.rawPath)
        #expect(config.codexTransport == borrowed.borrowedHome.map(CodexTransport.appServer))

        for invalid in ["relative", "/path/../other", "/path//other", "/path/", "/path/./other", "/"] {
            #expect(CanonicalHomePath(trustedCanonical: invalid) == nil)
        }
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(CanonicalHomePath.self, from: Data("\"/a/../b\"".utf8))
        }
        let encoded = try JSONEncoder().encode(borrowed)
        #expect(try JSONDecoder().decode(ProviderAccount.self, from: encoded) == borrowed)
    }

    @Test func claudeDiscoveryRecognizesTheSharedLoginEvenWhenT3TurnsItOff() {
        let settings = Data(#"""
        {"providerInstances":{
          "a-codex":{"driver":"codex"},
          "b-isolated":{"driver":"claudeAgent","config":{"homePath":"/fixture/other-claude"}},
          "c-disabled":{"driver":"claudeAgent","displayName":"Disabled Claude","enabled":false},
          "d-default":{"driver":"claudeAgent","displayName":"Personal Claude","config":{"homePath":"~/.claude"}}
        }}
        """#.utf8)
        #expect(T3Installation.claudeInstanceName(in: settings, userHome: "/fixture") == "Personal Claude")
        let disabled = Data(#"{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","enabled":false}}}"#.utf8)
        #expect(T3Installation.claudeInstanceName(in: disabled, userHome: "/fixture") == "Claude (T3)")
        let isolated = Data(#"{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","config":{"shadowHomePath":"/fixture/other-claude"}}}}"#.utf8)
        #expect(T3Installation.claudeInstanceName(in: isolated, userHome: "/fixture") == nil)
        let bare = Data(#"{"providerInstances":{"claudeAgent":{"driver":"claudeAgent"}}}"#.utf8)
        #expect(T3Installation.claudeInstanceName(in: bare, userHome: "/fixture") == "Claude (T3)")
        let blank = Data(#"{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","displayName":" \t\n"}}}"#.utf8)
        #expect(T3Installation.claudeInstanceName(in: blank, userHome: "/fixture") == "Claude (T3)")
        #expect(T3Installation.claudeInstanceName(in: Data("{".utf8), userHome: "/fixture") == nil)
    }

    @Test @MainActor func explicitCLIStopSurvivesRestartAndPreservesRegistryEncoding() async throws {
        let defaults = try makeDefaults()
        let registry = AccountRegistry(defaults: defaults)
        let prefs = Preferences(defaults: defaults)
        let storage = DemoAccountStorage()
        let account = ProviderAccount(id: .primary, providerID: .cursor, label: "My CLI", isBuiltIn: true)
        registry.seed([account])
        let bytes = defaults.data(forKey: "providerAccounts.v1")
        let factory: @MainActor (ProviderAccount) -> any UsageProvider = { row in
            DemoUsageProvider(id: row.providerID, displayName: row.providerID.displayName,
                              snapshot: .pending(for: row.providerID), accountID: row.id)
        }
        let live = UsageStore(providers: [factory(account)], preferences: prefs, accountRegistry: registry,
                              accountStorage: storage, providerFactory: factory)
        #expect(await live.stopTrackingBuiltInAccount(for: .cursor) == .notAllowed)
        storage.beginHandoff(account.key)
        #expect(await live.stopTrackingBuiltInAccount(for: .cursor, allowingEmpty: true) == .setupActive)
        storage.endHandoff(account.key)
        #expect(await live.stopTrackingBuiltInAccount(for: .cursor, allowingEmpty: true) == .removed)
        #expect(registry.accounts(for: .cursor, capacity: 1).isEmpty)
        #expect(live.accounts(for: .cursor).isEmpty)
        #expect(live.accountSettingsProviderIDs.contains(.cursor))
        #expect(defaults.data(forKey: "providerAccounts.v1") == bytes)

        let relaunched = UsageStore(providers: [], preferences: prefs, accountRegistry: registry,
                                    accountStorage: storage, providerFactory: factory)
        #expect(relaunched.accountSettingsProviderIDs.contains(.cursor))
        #expect(relaunched.registeredProviderOrder.isEmpty)
        #expect(relaunched.accountCapacity(for: .cursor) == 1)
        #expect(!relaunched.canAddAccount(for: .cursor))
        #expect(relaunched.resumeTrackingBuiltInAccount(for: .cursor) == account)
        #expect(relaunched.accounts(for: .cursor) == [account])
        #expect(defaults.data(forKey: "providerAccounts.v1") == bytes)
    }

    @Test @MainActor func aManualCodexFolderCannotDetachDuringItsLoginHandoff() async throws {
        let defaults = try makeDefaults()
        let registry = AccountRegistry(defaults: defaults)
        let storage = DemoAccountStorage()
        let path = try #require(CanonicalHomePath(trustedCanonical: "/fixture/manual-codex"))
        let store = UsageStore(
            providers: [demoProvider(.builtIn(for: .codex))], preferences: Preferences(defaults: defaults),
            accountRegistry: registry, accountStorage: storage,
            borrowedHomes: BorrowedHomeEnvironment(scanT3: { .notInstalled }, canonicalize: { _ in .success(path) }),
            providerFactory: demoProvider
        )
        let attached = store.addExternalCodexHome(at: path.url, label: "Work")
        let account = try #require(try? attached.get())
        storage.beginHandoff(account.key)

        #expect(await store.removeAccount(account.key) == .setupActive)
        #expect(store.accounts(for: .codex).contains(account))
        #expect(store.accountRemovalStates[account.key] == .setupActive)
        storage.endHandoff(account.key)
        #expect(await store.removeAccount(account.key) == .removed)
        #expect(!store.accounts(for: .codex).contains(account))
    }

    @Test @MainActor func anArmedT3CodexSourceRechecksOnTheNextPopoverOpen() async throws {
        let path = try #require(CanonicalHomePath(trustedCanonical: "/fixture/t3-codex"))
        let account = ProviderAccount(
            borrowing: .init(path: path, source: .t3Instance(instanceID: "fixture", displayName: nil)),
            providerID: .codex, label: "T3"
        )
        let provider = DemoUsageProvider(id: .codex, displayName: "Codex", snapshot: DemoFixture.codexSnapshot,
                                         accountID: account.id)
        let store = UsageStore(providers: [provider], preferences: Preferences(defaults: DemoMemoryDefaults()),
                               accounts: [account], accountStorage: DemoAccountStorage())
        await store.refreshAccount(account.key)
        let signedOut = UsageSnapshot.stale(for: .codex, reason: .providerSetup(.codexSignedOutInT3))
        store.snapshots[account.key] = signedOut
        store.armRecheckOnNextPopoverOpen(account.key)
        store.refreshOnPopoverOpen()
        #expect(store.popoverOpenRechecks.isEmpty)
        await store.waitForAccountProbesToFinish()
        #expect(store.snapshot(for: account.key).freshness == .live)
    }

    @Test @MainActor func stoppingLastT3HomeKeepsExplicitlyStoppedCodexDefaultHidden() async throws {
        let defaults = try makeDefaults()
        let registry = AccountRegistry(defaults: defaults)
        let home = try t3Home("a", name: "Pro100")
        _ = T3DiscoveryCache(defaults: defaults).record(.found([home]))
        #expect(registry.stopTrackingCLISource(for: .codex))
        let account = try #require(registry.accounts(for: .codex).first)
        let store = UsageStore(
            providers: [demoProvider(account)], preferences: Preferences(defaults: defaults),
            accountRegistry: registry, accountStorage: DemoAccountStorage(), providerFactory: demoProvider
        )
        #expect(store.discoveredT3CodexAccounts().map(\.key) == [account.key])
        #expect(await store.removeAccount(account.key, keepingCLISourceStopped: true) == .removed)
        #expect(store.accounts(for: .codex).isEmpty)
        #expect(store.discoveredT3CodexAccounts().map(\.key) == [account.key])
        #expect(store.restoreBorrowedAccount(account.key))
        #expect(store.accounts(for: .codex).map(\.key) == [account.key])
        store.resumeTrackingBuiltInAccount(for: .codex)
        #expect(store.accounts(for: .codex).contains { $0.isBuiltIn })
        await store.waitForAccountProbesToFinish()
    }

    @Test(arguments: [false, true])
    @MainActor func detachClearsManualDisplayPreferencesAndKeepsT3Choices(isT3: Bool) async throws {
        let defaults = DemoMemoryDefaults()
        let registry = AccountRegistry(defaults: defaults)
        let prefs = Preferences(defaults: defaults)
        let home = try t3Home("display-choices", name: "Fixture")
        if isT3 {
            _ = T3DiscoveryCache(defaults: defaults).record(.found([home]))
        } else {
            _ = try registry.addBorrowedHome(home.path, label: "Fixture", for: .codex, capacity: 20).get()
        }
        let accounts = registry.accounts(for: .codex)
        let account = try #require(accounts.first { $0.borrowedHome != nil })
        let store = UsageStore(providers: accounts.map(demoProvider), preferences: prefs, accountRegistry: registry,
                               accountStorage: FailIfTouchedStorage(), providerFactory: demoProvider)
        let meter = try #require(store.menuBarMeterRows.first { $0.key == account.key })
        store.setMenuBarShown(false, for: meter)
        store.setPopoverWindowShown(false, for: account.key, windowID: "weekly")
        #expect(await store.removeAccount(account.key) == .removed)

        #expect(prefs.menuBarMeterSelection?.seenAccounts?.contains(account.key) == isT3)
        #expect(prefs.menuBarMeterSelection?.hidden.contains { $0.account == account.key } == isT3)
        #expect(prefs.popoverHiddenWindows[account.key] == (isT3 ? ["weekly"] : nil))
    }

    @Test @MainActor func hidingADetachedT3HomeKeepsItsParkedWindowChoices() async throws {
        let defaults = DemoMemoryDefaults()
        let registry = AccountRegistry(defaults: defaults)
        let home = try t3Home("parked-visibility", name: "Fixture")
        _ = T3DiscoveryCache(defaults: defaults).record(.found([home]))
        let account = try #require(registry.accounts(for: .codex).first { $0.borrowedHome != nil })
        let borrowed = ScriptedAccountProvider(id: .codex, accountID: account.id)
        let store = UsageStore(
            providers: [borrowed], preferences: Preferences(defaults: defaults), accountRegistry: registry,
            accountStorage: FailIfTouchedStorage(), providerFactory: { row in
                if row.key == account.key { return borrowed }
                return demoProvider(row)
            }, defaultLoginRecords: DemoDefaultLoginRecordStore()
        )
        let identity = try #require(AccountIdentity.codex(accountID: "fixture"))
        func reading(_ identity: AccountIdentityOutcome) -> UsageSnapshot {
            let date = Date()
            return UsageSnapshot(providerID: .codex, windows: [
                UsageWindow(kind: .fiveHour, utilization: 15, resetsAt: date.addingTimeInterval(3_600)),
                UsageWindow(kind: .weekly, utilization: 25, resetsAt: date.addingTimeInterval(86_400)),
            ], planLabel: nil, capturedAt: date, freshness: .live, identity: identity)
        }

        borrowed.set(reading(.known(identity)))
        await store.refreshAccount(account.key, origin: .fullRefresh)
        store.setPopoverWindowShown(false, for: account.key, windowID: "weekly")
        borrowed.set(reading(.absent))
        await store.refreshAccount(account.key, origin: .fullRefresh)
        #expect(store.defaultLoginState?.slot(for: account.key)?.phase == .detached)
        #expect(store.hiddenPopoverWindowIDs(for: account.key).isEmpty)
        store.setPopoverWindowShown(false, for: account.key, windowID: "fiveHour")

        #expect(await store.removeAccount(account.key) == .removed)
        #expect(store.defaultLoginState?.slot(for: account.key)?.parked?.reminders.hiddenPopoverWindows == ["weekly"])

        borrowed.set(reading(.known(identity)))
        #expect(store.restoreBorrowedAccount(account.key))
        await store.refreshAccount(account.key, origin: .fullRefresh)
        #expect(store.hiddenPopoverWindowIDs(for: account.key) == ["weekly", "fiveHour"])
        await store.waitForAccountProbesToFinish()
    }

    @Test @MainActor func observedCLIVersionFollowsTheActiveAttachment() async throws {
        let defaults = try makeDefaults()
        let registry = AccountRegistry(defaults: defaults)
        let account = ProviderAccount.builtIn(for: .codex)
        let store = UsageStore(
            providers: [demoProvider(account)], preferences: Preferences(defaults: defaults),
            accountRegistry: registry, accountStorage: DemoAccountStorage(), providerFactory: demoProvider
        )
        let pending = UsageSnapshot.pending(for: .codex)
        let reading = UsageProviderFetchResult(snapshot: pending, cliVersion: "v0.171.0")
        #expect(store.schedulerMerge(key: account.key, result: reading, attachmentGeneration: 0))
        #expect(store.observedCLIVersions[account.key] == "v0.171.0")
        #expect(store.schedulerMerge(key: account.key, result: .init(snapshot: pending), attachmentGeneration: 0))
        #expect(store.observedCLIVersions[account.key] == "v0.171.0")
        #expect(await store.stopTrackingBuiltInAccount(for: .codex, allowingEmpty: true) == .removed)
        #expect(store.observedCLIVersions[account.key] == nil)
        store.resumeTrackingBuiltInAccount(for: .codex)
        #expect(!store.schedulerMerge(key: account.key, result: reading, attachmentGeneration: 0))
        #expect(store.observedCLIVersions[account.key] == nil)
        await store.waitForAccountProbesToFinish()
    }

    @Test(arguments: ["", " \n\t"])
    func parserFiltersRegularCodexHomesAndDistinguishesReadFailures(blankShadowPath: String) throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = root.appendingPathComponent(".t3/userdata/settings.json")
        let folder = root.appendingPathComponent("shadow", isDirectory: true)
        let off = root.appendingPathComponent("disabled", isDirectory: true)
        let custom = root.appendingPathComponent("custom ", isDirectory: true)
        let cli = root.appendingPathComponent(".codex", isDirectory: true)
        let alias = root.appendingPathComponent("alias", isDirectory: true)
        let owned = root.appendingPathComponent("Pacemark/Accounts", isDirectory: true)
        let install = T3Installation(userHome: root, accountsBase: owned)
        #expect(install.scanCodexHomes() == .notInstalled)
        for directory in [settings.deletingLastPathComponent(), folder, off, custom, cli, owned] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data().write(to: folder.appendingPathComponent("auth.json"))
        try FileManager.default.createDirectory(at: custom.appendingPathComponent("auth.json"),
                                                withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
        let data = try JSONSerialization.data(withJSONObject: ["providerInstances": [
            "codex_pro100": ["driver": "codex", "displayName": "Pro100", "enabled": true,
                            "config": ["shadowHomePath": alias.path, "binaryPath": "/fixture/bin/codex"]],
            "codex_pro200": ["driver": "codex", "displayName": "Pro200", "enabled": false,
                            "config": ["shadowHomePath": off.path, "homePath": cli.path]],
            "codex_old": ["driver": "codex", "displayName": "A disabled alias", "enabled": false,
                          "config": ["shadowHomePath": folder.path, "binaryPath": "/old/bin/codex"]],
            "custom_home": ["driver": "codex", "displayName": " \n", "config": [
                "shadowHomePath": blankShadowPath, "homePath": "~/custom ", "binaryPath": " ",
            ]],
            "codex_managed": ["driver": "codex-managed", "config": ["shadowHomePath": folder.path]],
            "codex": ["driver": "codex", "config": ["shadowHomePath": cli.path]],
            "owned": ["driver": "codex", "config": ["shadowHomePath": owned.path]],
            "empty": ["driver": "codex", "config": ["shadowHomePath": ""]],
            "relative": ["driver": "codex", "config": ["homePath": "custom"]],
            "remote": ["driver": "codex", "config": ["shadowHomePath": root.appendingPathComponent("missing").path]],
        ]])
        let entries = try #require(T3SettingsParser.parse(data))
        #expect(entries.count == 10)
        #expect(entries.first { $0.id == "codex_managed" }?.enabled == true)
        #expect(entries.first { $0.id == "codex_pro200" }?.enabled == false)
        try data.write(to: settings)
        let expected = T3CodexHome(
            instanceID: "codex_pro100", displayName: "Pro100",
            path: try #require(CanonicalHomePath(trustedCanonical: folder.path)), binaryPath: "/fixture/bin/codex",
            hasSignInFile: true
        )
        let disabled = T3CodexHome(
            instanceID: "codex_pro200", displayName: "Pro200",
            path: try #require(CanonicalHomePath(trustedCanonical: off.path)), binaryPath: nil, isEnabledInT3: false,
            hasSignInFile: false
        )
        let customHome = T3CodexHome(
            instanceID: "custom_home", displayName: nil,
            path: try #require(CanonicalHomePath(trustedCanonical: custom.path)), binaryPath: nil,
            hasSignInFile: false
        )
        #expect(install.scanCodexHomes() == .found([expected, disabled, customHome]))
        let oldAlias = T3CodexHome(
            instanceID: "codex_old", displayName: "A disabled alias", path: expected.path,
            binaryPath: "/old/bin/codex", isEnabledInT3: false
        )
        let defaults = DemoMemoryDefaults()
        let cache = T3DiscoveryCache(defaults: defaults)
        #expect(cache.record(.found([oldAlias])))
        #expect(cache.record(.found([oldAlias, expected])))
        #expect(cache.load().map(\.instanceID) == [expected.instanceID])
        #expect(cache.load().first?.isDisabledInT3 == false)
        let account = try #require(AccountRegistry(defaults: defaults).accounts(for: .codex).first { !$0.isBuiltIn })
        #expect(account.id == .borrowedHome(expected.path))
        #expect(account.label == "Pro100")
        #expect(account.borrowedHome?.preferredExecutable == "/fixture/bin/codex")
        #expect(BorrowedHomePaths.canonicalize(cli, userHome: root, accountsBase: owned) == .failure(.isCLIDefault))
        #expect(BorrowedHomePaths.canonicalize(owned, userHome: root, accountsBase: owned) == .failure(.insidePacemarkStorage))
        try Data("{".utf8).write(to: settings)
        #expect(install.scanCodexHomes() == .unreadable)
        try Data("{\"providerInstances\":{}}".utf8).write(to: settings)
        #expect(install.scanCodexHomes() == .found([]))
        #expect(T3SettingsParser.parse(Data("{}".utf8)) == nil)
    }

    @Test func malformedT3EntriesAndFieldsLeaveTheirValidSiblingsReadable() throws {
        let data = Data(#"""
        {"providerInstances":{
          "array":[],
          "null":null,
          "no-driver":{"config":{"homePath":"/fixture"}},
          "invalid-driver":{"driver":5},
          "antigravity":{"driver":"antigravity","enabled":false,"config":[]},
          "codex":{"driver":"codex","enabled":"false","displayName":123,
                   "config":{"shadowHomePath":false,"binaryPath":{},"homePath":"/fixture/codex"}},
          "claude":{"driver":"claudeAgent","displayName":"Claude fixture","config":null}
        }}
        """#.utf8)
        let entries = try #require(T3SettingsParser.parse(data))
        #expect(entries.map(\.id) == ["antigravity", "claude", "codex"])
        let codex = try #require(entries.last)
        #expect(codex.enabled)
        #expect(codex.displayName == nil)
        #expect(codex.shadowHomePath == nil)
        #expect(codex.binaryPath == nil)
        #expect(codex.homePath == "/fixture/codex")
        #expect(entries.first?.enabled == false)
        #expect(entries.first?.homePath == nil)
        #expect(T3Installation.claudeInstanceName(in: data, userHome: "/fixture") == "Claude fixture")
        #expect(T3SettingsParser.parse(Data(#"{"providerInstances":[]}"#.utf8)) == nil)
    }

    @Test(arguments: ["\"keyring\"", "'auto'"])
    func keychainCapableHomesAreTrackedWithoutAnAuthFile(configValue: String) throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = root.appendingPathComponent(".t3/userdata/settings.json")
        let home = root.appendingPathComponent("codex-keychain")
        for directory in [home, settings.deletingLastPathComponent()] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data(#"{"providerInstances":{"keychain":{"driver":"codex","displayName":"Keychain","config":{"homePath":"~/codex-keychain"}}}}"#.utf8)
            .write(to: settings)
        let config = home.appendingPathComponent("config.toml")
        let installation = T3Installation(userHome: root, accountsBase: root.appendingPathComponent("owned"))
        let defaults = DemoMemoryDefaults()
        let registry = AccountRegistry(defaults: defaults)

        let rootSetting = "cli_auth_credentials_store = \(configValue) # use the system keychain\n[mcp_servers]\n"
        try rootSetting.write(to: config, atomically: true, encoding: .utf8)
        let scan = installation.scanCodexHomes()
        guard case .found(let homes) = scan else { Issue.record("Expected a discovered home"); return }
        #expect(try #require(homes.first).hasSignInFile == nil)
        #expect(registry.recordT3CodexScan(scan))
        #expect(registry.accounts(for: .codex).filter { !$0.isBuiltIn }.map(\.label) == ["Keychain"])

        // A similarly named setting in a TOML table does not configure the credential store.
        try ("[mcp_servers.fixture]\n" + rootSetting).write(to: config, atomically: true, encoding: .utf8)
        let otherRegistry = AccountRegistry(defaults: DemoMemoryDefaults())
        #expect(otherRegistry.recordT3CodexScan(installation.scanCodexHomes()))
        #expect(otherRegistry.hiddenBorrowedAccounts(for: .codex).map(\.label) == ["Keychain"])
    }

    @Test func discoveryIsIdempotentAndUserDecisionsSurviveRescans() throws {
        let defaults = try makeDefaults()
        let cache = T3DiscoveryCache(defaults: defaults)
        let registry = AccountRegistry(defaults: defaults)
        let first = try t3Home("a", name: "Pro100")
        let second = try t3Home("b", name: "Pro200")
        #expect(!cache.record(.notInstalled))
        #expect(cache.record(.found([first, second])))
        let bytes = defaults.data(forKey: T3DiscoveryCache.storageKey)
        #expect(!cache.record(.found([second, first, first])))
        #expect(!cache.record(.unreadable))
        #expect(defaults.data(forKey: T3DiscoveryCache.storageKey) == bytes)
        let pro100 = try #require(registry.accounts(for: .codex).first { $0.borrowedHome != nil })
        #expect(registry.accounts(for: .codex).contains { $0.isBuiltIn })
        #expect(!registry.isBuiltInHidden(for: .codex))
        registry.renameAccount(pro100.key, to: "My plan")
        registry.setBorrowedMenuBarBadge("A", for: pro100.id)
        registry.removeAccount(pro100.key)
        // Pacemark 1.3.0's cache omitted disabled homes while retaining the user choices.
        defaults.set(try JSONEncoder().encode([second]), forKey: T3DiscoveryCache.storageKey)
        let updated = T3CodexHome(
            instanceID: "a", displayName: "New name", path: first.path, binaryPath: "/new/codex", isEnabledInT3: false
        )
        #expect(cache.record(.found([updated, second])))
        #expect(registry.accounts(for: .codex).filter { !$0.isBuiltIn }.map(\.label) == ["Pro200"])
        #expect(registry.hiddenBorrowedAccounts(for: .codex).map(\.label) == ["My plan"])
        #expect(registry.borrowedMenuBarBadge(for: pro100.id) == "A")
        #expect(registry.restoreBorrowedAccount(pro100.key))
        #expect(registry.accounts(for: .codex).contains { $0.isBuiltIn })
        #expect(registry.accounts(for: .codex).first { $0.key == pro100.key }?.label == "My plan")
        #expect(cache.record(.notInstalled))
        #expect(!cache.record(.found([])))
        #expect(registry.accounts(for: .codex).map(\.label) == [
            ProviderAccount.builtIn(for: .codex).label, "My plan", "Pro200",
        ])

        var decisions = BorrowedHomeDecisions()
        decisions.manualHomes = [.init(path: first.path, addedAt: .distantPast)]
        let resolved = BorrowedHomeRoster.resolve(discovered: [first, second], decisions: decisions)
        #expect(resolved.visible.count == 2)
        #expect(resolved.visible.first?.borrowedHome?.source.isT3 == true)
    }

    @Test @MainActor func onlyTrackedT3HomesContributeToDisplayAndSignInCounts() async throws {
        let defaults = DemoMemoryDefaults()
        let registry = AccountRegistry(defaults: defaults)
        let pro100 = try t3Home("pro100", name: "100", hasSignInFile: true)
        let pro200 = try t3Home("pro200", name: "200", enabled: false, hasSignInFile: true)
        let local = try t3Home("local", name: "Local", hasSignInFile: false)
        let localKey = AccountKey(providerID: .codex, accountID: .borrowedHome(local.path))
        let settings = ScanBox(.found([local, pro100, pro200]))
        let provider: @MainActor (ProviderAccount) -> any UsageProvider = { account in
            let snapshot: UsageSnapshot = account.isBuiltIn || account.key == localKey
                ? .stale(for: .codex, reason: .providerSetup(.codexSignedOutInT3)) : DemoFixture.codexSnapshot
            return DemoUsageProvider(id: .codex, displayName: "Codex", snapshot: snapshot, accountID: account.id)
        }
        let store = UsageStore(
            providers: registry.accounts(for: .codex).map(provider), preferences: Preferences(defaults: defaults),
            accountRegistry: registry, accountStorage: FailIfTouchedStorage(),
            borrowedHomes: BorrowedHomeEnvironment(scanT3: { settings.scan }, canonicalize: { _ in .success(local.path) }),
            providerFactory: provider
        )
        func needsSignIn() -> Int {
            store.displayAccounts(for: .codex).count { store.snapshot(for: $0.key).accountHealth.needsSignIn }
        }

        #expect(store.rescanBorrowedHomes().visibleT3Homes == 2)
        await store.refreshAll()
        #expect(store.discoveredT3CodexAccounts().map(\.label) == ["100", "200", "Local"])
        #expect(store.codexHomesDisabledInT3 == [.borrowedHome(pro200.path)])
        #expect(store.codexHomesWithoutSignInFile == [localKey.accountID])
        #expect(!store.accounts(for: .codex).contains { $0.key == localKey })
        #expect(!store.displayAccounts(for: .codex).contains { $0.key == localKey })
        #expect(needsSignIn() == 1)

        #expect(store.restoreBorrowedAccount(localKey))
        await store.waitForAccountProbesToFinish()
        #expect(needsSignIn() == 2)
        #expect(store.rescanBorrowedHomes().visibleT3Homes == 3)
        #expect(AccountRegistry(defaults: defaults).accounts(for: .codex).contains { $0.key == localKey })

        #expect(await store.removeAccount(localKey) == .removed)
        let signedInLocal = try t3Home("local", name: "Local", hasSignInFile: true)
        let signedOut200 = try t3Home("pro200", name: "200", enabled: false, hasSignInFile: false)
        settings.scan = .found([signedInLocal, pro100, signedOut200])
        #expect(store.rescanBorrowedHomes().visibleT3Homes == 2)
        #expect(store.hiddenBorrowedAccounts(for: .codex).map(\.key) == [localKey])
        #expect(store.codexHomesWithoutSignInFile == [.borrowedHome(pro200.path)])
        #expect(needsSignIn() == 1)
    }

    @Test func signingInStartsTrackingAHomeThatWasAvailable() throws {
        let registry = AccountRegistry(defaults: DemoMemoryDefaults())
        let signedOut = try t3Home("local", name: "Local", hasSignInFile: false)
        let signedIn = try t3Home("local", name: "Local", hasSignInFile: true)
        #expect(registry.recordT3CodexScan(.found([signedOut])))
        #expect(registry.hiddenBorrowedAccounts(for: .codex).map(\.label) == ["Local"])
        #expect(registry.recordT3CodexScan(.found([signedIn])))
        #expect(registry.accounts(for: .codex).filter { !$0.isBuiltIn }.map(\.label) == ["Local"])
        #expect(registry.hiddenBorrowedAccounts(for: .codex).isEmpty)
    }

    @Test(arguments: [SlotRecord.Phase.lapsed, .cleared])
    func migrationPreservesLapsedSlotsWithoutContinuity(phase: SlotRecord.Phase) throws {
        let defaults = DemoMemoryDefaults()
        let registry = AccountRegistry(defaults: defaults)
        let home = try t3Home("retained", name: "Retained")
        defaults.set(try JSONEncoder().encode([home]), forKey: T3DiscoveryCache.storageKey)
        let key = AccountKey(providerID: .codex, accountID: .borrowedHome(home.path))
        var slot = SlotRecord(key: key)
        slot.phase = phase
        slot.binding = try #require(AccountIdentity.codex(accountID: "fixture-account"))
        slot.parked = ParkedAccount(identity: slot.binding,
                                    snapshot: StoredSnapshot(key: key, snapshot: DemoFixture.codexSnapshot))
        slot.continuityRemoved = true
        let records = DefaultLoginRecordsState(slots: [slot])
        DefaultLoginRecordStore(defaults: defaults).write(try #require(DefaultLoginRecordsCodec.encode(records)))
        #expect(UsageContinuityCache(defaults: defaults).load()[key] == nil)

        let signedOut = try t3Home("retained", name: "Retained", hasSignInFile: false)
        #expect(registry.recordT3CodexScan(.found([signedOut])))
        let tracksHome = registry.accounts(for: .codex).contains { $0.key == key }
        #expect(tracksHome == (phase == .lapsed))
        #expect(!registry.recordT3CodexScan(.found([signedOut])))
    }

    @Test func olderCacheMigratesAnUnchosenSignedOutHomeAndKeepsPriorTracking() throws {
        let defaults = DemoMemoryDefaults()
        let registry = AccountRegistry(defaults: defaults)
        let pro100 = try t3Home("pro100", name: "100")
        let pro200 = try t3Home("pro200", name: "200", enabled: false)
        let local = try t3Home("local", name: "Local")
        let chosen = try t3Home("chosen", name: "Chosen")
        let retained = try t3Home("retained", name: "Retained")
        let oldCache = [pro100, pro200, local, chosen, retained]
        defaults.set(try JSONEncoder().encode(oldCache), forKey: T3DiscoveryCache.storageKey)
        let chosenKey = AccountKey(providerID: .codex, accountID: .borrowedHome(chosen.path))
        let retainedKey = AccountKey(providerID: .codex, accountID: .borrowedHome(retained.path))
        #expect(registry.promote(chosenKey))
        UsageContinuityCache(defaults: defaults).save(DemoFixture.codexSnapshot, for: retainedKey)
        #expect(Set(registry.accounts(for: .codex).filter { !$0.isBuiltIn }.map(\.label)) == ["100", "200", "Local", "Chosen", "Retained"])
        #expect(!registry.recordT3CodexScan(.unreadable))
        let scanned = try [
            t3Home("pro100", name: "100", hasSignInFile: true),
            t3Home("pro200", name: "200", enabled: false, hasSignInFile: true),
            t3Home("local", name: "Local", hasSignInFile: false),
            t3Home("chosen", name: "Chosen", hasSignInFile: false),
            t3Home("retained", name: "Retained", hasSignInFile: false),
        ]
        #expect(registry.recordT3CodexScan(.found(scanned)))
        let kept: Set<String> = ["100", "200", "Chosen", "Retained"]
        #expect(Set(registry.accounts(for: .codex).filter { !$0.isBuiltIn }.map(\.label)) == kept)
        #expect(registry.hiddenBorrowedAccounts(for: .codex).map(\.label) == ["Local"])

        let primary = try #require(registry.accounts(for: .codex).first { $0.label == "100" })
        #expect(registry.promote(primary.key))
        let signedInLocal = try t3Home("local", name: "Local", hasSignInFile: true)
        #expect(registry.recordT3CodexScan(.found(scanned.filter { $0.path != local.path } + [signedInLocal])))
        #expect(Set(registry.accounts(for: .codex).filter { !$0.isBuiltIn }.map(\.label)) == kept.union(["Local"]))
        #expect(registry.hiddenBorrowedAccounts(for: .codex).isEmpty)
    }

    @Test @MainActor func disabledAndMissingHomesKeepContinuityAcrossRelaunchUntilExplicitHide() async throws {
        let defaults = try makeDefaults()
        let registry = AccountRegistry(defaults: defaults)
        let cache = UsageContinuityCache(defaults: defaults)
        let ledger = UseItUpLedger(defaults: defaults)
        let baseline = BankedResetNotificationBaseline(defaults: defaults)
        let records = DemoDefaultLoginRecordStore()
        let folder = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = try #require(BorrowedHomePaths.existingDirectory(folder))
        let t3 = T3CodexHome(instanceID: "a", displayName: "Pro200", path: path, binaryPath: nil)
        let settings = ScanBox(.found([t3]))
        let key = AccountKey(providerID: .codex, accountID: .borrowedHome(t3.path))
        let now = Date()
        let identity = try #require(AccountIdentity.codex(accountID: "fixture-account"))
        let snapshot = UsageSnapshot(providerID: .codex, windows: [
            UsageWindow(kind: .weekly, utilization: 20, resetsAt: now.addingTimeInterval(3600)),
        ], planLabel: nil, capturedAt: now, freshness: .live, identity: .known(identity))
        let provider: @MainActor (ProviderAccount) -> any UsageProvider = { account in
            guard let home = account.borrowedHome else { return demoProvider(account) }
            return CodexAppServerProvider(
                accountID: account.id, home: home, resolveExecutable: { _ in "/fixture/bin/codex" },
                conversation: UnavailableCodexAppServer(), now: { now }
            )
        }
        func launch() -> UsageStore {
            UsageStore(
                providers: registry.accounts(for: .codex).map(provider), preferences: Preferences(defaults: defaults),
                accountRegistry: registry, accountStorage: FailIfTouchedStorage(),
                borrowedHomes: BorrowedHomeEnvironment(scanT3: { settings.scan }, canonicalize: { _ in .success(path) }),
                providerFactory: provider, continuityCache: cache, defaultLoginRecords: records,
                notificationCoordinator: NotificationCoordinator(
                    poster: InertNotificationPoster(), useItUpLedger: ledger, bankedResetBaseline: baseline
                ), now: { now }
            )
        }
        let store = launch()
        #expect(store.rescanBorrowedHomes().visibleT3Homes == 1)
        #expect(store.accounts(for: .codex).filter { !$0.isBuiltIn }.map(\.key) == [key])
        #expect(store.schedulerMerge(key: key, result: .init(snapshot: snapshot),
                                     attachmentGeneration: store.attachmentGenerations[key, default: 0]))
        #expect(store.defaultLoginState?.slot(for: key)?.binding == identity)
        #expect(store.snapshot(for: key).windows.count == 1)
        let entry = UseItUpLedgerEntry(account: key, windowID: "weekly", deadline: now, firedKeys: ["one"])
        ledger.restore([entry], for: key, now: now)
        baseline.record(count: 3, for: key)
        registry.renameAccount(key, to: "My plan")
        registry.setBorrowedMenuBarBadge("P", for: key.accountID)
        let decisions = defaults.data(forKey: BorrowedHomeDecisions.storageKey)
        let disabled = T3CodexHome(
            instanceID: t3.instanceID, displayName: t3.displayName, path: path, binaryPath: nil, isEnabledInT3: false
        )
        settings.scan = .found([disabled])
        #expect(store.rescanBorrowedHomes().visibleT3Homes == 1)
        #expect(store.accounts(for: .codex).filter { !$0.isBuiltIn }.map(\.key) == [key])
        #expect(store.accounts(for: .codex).first { $0.key == key }?.label == "My plan")
        #expect(store.codexHomesDisabledInT3 == [key.accountID])
        #expect(defaults.data(forKey: BorrowedHomeDecisions.storageKey) == decisions)
        await store.refreshAccount(key)
        #expect(store.snapshot(for: key).freshness == .stale(.providerSetup(.codexAppServerUnavailable)))
        #expect(!store.snapshot(for: key).windows.isEmpty)
        settings.scan = .unreadable
        #expect(!store.rescanBorrowedHomes().read)
        #expect(store.accounts(for: .codex).filter { !$0.isBuiltIn }.map(\.key) == [key])
        try FileManager.default.removeItem(at: folder)
        settings.scan = .found([])
        #expect(store.rescanBorrowedHomes().visibleT3Homes == 1)
        #expect(store.accounts(for: .codex).filter { !$0.isBuiltIn }.map(\.key) == [key])
        await store.refreshAccount(key)
        #expect(store.snapshot(for: key).freshness == .stale(.providerSetup(.codexHomeMissing)))
        #expect(!store.snapshot(for: key).windows.isEmpty)
        #expect(defaults.data(forKey: BorrowedHomeDecisions.storageKey) == decisions)
        #expect(cache.load()[key] != nil)
        #expect(ledger.entry(for: key, windowID: "weekly") == entry)
        #expect(baseline.baselineCount(for: key) == 3)

        let relaunched = launch()
        #expect(relaunched.accounts(for: .codex).first { $0.key == key }?.label == "My plan")
        #expect(relaunched.defaultLoginState?.slot(for: key)?.binding == identity)
        #expect(relaunched.snapshot(for: key).windows.first?.utilization == 20)
        #expect(relaunched.snapshot(for: key).windows.first?.observedAt == now)
        #expect(relaunched.menuBarBadge(for: key) == "P")
        await relaunched.refreshAccount(key)
        #expect(relaunched.snapshot(for: key).freshness == .stale(.providerSetup(.codexHomeMissing)))
        #expect(relaunched.snapshot(for: key).windows.first?.observedAt == now)
        #expect(await relaunched.removeAccount(key) == .removed)
        #expect(relaunched.rescanBorrowedHomes().visibleT3Homes == 0)
        #expect(relaunched.accounts(for: .codex).allSatisfy { $0.key != key })
        #expect(cache.load()[key] == nil)
        #expect(ledger.entry(for: key, windowID: "weekly") == nil)
        #expect(baseline.baselineCount(for: key) == nil)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        settings.scan = .found([t3])
        #expect(relaunched.rescanBorrowedHomes().visibleT3Homes == 0)
        #expect(relaunched.hiddenBorrowedAccounts(for: .codex).map(\.key) == [key])
        #expect(launch().accounts(for: .codex).allSatisfy { $0.key != key })
    }

    @Test @MainActor func manualFolderCanBecomeT3WithSameKeyBadgeAndContinuity() async throws {
        let defaults = try makeDefaults()
        let folder = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let witness = folder.appendingPathComponent("keep")
        try Data().write(to: witness)
        let canonical = try #require(CanonicalHomePath(trustedCanonical: folder.path))
        let settings = ScanBox(.notInstalled)
        let prefs = Preferences(defaults: defaults)
        prefs.menuBarFillSource = .providers([.codex])
        let registry = AccountRegistry(defaults: defaults)
        var origins: [AccountOrigin] = []
        let store = UsageStore(
            providers: [demoProvider(.builtIn(for: .codex))], preferences: prefs,
            accountRegistry: registry, accountStorage: FailIfTouchedStorage(),
            borrowedHomes: BorrowedHomeEnvironment(scanT3: { settings.scan }, canonicalize: { _ in .success(canonical) }),
            providerFactory: { account in origins.append(account.origin); return demoProvider(account) }
        )
        let account = try store.addExternalCodexHome(at: folder, label: "Pro100").get()
        #expect(account.borrowedHome?.source == .manual)
        #expect(store.menuBarMeters.map(\.badge) == [nil, nil])
        #expect(store.menuBarMeters.map(\.glyph) == [.providerMark(.codex), .providerMark(.codex)])
        store.setMenuBarBadge(" 2k! ", for: account.key)
        #expect(store.menuBarBadge(for: account.key) == "2K")
        #expect(store.addExternalCodexHome(at: folder, label: nil) == .failure(.alreadyTracked(account.key)))
        await store.waitForAccountProbesToFinish()
        let reading = UsageSnapshot.live(.codex, windows: [
            UsageWindow(kind: .weekly, utilization: 42, resetsAt: .distantFuture),
        ])
        store.snapshots[account.key] = reading
        settings.scan = .found([T3CodexHome(instanceID: "x", displayName: "Changed", path: canonical, binaryPath: "/new/codex")])
        store.rescanBorrowedHomes()
        #expect(origins.compactMap { origin -> BorrowedHomeSource? in
            guard case .borrowed(let home) = origin else { return nil }
            return home.source
        } == [.manual, .t3Instance(instanceID: "x", displayName: "Changed")])
        #expect(store.accounts(for: .codex).map(\.label) == ["Main", "Pro100"])
        #expect(store.snapshot(for: account.key) == reading)
        #expect(store.menuBarBadge(for: account.key) == "2K")
        #expect(store.accounts(for: .codex).count == 2)
        let borrowedMeter = try #require(store.menuBarMeterRows.first { $0.key == account.key })
        store.setMenuBarShown(false, for: borrowedMeter)
        #expect(store.menuBarMeters.map(\.sourceAccountKey) == [ProviderAccount.builtIn(for: .codex).key])
        #expect(await store.removeAccount(account.key) == .removed)
        #expect(FileManager.default.fileExists(atPath: witness.path))
        settings.scan = .found([])
        store.rescanBorrowedHomes()
        #expect(store.accounts(for: .codex).map(\.id) == [.primary])
        let reacquired = try store.addExternalCodexHome(at: folder, label: "Folder").get()
        #expect(await store.removeAccount(reacquired.key) == .removed)
        #expect(FileManager.default.fileExists(atPath: witness.path))
        #expect(store.menuBarBadge(for: reacquired.key) == nil)
        await store.waitForAccountProbesToFinish()
    }

}

private struct UnavailableCodexAppServer: CodexAppServerConversing {
    func converse(_ launch: CodexAppServerLaunch) async -> CodexAppServerTranscript { .init(spawnFailed: true) }
}

private final class ScanBox: @unchecked Sendable {
    private let lock = NSLock()
    private var state: T3CodexScan
    init(_ state: T3CodexScan) { self.state = state }
    var scan: T3CodexScan {
        get { lock.withLock { state } }
        set { lock.withLock { state = newValue } }
    }
}

private struct FailIfTouchedStorage: AccountStorageManaging {
    func ensureDirectories(for home: PacemarkOwnedHome) -> Result<Void, AccountStorageFailure> {
        Issue.record("Unexpected directory creation")
        return .failure(.createFailed)
    }

    func setupHandoffIsActive(for setup: SetupCapableAccount) async -> Bool {
        #expect(setup.account.borrowedHome != nil, "Only borrowed homes use this fixture's handoff")
        return false
    }

    func removeDirectories(for home: PacemarkOwnedHome) async -> Result<Void, AccountStorageFailure> {
        Issue.record("Unexpected directory removal")
        return .failure(.removeFailed)
    }
}

private func demoProvider(_ row: ProviderAccount) -> any UsageProvider {
    DemoUsageProvider(id: row.providerID, displayName: "Codex", snapshot: .pending(for: row.providerID), accountID: row.id)
}

private func t3Home(_ id: String, name: String, enabled: Bool = true, hasSignInFile: Bool? = nil) throws -> T3CodexHome {
    let path = try #require(CanonicalHomePath(trustedCanonical: "/fixture/\(id)"))
    return T3CodexHome(instanceID: id, displayName: name, path: path, binaryPath: nil,
                       isEnabledInT3: enabled, hasSignInFile: hasSignInFile)
}

private func makeDefaults() throws -> UserDefaults {
    DemoMemoryDefaults()
}

func fixtureDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("PacemarkT3Tests-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    // Foundation can spell the temporary directory via /var even after URL resolution.
    return try #require(BorrowedHomePaths.existingDirectory(url)?.url)
}
