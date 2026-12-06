import Foundation
import Testing
@testable import PacemarkCore

@MainActor
struct ProductUpgradeTests {
    private let defaults = DemoMemoryDefaults()
    private var preferences: Preferences { Preferences(defaults: defaults) }
    private let codex = ProviderAccount.builtIn(for: .codex)
    private let claude = ProviderAccount.builtIn(for: .claude)
    private let antigravity = ProviderAccount.builtIn(for: .antigravity)

    // P1
    // P2
    @Test func legacySelectionsKeepOnlyVisibleCaptionsAndPreserveVisibility() throws {
        let homeA = try namedHome("100")
        let homeB = try namedHome("200")
        let hidden = try namedHome("Local")
        try seedSelection(shown: [.init(account: homeA.key, label: "Work"), .init(account: homeB.key),
                                  .init(account: claude.key, window: .limit("weekly"))],
                          hidden: [.init(account: hidden.key)], hadAutomaticLabels: true)
        defaults.set(["key:\(claude.key.description)": ["fiveHour"]], forKey: "t3.popover.hiddenWindows")
        let expectedKeys = [homeA.key, homeB.key, claude.key]
        let states = try twice(accounts: [claude, homeA, homeB, hidden, antigravity]) { store in
            #expect(store.menuBarMeterRows.filter(\.isShown).map(\.key) == expectedKeys)
            #expect(store.menuBarMeterRows.filter { !$0.isShown }.map(\.key) == [hidden.key])
            #expect(store.menuBarMeters.map(\.badge) == ["Work", "200", nil])
            #expect(store.menuBarMeterSelection.hidden.first?.label == "")
            #expect(store.hiddenPopoverWindowIDs(for: claude.key) == ["fiveHour"])
            #expect(store.enabledSurfaces == [.claudeSubscription, .codexSubscription])
            return store.menuBarMeterSelection
        }
        #expect(states[0] == states[1])
    }

    // P2
    @Test func pre74ManualOverrideKeepsTheAlreadyVisibleMeterOrder() throws {
        preferences.subscriptionProviderOrder = [.claude, .codex]
        try seedSelection(shown: [.init(account: codex.key), .init(account: claude.key)], orderOverride: [.claude, .codex])
        _ = try twice(accounts: [claude, codex]) { store in
            #expect(store.providerOrder == [.claude, .codex])
            #expect(store.menuBarMeterRows.filter(\.isShown).map(\.key) == [codex.key, claude.key])
        }
    }

    // P2
    @Test func pre74CardDerivedOrderStaysVisibleOnUpgrade() throws {
        preferences.subscriptionProviderOrder = [.codex, .claude]
        try seedSelection(shown: [.init(account: claude.key), .init(account: codex.key)], orderOverride: [.claude, .codex])
        _ = try twice(accounts: [claude, codex]) { store in
            #expect(store.menuBarMeterRows.filter(\.isShown).map(\.key) == [codex.key, claude.key])
            #expect(store.menuBarMeterSelection.legacyProviderOrderOverride == nil)
        }
        #expect(preferences.menuBarMeterSelection?.items.map(\.account) == [codex.key, claude.key])
    }

    // P1
    // P2
    @Test func pre79UpgradeKeepsSharedCaptionsAndDropsSoloAutomaticCaption() throws {
        let work = ProviderAccount(id: AccountID("work"), providerID: .claude, label: "Work")
        try seedSelection(shown: [.init(account: claude.key), .init(account: work.key), .init(account: codex.key)],
                          hadAutomaticLabels: true)
        _ = try twice(accounts: [claude, work, codex]) { store in
            #expect(store.menuBarMeters.map(\.badge) == ["Main", "Work", nil])
            #expect(preferences.menuBarMeterSelection?.items.map(\.label) == ["Main", "Work", ""])
        }
    }

