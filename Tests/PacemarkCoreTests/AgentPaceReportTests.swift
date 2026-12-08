import Foundation
import Testing
@testable import PacemarkCore

struct AgentPaceReportTests {
    private let userHome = URL(fileURLWithPath: "/fake-home", isDirectory: true)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func wireEntriesOmitAbsentFieldsAndUseWholeSecondUTC() throws {
        let observed = now.addingTimeInterval(-3600.25)
        let weekly = UsageWindow(kind: .weekly, utilization: 50,
                                 resetsAt: observed.addingTimeInterval(84 * 3600),
                                 freshness: .stale(observedAt: observed))
        let fiveHour = UsageWindow(kind: .fiveHour, utilization: 100, resetsAt: now.addingTimeInterval(3600.75))
        let snapshot = UsageSnapshot(providerID: .claude, windows: [weekly, fiveHour], planLabel: "private plan",
                                     capturedAt: now, freshness: .live)
        let entries = AgentPaceReport.entries(.init(accounts: [input(snapshot)], now: now), provider: nil)
        #expect(entries.first?.observedAt == observed)
        #expect(entries.first?.main?.pace == 1)
        #expect(entries.first?.main?.resetsInHours == 83)
        let json = try objects(entries)
        let object = try #require(json.first)
        #expect(object["observed_at"] as? String == "2027-01-15T06:59:59Z")
        #expect(object["five_hour"] as? [String: String] == ["exhausted_until": "2027-01-15T09:00:00Z"])
        #expect(Set(object.keys) == ["provider", "account", "home", "observed_at", "main", "five_hour"])
        #expect((object["main"] as? [String: Any])?["period"] as? String == "weekly")
        let encoded = String(decoding: try AgentPaceReport.encodeAccounts(entries), as: UTF8.self)
        #expect(!encoded.contains("null"))
        #expect(!encoded.contains("{}"))
        #expect(!encoded.contains("private plan"))
    }

    @Test func expiredKnownPeriodKeepsOnlyPeriodAndExpiredUnknownPeriodIsOmitted() throws {
        let known = UsageSnapshot(providerID: .codex, windows: [
            .init(kind: .weekly, utilization: 100, resetsAt: now)
        ], planLabel: nil, capturedAt: now.addingTimeInterval(-3600), freshness: .live)
        let unknown = UsageSnapshot(providerID: .grok, windows: [
            .init(kind: .unspecifiedBillingPeriod, utilization: 100, resetsAt: now)
        ], planLabel: nil, capturedAt: now.addingTimeInterval(-3600), freshness: .live)
        let accounts = [input(known), input(unknown)]
        let entries = AgentPaceReport.entries(.init(accounts: accounts, now: now), provider: nil)
        let json = try objects(entries)
        #expect(json[0]["main"] as? [String: String] == ["period": "weekly"])
        #expect(json[1]["main"] == nil)
    }

    @Test func unreadableEntriesHaveOnlyIdentityAndTypedReason() throws {
        let snapshots: [UsageSnapshot] = [
            .stale(for: .codex, reason: .providerSetup(.codexAuthAbsent)),
            .stale(for: .claude, reason: .decode("failure@example.test")),
            .pending(for: .antigravity),
            .init(providerID: .opencode, windows: [
                .init(kind: .weekly, utilization: 4, resetSchedule: .unresolved(.absent),
                      freshness: .unavailable(since: now))
            ], planLabel: nil, capturedAt: now, freshness: .live)
        ]
        let input = AgentPaceInput(accounts: snapshots.map { self.input($0) }, now: now)
        let entries = AgentPaceReport.entries(input, provider: nil)
        let json = try objects(entries)
        #expect(json.allSatisfy { Set($0.keys) == ["provider", "account", "home", "unreadable"] })
        #expect(json.compactMap { $0["unreadable"] as? String } == ["signed_out", "unavailable", "unavailable", "unavailable"])
    }

