import Foundation
import Testing
@testable import PacemarkCore

/// Fake homes and fake T3 settings only. Never the user's real configs.
struct AgentT3InstancesTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private struct Fixture {
        let root: URL
        var settings: URL { root.appendingPathComponent(".t3/userdata/settings.json") }
        func directory(_ path: String) throws -> URL {
            let url = root.appendingPathComponent(path, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        func writeSettings(_ instances: [String: [String: Any]]) throws {
            try FileManager.default.createDirectory(
                at: settings.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try JSONSerialization.data(withJSONObject: ["providerInstances": instances]).write(to: settings)
        }
        var installation: T3Installation {
            T3Installation(userHome: root, accountsBase: root.appendingPathComponent("Pacemark/Accounts"))
        }
        func index() -> T3InstanceIndex? { installation.instanceIndex() }
    }

    private func fixture() throws -> Fixture { Fixture(root: try fixtureDirectory()) }

    @MainActor
    @Test func claudeHomesRouteUsageAndRememberRemoval() async throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        _ = try f.directory(".claude")
        let extra = try f.directory(".claude-extra")
        try f.writeSettings([
            "main": ["driver": "claudeAgent"],
            "second": ["driver": "claudeAgent", "displayName": "Studio", "config": ["homePath": extra.path]]
        ])
        let defaults = DemoMemoryDefaults()
        let registry = AccountRegistry(defaults: defaults)
        let environment = BorrowedHomeEnvironment.live(t3: f.installation)
        let factory: @MainActor (ProviderAccount) -> any UsageProvider = { row in
            DemoUsageProvider(id: row.providerID, displayName: "Claude", snapshot: .pending(for: row.providerID),
                              accountID: row.id)
        }
        let store = UsageStore(providers: [factory(.builtIn(for: .claude))], preferences: Preferences(defaults: defaults),
                               accountRegistry: registry, accountStorage: DemoAccountStorage(), borrowedHomes: environment,
                               providerFactory: factory, continuityCache: UsageContinuityCache(defaults: defaults))
        store.rescanBorrowedHomes()
        let accounts = store.accounts(for: .claude)
        #expect(accounts.count == 2)
        let row = try #require(accounts.first { !$0.isBuiltIn })
        #expect(row.label == "Studio")
        #expect(SetupCapableAccount(row) == nil)
        #expect(PacemarkOwnedHome(row) == nil)
        let config = ProviderAccountConfiguration.make(for: row, userHome: f.root)
        #expect(config.claudeConfigDirectory?.path == BorrowedHomePaths.referencePath(extra))
        #expect(config.codexHome == nil)
        let input = store.agentPaceInput(now: now)
        #expect(input.trackedHomes.count == 1)
        let entries = AgentPaceReport.entries(input, provider: .claude)
        #expect(entries.first { $0.home == "~/.claude-extra" }?.t3Instances == ["second"])
        #expect(entries.first { $0.home == "~/.claude" }?.t3Instances == ["main"])
        #expect(await store.removeAccount(row.key) == .removed)
        let relaunched = AccountRegistry(defaults: defaults)
        relaunched.recordT3ClaudeScan(environment.scanClaude())
        #expect(relaunched.accounts(for: .claude) == [.builtIn(for: .claude)])
        #expect(relaunched.hiddenBorrowedAccounts(for: .claude) == [row])
        #expect(relaunched.restoreBorrowedAccount(row.key))
        #expect(relaunched.accounts(for: .claude) == accounts)
        #expect(try FileManager.default.contentsOfDirectory(atPath: extra.path).isEmpty)
    }

    @Test func claudeAliasesUseOneSafeDirectoryAndOnlyEnabledInstanceIDs() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        _ = try f.directory(".claude")
        let extra = try f.directory("extra")
        let owned = try f.directory("Pacemark/Accounts/owned")
        try FileManager.default.createSymbolicLink(at: f.root.appendingPathComponent("alias"), withDestinationURL: extra)
        try f.writeSettings([
            "default": ["driver": "claudeAgent", "config": ["homePath": "~/.claude"]],
            "owned": ["driver": "claudeAgent", "config": ["homePath": owned.path]],
            "relative": ["driver": "claudeAgent", "config": ["homePath": "extra"]],
            "first": ["driver": "claudeAgent", "config": ["homePath": "~/alias"]],
            "second": ["driver": "claudeAgent", "config": ["homePath": extra.path]],
            "disabled": ["driver": "claudeAgent", "enabled": false, "config": ["homePath": extra.path]]
        ])
        let registry = AccountRegistry(defaults: DemoMemoryDefaults())
        registry.recordT3ClaudeScan(f.installation.scanClaudeHomes())
        let rows = registry.accounts(for: .claude).filter { !$0.isBuiltIn }
        #expect(rows.count == 1)
        #expect(rows.first?.borrowedHome?.path == BorrowedHomePaths.existingDirectory(extra))
        #expect(f.index()?.instanceIDs(provider: .claude, home: extra) == ["first", "second"])
    }