    // P2: an exact legacy badge survives even when it equals the old account name.
    @Test func legacyBadgeGoldenCarriesOnlyTheMatchingAccountCaption() throws {
        let work = try namedHome("Work")
        let second = try namedHome("Studio")
        preferences.menuBarAccountBadges = [work.key: "Work"]
        try seedSelection(shown: [.init(account: work.key, label: "Work")],
                          hidden: [.init(account: second.key)], hadAutomaticLabels: true, hadExplicitLabels: false)
        _ = try twice(accounts: [work, second]) { store in
            #expect(store.menuBarMeters.map(\.badge) == ["Work"])
            #expect(preferences.menuBarMeterSelection?.items.map(\.label) == ["Work"])
            #expect(preferences.menuBarMeterSelection?.hidden.map(\.label) == [""])
        }
    }

    // P2: a saved borrowed badge is still evidence when its home is temporarily absent.
    @Test func unavailableBorrowedHomeKeepsItsExactLegacyBadge() throws {
        let work = try namedHome("Work")
        AccountRegistry(defaults: defaults).setBorrowedMenuBarBadge("Team", for: work.id)
        try seedSelection(shown: [.init(account: codex.key)], hidden: [.init(account: work.key)],
                          hadAutomaticLabels: true)
        _ = try twice(accounts: [codex]) { store in
            #expect(store.menuBarMeterSelection.items.map(\.label) == [""])
            #expect(store.menuBarMeterSelection.hidden.map(\.label) == ["Team"])
        }
    }

    // P2: labels off, Tightest only and newly appended accounts are not proof of a caption.
    @Test(arguments: ["labelsOff", "tightest", "newAccount"])
    func cannotInventCaptionFromCurrentAccountNames(scenario: String) throws {
        let work = try namedHome("Work")
        let second = try namedHome("Studio")
        if scenario == "labelsOff" { defaults.set("off", forKey: "t3.menuBar.accountLabels") }
        let shown: [MenuBarMeterSelection.Item] = scenario == "newAccount"
            ? [.init(account: work.key)] : [.init(account: work.key), .init(account: second.key)]
        try seedSelection(shown: shown, hadAutomaticLabels: true,
                          mode: scenario == "tightest" ? .tightest : .chosen)
        _ = try twice(accounts: [work, second]) { store in
            #expect(store.menuBarMeterSelection.items.map(\.label) == ["", ""])
            #expect(store.menuBarMeterSelection.materializedAutomaticLabels == true)
        }
    }