    @Test func accountLabelsAndHomesUseOnlyExplicitSafeNamesAndConfiguredPaths() throws {
        let base = userHome.appendingPathComponent("Library/Application Support/Headroom/Accounts")
        let path = try #require(CanonicalHomePath(trustedCanonical: "/fake-home/.codex-t3/pro200"))
        let attached = ProviderAccount(borrowing: .init(path: path, source: .t3Instance(instanceID: "id", displayName: "T3 Work")),
                                       providerID: .codex, label: "display label")
        let external = ProviderAccount(borrowing: .init(path: path, source: .manual),
                                       providerID: .codex, label: "folder label")
        let owned = ProviderAccount(id: AccountID("owned"), providerID: .claude, label: "Account 4")
        #expect(AgentAccountLabel.resolve(" ", for: attached, ordinal: 2) == "T3 Work")
        #expect(AgentAccountLabel.resolve("a@example.test", for: attached, ordinal: 2) == "T3 Work")
        #expect(AgentAccountLabel.resolve("Renamed", for: attached, ordinal: 2) == "Renamed")
        #expect(AgentAccountLabel.resolve("", for: external, ordinal: 2) == "Account 2")
        #expect(AgentAccountLabel.resolve("", for: owned, ordinal: 2) == "Account 4")

        let expected: [(ProviderAccount, String)] = [
            (attached, "~/.codex-t3/pro200"),
            (.builtIn(for: .codex), "~/.codex-custom"),
            (owned, "~/Library/Application Support/Headroom/Accounts/claude/owned/config"),
            (.init(id: AccountID("other"), providerID: .grok, label: ""),
             "~/Library/Application Support/Headroom/Accounts/grok/other"),
            (.init(id: AccountID("other"), providerID: .opencode, label: ""),
             "~/Library/Application Support/Headroom/Accounts/opencode/other/config/opencode"),
            (.builtIn(for: .opencode), "~/.config/opencode"),
            (.builtIn(for: .grok), "~/.grok"),
            (.builtIn(for: .cursor), "~/.grok"),
            (.builtIn(for: .copilot), "~/.copilot"),
            (.builtIn(for: .antigravity), "~/.gemini")
        ]
        for (account, path) in expected {
            let configuration = ProviderAccountConfiguration.make(
                for: account, userHome: userHome, accountsBase: base, configuredCodexHome: "/fake-home/.codex-custom")
            let home = try #require(AgentAccountHome.url(for: account, configuration: configuration, userHome: userHome))
            #expect(AgentAccountHome.displayPath(home, userHome: userHome) == path)
        }
        let cursor = ProviderAccount.builtIn(for: .cursor)
        let configuration = ProviderAccountConfiguration.make(for: cursor, userHome: userHome)
        let legacy = try #require(AgentAccountHome.url(for: cursor, configuration: configuration,
                                                      userHome: userHome, usesLegacyCursor: true))
        #expect(AgentAccountHome.displayPath(legacy, userHome: userHome) == "~/.cursor")
        let antigravity = ProviderAccount.builtIn(for: .antigravity)
        let managedHome = userHome.appendingPathComponent(".t3/userdata/providers/antigravity/instance/antigravity-acp")
        let install = T3AntigravityInstall(instanceID: "instance", displayName: "T3", executable: userHome,
                                           dataDirectory: managedHome)
        #expect(AgentAccountHome.url(for: antigravity,
                                     configuration: ProviderAccountConfiguration.make(for: antigravity, userHome: userHome),
                                     userHome: userHome, antigravityInstall: install) == managedHome)
        #expect(AgentAccountHome.displayPath(URL(fileURLWithPath: "/fake-home-other/codex"), userHome: userHome)
                == "/fake-home-other/codex")
    }

    @MainActor
    @Test func realShapeReportOmitsMergedAndRememberedRowsAndIgnoresEmailDisplay() throws {
        let home = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let fixture = try RealShapeFixture(home: home, layoutMerge: .t3)
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.useEmailAsAccountName = true
        let store = try fixture.store(preferences: preferences)
        store.setSurfaceEnabled(false, for: .grokSubscription)
        let builtIn = ProviderAccount.builtIn(for: .codex).key
        let mergedInto = try #require(store.displayProjection(for: .codex).mergeMap[builtIn])
        store.renameAccount(mergedInto, to: "label@example.test")
        store.rememberedAccountRows[.codex, default: []].append(.init(
            id: AccountID("old"), providerID: .codex, label: "Remembered", email: "remembered@example.test",
            snapshot: nil, lastReadAt: now, isHidden: false
        ))
        let hasRemembered = store.displayProjection(for: .codex).rows.contains(where: \.isRemembered)
        #expect(hasRemembered)
        #expect(store.useEmailAsAccountName)

        let source: any AgentPaceSource = store
        let input = source.agentPaceInput(now: now)
        let entries = AgentPaceReport.entries(input, provider: nil)
        let exported = String(decoding: try AgentPaceReport.encodeAccounts(entries), as: UTF8.self)
        #expect(!exported.contains("@"))
        #expect(!entries.contains { $0.account == "Remembered" || $0.home == "~/.codex" || $0.provider == "grok" })
        #expect(entries.first { $0.home == "~/.codex-t3/pro100" }?.account == RealShapeFixture.shadowLabel)
        #expect(input.trackedHomes.contains { $0.provider == .codex && $0.isBuiltIn })
        #expect(input.trackedHomes.contains { $0.provider == .grok })
    }

    @Test func duplicateLabelsKeepDistinctHomesAndPrivatePathsDoNotExposeEmail() {
        let snapshot = UsageSnapshot.pending(for: .codex)
        let accounts = [
            input(snapshot, label: "Work", home: userHome.appendingPathComponent(".codex-work")),
            input(snapshot, label: "Work", home: userHome.appendingPathComponent(".codex-other")),
            input(snapshot, label: "person@example.test", home: userHome.appendingPathComponent("person@example.test"))
        ]
        let entries = AgentPaceReport.entries(.init(accounts: accounts, now: now), provider: nil)
        #expect(entries.map(\.account) == ["Work", "Work", "default"])
        #expect(Set(entries.map(\.home)).count == 3)
        #expect(entries.last?.home.hasPrefix("private:") == true)
        #expect(entries.last?.home.contains("@") == false)
    }

    @MainActor
    @Test func oneHundredCallsLeaveRefreshRunSchedulerAndTransportUnchanged() async {
        let transport = CountingGrokSource(.cliNotFound)
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setSurfaceEnabled(true, for: .grokSubscription)
        let store = UsageStore(providers: [GrokProvider(source: transport)],
                               preferences: preferences,
                               accountStorage: DemoAccountStorage(), now: { now })
        let key = ProviderAccount.builtIn(for: .grok).key
        store.snapshots[key] = .init(providerID: .grok, windows: [
            .init(kind: .weekly, utilization: 5, resetsAt: now.addingTimeInterval(86_400))
        ], planLabel: nil, capturedAt: now, freshness: .live)
        let run = store.userRefreshRun
        let cadence = store.pollCadence(for: .grok)
        let snapshots = store.snapshots
        let probeCount = transport.fetchCount
        let source: any AgentPaceSource = store
        for _ in 0..<100 {
            let entries = AgentPaceReport.entries(source.agentPaceInput(now: now), provider: .grok)
            #expect(entries.first?.main?.usedPercent == 5)
        }
        await store.scheduler.waitUntilLanesIdle()
        #expect(store.userRefreshRun == run)
        #expect(store.pollCadence(for: .grok) == cadence)
        #expect(store.snapshots == snapshots)
        #expect(transport.fetchCount == probeCount)
    }

    @Test func toolSchemasAreObjectsAndProviderFilterHasTypedErrors() throws {
        #expect(try AgentPaceTool.provider(fromArguments: Data("{}".utf8)) == nil)
        #expect(try AgentPaceTool.provider(fromArguments: Data(#"{"provider":"grok"}"#.utf8)) == .grok)
        #expect(throws: AgentPaceToolError.unknownProvider) {
            try AgentPaceTool.provider(fromArguments: Data(#"{"provider":"cursor"}"#.utf8))
        }
        #expect(throws: AgentPaceToolError.invalidArguments) {
            try AgentPaceTool.provider(fromArguments: Data(#"{"provider":null}"#.utf8))
        }
        for schema in [AgentPaceTool.inputSchemaJSON, AgentPaceTool.outputSchemaJSON] {
            let object = try #require(JSONSerialization.jsonObject(with: schema) as? [String: Any])
            #expect(object["type"] as? String == "object")
        }
        #expect(String(decoding: try AgentPaceReport.encodeAccounts([]), as: UTF8.self) == #"{"accounts":[]}"#)
    }

    private func input(_ snapshot: UsageSnapshot, label: String = "", home: URL? = nil) -> AgentPaceAccountInput {
        .init(account: .builtIn(for: snapshot.providerID), userLabel: label, ordinal: 2,
              homeURL: home ?? userHome.appendingPathComponent(".fixture"), userHome: userHome, snapshot: snapshot)
    }

    private func objects(_ entries: [AgentPaceEntry]) throws -> [[String: Any]] {
        let data = try AgentPaceReport.encodeAccounts(entries)
        let report = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(report["accounts"] as? [[String: Any]])
    }
}