    @Test func borrowedClaudeJoinsOnlyVerifiedReadableExtras() throws {
        let identity = try #require(AccountIdentity.claude(accountUUID: "35A235D1-A1B7-4A5F-B607-F02FC9490F6A",
                                                           organizationUUID: nil))
        func row(_ id: AccountID, _ freshness: Freshness) -> DisplayMergeInput {
            .init(key: .init(providerID: .claude, accountID: id), isBuiltIn: id == .primary,
                  identity: identity, freshness: freshness, isInSetup: false)
        }
        let owned = row(AccountID("owned"), .live)
        let borrowed = row(AccountID("borrowed"), .live)
        let main = row(.primary, .live)
        #expect(DisplayMergePlanner.mergeMap([main, borrowed, owned], borrowedClaude: [borrowed.key])
                == [main.key: owned.key, borrowed.key: owned.key])
        #expect(DisplayMergePlanner.mergeMap([borrowed, row(owned.key.accountID, .pending)],
                                             borrowedClaude: [borrowed.key]).isEmpty)
    }

    @Test func codexShadowHomeMatchesThroughAnAlias() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let pro = try f.directory(".codex-t3/pro200")
        let alias = f.root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: pro)
        try f.writeSettings([
            "codex_pro200": ["driver": "codex", "displayName": "Pro 200 (me@example.test)", "enabled": true,
                             "config": ["shadowHomePath": "~/alias", "homePath": "~/.codex", "binaryPath": "/x/codex"]],
            "codex_pro100": ["driver": "codex", "enabled": true,
                             "config": ["shadowHomePath": f.root.appendingPathComponent(".codex-t3/pro100").path]],
        ])
        let index = try #require(f.index())
        #expect(index.instanceIDs(provider: .codex, home: pro) == ["codex_pro200"])
        // A home that does not exist yet still matches by path.
        #expect(index.instanceIDs(provider: .codex, home: f.root.appendingPathComponent(".codex-t3/pro100"))
                == ["codex_pro100"])
        #expect(index.instanceIDs(provider: .codex, home: f.root.appendingPathComponent(".codex-t3/other")).isEmpty)
        // Matching is by home, never by provider.
        #expect(index.instanceIDs(provider: .claude, home: pro).isEmpty)
    }

    @Test func instanceWithoutHomeConfigUsesTheDefaultCodexHome() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.writeSettings([
            "codex": ["driver": "codex", "enabled": true, "config": [String: String]()],
            "bare": ["driver": "codex"],
        ])
        let defaultHome = try f.directory(".codex")
        let index = try #require(f.index())
        #expect(index.instanceIDs(provider: .codex, home: defaultHome) == ["bare", "codex"])

        let configured = try f.directory("configured-codex")
        let custom = try #require(f.installation.instanceIndex(codexDefaultHome: configured))
        #expect(custom.instanceIDs(provider: .codex, home: configured) == ["bare", "codex"])
        #expect(custom.instanceIDs(provider: .codex, home: defaultHome).isEmpty)
    }

    @Test func instancesSharingOneLoginAreListedSorted() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let shared = try f.directory(".codex-t3/shared")
        try f.writeSettings([
            "zeta": ["driver": "codex", "config": ["shadowHomePath": shared.path]],
            "alpha": ["driver": "codex", "config": ["shadowHomePath": "~/.codex-t3/shared/"]],
            "mid": ["driver": "codex", "config": ["homePath": shared.path]],
        ])
        let index = try #require(f.index())
        #expect(index.instanceIDs(provider: .codex, home: shared) == ["alpha", "mid", "zeta"])
    }

    @Test func disabledInstancesAreExcluded() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let shared = try f.directory(".codex-t3/shared")
        try f.writeSettings([
            "on": ["driver": "codex", "enabled": true, "config": ["shadowHomePath": shared.path]],
            "off": ["driver": "codex", "enabled": false, "config": ["shadowHomePath": shared.path]],
            "claudeOff": ["driver": "claudeAgent", "enabled": false],
            "opencodeOff": ["driver": "opencode", "enabled": false],
            "grokOff": ["driver": "cursor", "enabled": false],
        ])
        let index = try #require(f.index())
        #expect(index.instanceIDs(provider: .codex, home: shared) == ["on"])
        #expect(index.instanceIDs(provider: .claude, home: f.root.appendingPathComponent(".claude")).isEmpty)
        #expect(index.instanceIDs(provider: .opencode, home: f.root.appendingPathComponent(".config/opencode")).isEmpty)
        #expect(index.instanceIDs(provider: .grok, home: f.root.appendingPathComponent(".grok")).isEmpty)
    }

    @Test func claudeUsesTheDefaultHomeUnlessItNamesAnother() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let custom = try f.directory("claude-work")
        try f.writeSettings([
            "claudeAgent": ["driver": "claudeAgent", "config": [String: String]()],
            "explicit": ["driver": "claudeAgent", "config": ["homePath": "~/.claude"]],
            "work": ["driver": "claudeAgent", "config": ["homePath": custom.path]],
            "relative": ["driver": "claudeAgent", "config": ["homePath": "somewhere/else"]],
        ])
        let index = try #require(f.index())
        #expect(index.instanceIDs(provider: .claude, home: f.root.appendingPathComponent(".claude"))
                == ["claudeAgent", "explicit"])
        #expect(index.instanceIDs(provider: .claude, home: custom) == ["work"])
    }

    @Test func grokAndOpenCodeMatchTheirDefaultLoginsOnly() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.writeSettings([
            "grok": ["driver": "cursor", "enabled": true],
            "opencode": ["driver": "opencode", "enabled": true],
            "remote": ["driver": "opencode", "enabled": true, "config": ["serverUrl": "https://oc.example.test"]],
            "kiro": ["driver": "kiro", "enabled": true],
        ])
        let index = try #require(f.index())
        // The Agent CLI default home counts too, because Pacemark merges both CLIs into one card.
        for name in [".grok", ".cursor"] {
            #expect(index.instanceIDs(provider: .grok, home: f.root.appendingPathComponent(name)) == ["grok"])
            #expect(index.instanceIDs(provider: .cursor, home: f.root.appendingPathComponent(name)) == ["grok"])
        }
        #expect(index.instanceIDs(provider: .grok, home: f.root.appendingPathComponent("Pacemark/Accounts/x")).isEmpty)
        #expect(index.instanceIDs(provider: .opencode, home: f.root.appendingPathComponent(".config/opencode"))
                == ["opencode"])
        #expect(index.instanceIDs(provider: .opencode, home: f.root.appendingPathComponent("elsewhere/opencode")).isEmpty)
    }

    @Test func instanceIDsContainingAnAtSignAreNeverExported() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.writeSettings([
            "me@example.test": ["driver": "claudeAgent"],
            "safe": ["driver": "claudeAgent"],
        ])
        let index = try #require(f.index())
        #expect(index.instanceIDs(provider: .claude, home: f.root.appendingPathComponent(".claude")) == ["safe"])
    }

    @Test func antigravityBothPoolEntriesCarryTheInstanceIDs() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.writeSettings([
            "antigravity": ["driver": "antigravity", "enabled": true],
            "other": ["driver": "antigravity", "enabled": true],
        ])
        let data = T3Installation.antigravityDataDirectory(
            userHome: f.root, instanceHash: T3Installation.instanceHash("antigravity")
        )
        let snapshot = UsageSnapshot(providerID: .antigravity, windows: [
            .init(kind: AntigravityProvider.windowKind(.gemini, .weekly), utilization: 40,
                  resetsAt: now.addingTimeInterval(3 * 86_400)),
            .init(kind: AntigravityProvider.windowKind(.claudeAndGPT, .weekly), utilization: 10,
                  resetsAt: now.addingTimeInterval(3 * 86_400)),
        ], planLabel: nil, capturedAt: now, freshness: .live)
        let entries = AgentPaceReport.entries(report([account(snapshot, home: data, in: f)], f), provider: nil)
        #expect(entries.compactMap(\.pool) == [.gemini, .claudeGPT])
        #expect(entries.map(\.t3Instances) == [["antigravity"], ["antigravity"]])

        let system = f.root.appendingPathComponent(".gemini")
        let systemEntries = AgentPaceReport.entries(report([account(snapshot, home: system, in: f)], f), provider: nil)
        #expect(systemEntries.allSatisfy { $0.t3Instances == nil })
    }

    @Test func fieldIsOmittedWhenT3IsMissingOrItsSettingsAreUnreadable() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let home = try f.directory(".codex")
        let snapshot = codexSnapshot()
        #expect(f.index() == nil)
        let missing = AgentPaceReport.entries(report([account(snapshot, home: home, in: f)], f), provider: nil)
        #expect(missing.map(\.t3Instances) == [nil])

        try FileManager.default.createDirectory(
            at: f.settings.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        for garbage in ["{", "[]", #"{"providerInstances":"no"}"#] {
            try Data(garbage.utf8).write(to: f.settings)
            #expect(f.index() == nil)
            let entries = AgentPaceReport.entries(report([account(snapshot, home: home, in: f)], f), provider: nil)
            #expect(entries.map(\.t3Instances) == [nil])
        }

        // Settings that are readable but name nothing for this home also omit the field.
        try f.writeSettings([:])
        let empty = AgentPaceReport.entries(report([account(snapshot, home: home, in: f)], f), provider: nil)
        #expect(empty.map(\.t3Instances) == [nil])
    }

    @Test func unreadableEntriesStillCarryTheirInstances() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let pro = try f.directory(".codex-t3/pro200")
        let other = try f.directory(".codex-t3/other")
        try f.writeSettings(["codex_pro200": ["driver": "codex", "config": ["shadowHomePath": pro.path]]])
        let signedOut = account(.stale(for: .codex, reason: .providerSetup(.codexAuthAbsent)), home: pro, in: f)
        let unrelated = account(.stale(for: .codex, reason: .providerSetup(.codexAuthAbsent)), home: other, in: f)
        let entries = AgentPaceReport.entries(report([signedOut, unrelated], f), provider: nil)
        #expect(entries.map(\.unreadable) == [.signedOut, .signedOut])
        #expect(entries.map(\.t3Instances) == [["codex_pro200"], nil])
    }

    @Test func accountsWithoutAResolvedHomeNeverMatch() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.writeSettings(["claudeAgent": ["driver": "claudeAgent"]])
        let claude = UsageSnapshot.pending(for: .claude)
        let homeless = AgentPaceAccountInput(
            account: .builtIn(for: .claude), userLabel: "", ordinal: 2, homeURL: nil, userHome: f.root, snapshot: claude
        )
        let entries = AgentPaceReport.entries(report([homeless], f), provider: nil)
        #expect(entries.map(\.home) == ["unavailable"])
        #expect(entries.map(\.t3Instances) == [nil])
    }

    @Test func wireFormatOmitsAnEmptyListAndNeverCarriesNamesOrEmails() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let pro = try f.directory(".codex-t3/pro200")
        let plain = try f.directory(".codex-t3/plain")
        try f.writeSettings([
            "codex_pro200": ["driver": "codex", "displayName": "Pro 200 me@example.test", "enabled": true,
                             "config": ["shadowHomePath": pro.path, "binaryPath": "/Users/secret/bin/codex"]],
        ])
        let entries = AgentPaceReport.entries(
            report([account(codexSnapshot(), home: pro, in: f), account(codexSnapshot(), home: plain, in: f)], f),
            provider: nil
        )
        let json = try AgentPaceReport.encodeAccounts(entries)
        let text = String(decoding: json, as: UTF8.self)
        let accounts = try #require(
            (try JSONSerialization.jsonObject(with: json) as? [String: Any])?["accounts"] as? [[String: Any]]
        )
        #expect(accounts[0]["t3_instances"] as? [String] == ["codex_pro200"])
        #expect(accounts[1]["t3_instances"] == nil)
        #expect(Set(accounts[0].keys).subtracting(["provider", "account", "home", "observed_at", "main", "five_hour"])
                == ["t3_instances"])
        for forbidden in ["Pro 200", "me@example.test", "binaryPath", "secret", "enabled", "null", "[]"] {
            #expect(!text.contains(forbidden), "\(forbidden)")
        }

        // An empty list can't reach the wire even if a caller passes one.
        let direct = AgentPaceEntry(provider: "codex", account: "x", home: "~/x", observedAt: nil, main: nil,
                                    fiveHour: nil, fable: nil, pool: nil, unreadable: nil, t3Instances: [])
        #expect(direct.t3Instances == nil)
        let encoded = String(decoding: try AgentPaceReport.encodeAccounts([direct]), as: UTF8.self)
        #expect(!encoded.contains("t3_instances"))
    }

    @Test func toolContractDescribesTheFieldAndTheSchemaAcceptsIt() throws {
        #expect(AgentPaceTool.description.contains("T3_instances"))
        let schema = try #require(JSONSerialization.jsonObject(with: AgentPaceTool.outputSchemaJSON) as? [String: Any])
        let accounts = try #require((schema["properties"] as? [String: Any])?["accounts"] as? [String: Any])
        let item = try #require(accounts["items"] as? [String: Any])
        let properties = try #require(item["properties"] as? [String: Any])
        let field = try #require(properties["t3_instances"] as? [String: Any])
        #expect(field["type"] as? String == "array")
        #expect(field["minItems"] as? Int == 1)
        #expect((item["required"] as? [String])?.contains("t3_instances") == false)
    }

    @Test func settingsAreOnlyReadWhenAReportHasAccounts() {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.withLock { value += 1 } }
            var count: Int { lock.withLock { value } }
        }
        let counter = Counter()
        let read: @Sendable () -> T3InstanceIndex? = { counter.increment(); return nil }
        _ = AgentPaceReport.entries(.init(accounts: [], now: now, readT3Instances: read), provider: nil)
        #expect(counter.count == 0)
        let one = AgentPaceAccountInput(
            account: .builtIn(for: .codex), userLabel: "", ordinal: 2,
            homeURL: URL(fileURLWithPath: "/fake/.codex"), userHome: URL(fileURLWithPath: "/fake"),
            snapshot: codexSnapshot()
        )
        _ = AgentPaceReport.entries(.init(accounts: [one, one], now: now, readT3Instances: read), provider: nil)
        #expect(counter.count == 1)
    }

    @MainActor
    @Test func storeInputCarriesT3InstancesForALiveInstallOnly() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.writeSettings(["fixture": ["driver": "antigravity", "enabled": true]])
        let hash = T3Installation.instanceHash("fixture")
        let reading = UsageSnapshot(providerID: .antigravity, windows: [
            .init(kind: AntigravityProvider.windowKind(.gemini, .weekly), utilization: 25,
                  resetsAt: now.addingTimeInterval(86_400))
        ], planLabel: nil, capturedAt: now, freshness: .live, antigravitySource: .t3Instance(hash))
        let installation = f.installation
        func entries(_ borrowed: BorrowedHomeEnvironment?) throws -> [AgentPaceEntry] {
            let preferences = Preferences(defaults: DemoMemoryDefaults())
            preferences.setSurfaceEnabled(true, for: .antigravitySubscription)
            let provider = StubProvider(id: .antigravity, displayName: "Antigravity", snapshot: reading)
            let store = UsageStore(providers: [provider], preferences: preferences, accountStorage: DemoAccountStorage(),
                                   borrowedHomes: borrowed, continuityCache: UsageContinuityCache(defaults: DemoMemoryDefaults()),
                                   now: { now })
            let key = ProviderAccount.builtIn(for: .antigravity).key
            #expect(store.schedulerMerge(key: key, result: .init(snapshot: reading), attachmentGeneration: 0))
            return AgentPaceReport.entries(store.agentPaceInput(now: now), provider: .antigravity)
        }
        let live = BorrowedHomeEnvironment(
            scanT3: { .unreadable }, canonicalize: { _ in .failure(.unsupportedProvider) }, userHome: f.root,
            readT3Instances: { installation.instanceIndex() }
        )
        // Both pool entries of the account carry the IDs.
        #expect(try entries(live).map(\.t3Instances) == [["fixture"], ["fixture"]])
        let inert = BorrowedHomeEnvironment(
            scanT3: { .unreadable }, canonicalize: { _ in .failure(.unsupportedProvider) }, userHome: f.root
        )
        #expect(try entries(inert).map(\.t3Instances) == [nil, nil])
        #expect(try entries(nil).map(\.t3Instances) == [nil, nil])
        #expect(BorrowedHomeEnvironment.inert.readT3Instances() == nil)
        #expect(BorrowedHomeEnvironment.live(t3: installation).readT3Instances() == installation.instanceIndex())
    }

    private func codexSnapshot() -> UsageSnapshot {
        UsageSnapshot(providerID: .codex, windows: [
            .init(kind: .weekly, utilization: 30, resetsAt: now.addingTimeInterval(4 * 86_400))
        ], planLabel: nil, capturedAt: now, freshness: .live)
    }

    private func account(_ snapshot: UsageSnapshot, home: URL, in f: Fixture) -> AgentPaceAccountInput {
        .init(account: .builtIn(for: snapshot.providerID), userLabel: "", ordinal: 2, homeURL: home,
              userHome: f.root, snapshot: snapshot)
    }

    private func report(_ accounts: [AgentPaceAccountInput], _ f: Fixture) -> AgentPaceInput {
        let installation = f.installation
        return .init(accounts: accounts, now: now, readT3Instances: { installation.instanceIndex() })
    }
}