    // P1
    // P2
    @Test func trackedCodexNamesAndAnAvailableLocalHomeSurviveRelaunch() throws {
        let team = try namedHome("Team")
        let local = try namedHome("Local")
        let teamPath = try #require(team.borrowedHome?.path)
        let localPath = try #require(local.borrowedHome?.path)
        let legacyCache = [
            T3CodexHome(instanceID: "team", displayName: "Team", path: teamPath, binaryPath: nil, hasSignInFile: true),
            T3CodexHome(instanceID: "local", displayName: "Local", path: localPath, binaryPath: nil, hasSignInFile: false)
        ]
        defaults.set(try JSONEncoder().encode(legacyCache), forKey: T3DiscoveryCache.storageKey)
        var decisions = BorrowedHomeDecisions()
        decisions.labels[team.id] = "My Team"
        decisions.hidden.insert(local.id)
        defaults.set(try JSONEncoder().encode(decisions), forKey: BorrowedHomeDecisions.storageKey)
        defaults.set(try JSONEncoder().encode(Set([ProviderID.codex])), forKey: "hiddenBuiltInAccounts.v1")
        try seedSelection(shown: [.init(account: team.key)], hidden: [])
        _ = try twice(accounts: nil) { store in
            #expect(store.accounts(for: .codex).map(\.key) == [team.key])
            #expect(store.accounts(for: .codex).map(\.label) == ["My Team"])
            #expect(store.availableCodexLogins().map(\.key).contains(local.key))
            #expect(store.availableCodexLogins().first { $0.key == local.key }?.label == "Local")
            #expect(store.menuBarMeters.map(\.badge) == [nil])
        }
        #expect(defaults.data(forKey: BorrowedHomeDecisions.storageKey).flatMap {
            try? JSONDecoder().decode(BorrowedHomeDecisions.self, from: $0)
        } == decisions)
    }

    // P1
    // P2
    @Test func discoveringANewHomeAddsAnUnlabelledMeter() throws {
        let local = try namedHome("Local")
        let hidden = try namedHome("Hidden")
        try seedSelection(shown: [.init(account: codex.key)], hidden: [.init(account: hidden.key)])
        _ = try twice(accounts: [codex, local, hidden]) { store in
            #expect(store.menuBarMeterRows.filter(\.isShown).map(\.key) == [codex.key, local.key])
            #expect(store.menuBarMeterRows.filter { !$0.isShown }.map(\.key) == [hidden.key])
            #expect(store.menuBarMeters.map(\.badge) == [nil, nil])
        }
    }

    // P1, P2: the two stored account keys remain independent even on one card.
    @Test(arguments: [false, true])
    func grokBuildUpgradeKeepsSourceChoicesAndUsesTheFirstCardSlot(bothEnabled: Bool) async throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/grok-build-upgrade.json")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        defaults.set(try #require(json["cardOrder"] as? [String]), forKey: "subscriptionProviderOrder.v1")
        defaults.set(true, forKey: "surfaceEnabled.cursorSubscription")
        defaults.set(bothEnabled, forKey: "surfaceEnabled.grokSubscription")
        let meters = try #require(json["meterSelection"])
        defaults.set(try JSONSerialization.data(withJSONObject: meters), forKey: Preferences.menuBarMetersKey)

        let registry = AccountRegistry(defaults: defaults)
        let fixture = DemoFixture.multiFixture(for: .grokBuildSeparate)
        let grok = ProviderAccount.builtIn(for: .grok).key
        let agent = ProviderAccount.builtIn(for: .cursor).key
        registry.renameAccount(grok, to: "Weekend Account")
        registry.renameAccount(agent, to: "Studio Account")
        defaults.set(["key:cursor/primary"], forKey: "paceExcludedAccounts.v2")
        preferences.popoverHiddenWindows = [grok: ["billing:Weekly"]]
        let all = fixture.providers + [
            DemoUsageProvider(id: .copilot, displayName: ProviderID.copilot.displayName, snapshot: .pending(for: .copilot)),
            DemoUsageProvider(id: .claude, displayName: ProviderID.claude.displayName, snapshot: .pending(for: .claude))
        ]
        for _ in 0..<2 {
            let store = UsageStore(providers: all, preferences: preferences, accountRegistry: registry,
                                   accountStorage: DemoAccountStorage(), now: { DemoFixture.now })
            await store.refreshAll()
            #expect(store.accountSettingsProviderOrder == [.grok, .copilot, .claude])
            #expect(store.providerOrder == [.grok, .claude])
            #expect(!store.isSurfaceEnabled(.copilotSubscription))
            #expect(store.displayPrimaryKey(for: .grok) == (bothEnabled ? grok : agent))
            #expect(Set(store.displayAccounts(for: .grok).map(\.label)) == ["Weekend Account", "Studio Account"])
            #expect(store.menuBarMeterRows.filter(\.isShown).map(\.key) == [agent, claude.key])
            #expect(store.menuBarMeterSelection.items.map(\.label) == ["Studio", "Claude"])
            #expect(store.menuBarMeterSelection.items.first?.window == .limit("billing:Cursor Models"))
            #expect(store.menuBarMeterSelection.hidden == [.init(account: grok, window: .limit("billing:Weekly"), label: "Weekend")])
            #expect(store.hiddenPopoverWindowIDs(for: grok) == ["billing:Weekly"])
            #expect(!store.isPaceAccountIncluded(agent))
            #expect(store.isPaceAccountIncluded(grok))
        }
        #expect(defaults.object(forKey: "surfaceEnabled.cursorSubscription") == nil)
        #expect(preferences.subscriptionProviderOrder == [.grok, .copilot, .claude])
    }

    @Test func grokBrandingUsesBothLiveSourcesWithoutChangingTheirSavedIdentity() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let registry = AccountRegistry(defaults: defaults)
        preferences.setSurfaceEnabled(true, for: .grokSubscription)
        preferences.subscriptionProviderOrder = [.grok, .claude]
        let grok = ProviderAccount.builtIn(for: .grok)
        let agent = ProviderAccount.builtIn(for: .cursor)
        registry.renameAccount(grok.key, to: "Weekend Account")
        let weeklyID = WindowKind.weekly.persistentID
        preferences.menuBarMeterSelection = MenuBarMeterSelection(items: [
            .init(account: grok.key, window: .limit(weeklyID), label: "Weekend"),
            .init(account: agent.key, window: .limit(weeklyID), label: "CLI"),
        ])

        func source(_ id: ProviderID, shared: Bool, live: Bool = true) -> DemoUsageProvider {
            let snapshot = UsageSnapshot(
                providerID: id, windows: [.init(kind: .weekly, utilization: 30, resetsAt: now.addingTimeInterval(86400))],
                planLabel: "Plus", capturedAt: now,
                freshness: live ? .live : .stale(.transient("Retry")),
                identity: AccountIdentity.grokBuild(userID: "fixture-shared", source: id).map(AccountIdentityOutcome.known),
                usesUnifiedGrokBilling: shared
            )
            return DemoUsageProvider(id: id, displayName: id.displayName, snapshot: snapshot)
        }
        func store(agentShared: Bool) -> UsageStore {
            UsageStore(providers: [source(.grok, shared: true), source(.cursor, shared: agentShared)],
                       preferences: preferences, accountRegistry: registry, accountStorage: DemoAccountStorage(),
                       now: { now })
        }

        let mixed = store(agentShared: false)
        await mixed.refreshAll()
        #expect(mixed.displayAccounts(for: .grok).count == 1)
        #expect(mixed.subscriptionName(for: .grok) == "Grok Build")
        #expect(mixed.subscriptionName(for: .cursor) == "Grok Build")
        let before = mixed.menuBarMeterSelection
        let account = try #require(mixed.menuBarMeterRows.first?.key)

        let unified = store(agentShared: true)
        await unified.refreshAll()
        #expect(unified.subscriptionName(for: .grok) == "X")
        #expect(unified.subscriptionName(for: .cursor) == "X")
        #expect(unified.menuBarMeterSelection == before)
        #expect(unified.menuBarMeterRows.first?.key == account)
        #expect(unified.displayAccounts(for: .grok).first?.label == "Weekend Account")
        #expect(preferences.subscriptionProviderOrder == [.grok, .claude])
        #expect(preferences.isSurfaceEnabled(.grokSubscription))
        #expect(unified.menuBarMeters.first?.glyph == .xSubscription)

        unified.snapshots[agent.key] = await source(.cursor, shared: false, live: false).fetchSnapshot()
        #expect(unified.subscriptionName(for: .grok) == "X")
        unified.snapshots[grok.key] = await source(.grok, shared: true, live: false).fetchSnapshot()
        #expect(unified.subscriptionName(for: .grok) == "Grok Build")
    }

    @Test func aDisabledLegacyCardStaysOffAndTheUpgradeDoesNotReenableIt() {
        defaults.set(false, forKey: "surfaceEnabled.cursorSubscription")
        preferences.subscriptionProviderOrder = [.grok, .claude, .cursor]
        preferences.migrateGrokBuildCard()
        #expect(!preferences.isSurfaceEnabled(.grokSubscription))
        #expect(preferences.subscriptionProviderOrder == [.grok, .claude])
        preferences.setSurfaceEnabled(true, for: .grokSubscription)
        preferences.migrateGrokBuildCard()
        #expect(preferences.isSurfaceEnabled(.grokSubscription))
    }

    @Test func grokBuildStableIDAdoptsTheLegacyLoginPreferences() async throws {
        let account = ProviderAccount.builtIn(for: .cursor)
        let email = "work@example.com"
        let weak = try #require(AccountIdentity.cursor(email: email))
        let strong = try #require(AccountIdentity.grokBuild(userID: "work-id", source: .cursor))
        let registry = AccountRegistry(defaults: defaults)
        let records = DemoDefaultLoginRecordStore()
        let continuity = UsageContinuityCache(defaults: defaults)
        preferences.setSurfaceEnabled(true, for: .grokSubscription)
        registry.renameAccount(account.key, to: "Saved Work")
        func launch(_ identity: AccountIdentity) -> UsageStore {
            let snapshot = DemoFixture.cursorSnapshot.withAccountEmail(email).withIdentity(.known(identity))
            let provider = DemoUsageProvider(id: .cursor, displayName: ProviderID.cursor.displayName, snapshot: snapshot)
            return UsageStore(providers: [provider], preferences: preferences, accountRegistry: registry,
                              accountStorage: DemoAccountStorage(), continuityCache: continuity,
                              defaultLoginRecords: records, now: { DemoFixture.now })
        }
        let before = launch(weak)
        await before.refreshAll()
        before.setPaceAccount(account.key, included: false)
        before.setPopoverWindowShown(false, for: account.key, windowID: "billing:Cursor Models")

        for _ in 0..<2 {
            let after = launch(strong)
            await after.refreshAll()
            #expect(after.displayAccounts(for: .grok).first?.label == "Saved Work")
            #expect(after.hiddenPopoverWindowIDs(for: account.key) == ["billing:Cursor Models"])
            #expect(!after.isPaceAccountIncluded(account.key))
            #expect(after.boundIdentityForAccountPreferences(for: account.key) == strong)
        }
    }

    private func namedHome(_ name: String) throws -> ProviderAccount {
        let path = try #require(CanonicalHomePath(trustedCanonical: "/fixture/\(name)"))
        return ProviderAccount(borrowing: BorrowedHome(path: path, source: .t3Instance(instanceID: name, displayName: name)),
                               providerID: .codex, label: name)
    }

    /// Older serialized selections lack the #79 migration flag and may have a #74 override.
    private func seedSelection(
        shown: [MenuBarMeterSelection.Item], hidden: [MenuBarMeterSelection.Item] = [],
        hadAutomaticLabels: Bool = false, hadExplicitLabels: Bool = true,
        mode: MenuBarMeterSelection.Mode = .chosen, orderOverride: [ProviderID]? = nil
    ) throws {
        let selection = MenuBarMeterSelection(mode: mode, items: shown, hidden: hidden)
        let encoder = JSONEncoder()
        var object = try #require(try JSONSerialization.jsonObject(with: encoder.encode(selection)) as? [String: Any])
        if hadAutomaticLabels { object.removeValue(forKey: "materializedAutomaticLabels") }
        if !hadExplicitLabels { object.removeValue(forKey: "explicitLabels") }
        if let orderOverride { object["providerOrderOverride"] = try JSONSerialization.jsonObject(with: encoder.encode(orderOverride)) }
        defaults.set(try JSONSerialization.data(withJSONObject: object), forKey: Preferences.menuBarMetersKey)
    }

    private func twice<Value>(accounts: [ProviderAccount]?, inspect: (UsageStore) throws -> Value) throws -> [Value] {
        func launch() -> UsageStore {
            let registry = AccountRegistry(defaults: defaults)
            let accounts = accounts ?? registry.accounts(for: .codex)
            let providers = accounts.map { account in
                DemoUsageProvider(id: account.providerID, displayName: account.providerID.displayName,
                                  snapshot: .pending(for: account.providerID), accountID: account.id)
            }
            let borrowedHomes = BorrowedHomeEnvironment(scanT3: { .unreadable }, canonicalize: { _ in .failure(.notADirectory) })
            return UsageStore(providers: providers, preferences: preferences, accounts: accounts,
                              accountRegistry: registry, accountStorage: DemoAccountStorage(),
                              borrowedHomes: borrowedHomes, now: { DemoFixture.now })
        }
        let first = try inspect(launch())
        // Codable object-key order and the order of the encoded seen-account set are
        // incidental. Compare the decoded record and all other saved values separately.
        let savedSelection = preferences.menuBarMeterSelection
        let afterFirstLaunch = savedValuesOutsideMeterSelection()
        let second = try inspect(launch())
        #expect(preferences.menuBarMeterSelection == savedSelection)
        #expect(savedValuesOutsideMeterSelection() == afterFirstLaunch)
        return [first, second]
    }

    private func savedValuesOutsideMeterSelection() -> NSDictionary {
        var values = defaults.dictionaryRepresentation()
        values.removeValue(forKey: Preferences.menuBarMetersKey)
        return NSDictionary(dictionary: values)
    }
}
