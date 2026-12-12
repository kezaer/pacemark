import Foundation
import Testing
@testable import PacemarkCore

struct GrokProviderTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func provider(_ result: GrokUsageSourceResult) -> GrokProvider {
        // No account status probe, so these tests run only against the injected payload.
        GrokProvider(source: MockGrokSource(result: result), now: { now })
    }

    private func fixture() throws -> Data {
        let url = try #require(Bundle.module.url(forResource: "grok-billing", withExtension: "json"))
        return try Data(contentsOf: url)
    }

    @Test func liveCaptureFixtureDecodesWeeklyZeroUsage() async throws {
        let snapshot = await provider(.payload(try fixture(), transport: .stdio)).fetchSnapshot()
        #expect(snapshot.freshness == .live)
        #expect(snapshot.providerID == .grok)
        #expect(snapshot.planLabel == nil)
        #expect(snapshot.windows.count == 1)
        let window = try #require(snapshot.windows.first)
        #expect(window.utilization == 0)
        #expect(window.percentRemaining == 100)
        #expect(window.resetSchedule == .scheduled(
            DateParsing.iso8601("2026-08-04T10:27:26.251601+00:00")!
        ))
        #expect(window.kind == .billingPeriod(label: "Weekly", duration: 7 * 24 * 60 * 60))
    }

    /// Fix round 2 (N1b, P2): resolution per payload branch. An omitted percentage with a period
    /// is the protobuf default 0, which proves nothing: whole percent, not fractional.
    @Test func resolutionFollowsThePayloadBranch() async throws {
        let omitted = await provider(.payload(try fixture(), transport: .stdio)).fetchSnapshot()
        #expect(omitted.windows.first?.utilizationQuantumTenths == UtilizationQuantum.wholePercent)
        let ratio = await provider(.payload(Data("""
        {"config":{"monthlyLimit":{"val":"2000"},"used":{"val":500},"billingPeriodStart":"2026-07-01T00:00:00Z","billingPeriodEnd":"2026-08-01T00:00:00Z"}}
        """.utf8), transport: .stdio)).fetchSnapshot()
        #expect(ratio.windows.first?.utilizationQuantumTenths == UtilizationQuantum.fractional)
        let percent = await provider(.payload(Data("""
        {"config":{"creditUsagePercent":42.5,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_MONTHLY","start":"2026-07-01T00:00:00Z","end":"2026-08-01T00:00:00Z"}}}
        """.utf8), transport: .stdio)).fetchSnapshot()
        #expect(percent.windows.first?.utilizationQuantumTenths == UtilizationQuantum.fractional)
    }

    @Test func preferredPercentageAndTierWin() async {
        let body = Data("""
        {"config":{"creditUsagePercent":42.5,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_MONTHLY","start":"2026-07-01T00:00:00Z","end":"2026-08-01T00:00:00Z"},"monthlyLimit":{"val":10000},"used":{"val":9000}},"subscriptionTier":"SuperGrok"}
        """.utf8)
        let snapshot = await provider(.payload(body, transport: .stdio)).fetchSnapshot()
        #expect(snapshot.freshness == .live)
        #expect(snapshot.planLabel == "SuperGrok")
        #expect(snapshot.windows.first?.utilization == 42.5)
        #expect(snapshot.windows.first?.kind == .billingPeriod(label: "Monthly", duration: 31 * 24 * 60 * 60))
    }

    @Test func deprecatedCentFieldsRetainUsageAndDurationWithoutInferringCadence() async throws {
        let body = Data("""
        {"config":{"monthlyLimit":{"val":"2000"},"used":{"val":500},"billingPeriodStart":"2026-07-01T00:00:00Z","billingPeriodEnd":"2026-08-01T00:00:00Z"}}
        """.utf8)
        let snapshot = await provider(.payload(body, transport: .stdio)).fetchSnapshot()
        #expect(snapshot.freshness == .live)
        let window = try #require(snapshot.windows.first)
        #expect(window.utilization == 25)
        #expect(window.kind == .other("Billing period"))
        #expect(window.declaredDuration == TimeInterval(31 * 24 * 60 * 60))
        #expect(window.resetSchedule.deadline == DateParsing.iso8601("2026-08-01T00:00:00Z"))
    }

    @Test(arguments: [
        #""currentPeriod": null,"#,
        #""currentPeriod": {"type":null},"#,
        #""currentPeriod": {"type":"USAGE_PERIOD_TYPE_UNSPECIFIED"},"#,
    ])
    func acpDoesNotInferWeeklyCadenceFromTheResetBounds(periodField: String) async throws {
        let body = Data("""
        {"config":{\(periodField)"creditUsagePercent":25.5,"billingPeriodStart":"2026-12-15T17:52:19Z","billingPeriodEnd":"2026-12-22T17:52:19Z"}}
        """.utf8)
        let snapshot = await provider(.payload(body, transport: .stdio)).fetchSnapshot()
        let window = try #require(snapshot.windows.first)
        #expect(window.kind == .other("Billing period"))
        #expect(window.declaredDuration == TimeInterval(7 * 24 * 60 * 60))
        #expect(window.resetSchedule.deadline == DateParsing.iso8601("2026-12-22T17:52:19Z"))
    }

    @Test(arguments: ["", #""period":null,"#])
    func cliUsageWithoutCadenceRetainsPlanUsageAndExactReset(periodField: String) async throws {
        let body = Data("""
        {"status":"ok","plan":"Free",\(periodField)"usedPercent":25.5,"resetsAt":"2026-12-22T17:52:19Z","partialFailure":null,"payAsYouGo":{}}
        """.utf8)
        let snapshot = await provider(.payload(body, transport: .cli)).fetchSnapshot()
        let window = try #require(snapshot.windows.first)
        #expect(snapshot.planLabel == "Free")
        #expect(window.utilization == 25.5)
        #expect(window.kind == .other("Billing period"))
        #expect(MenuBarPace.duration(for: window) == nil)
        let reset = try #require(DateParsing.iso8601("2026-12-22T17:52:19Z"))
        #expect(window.resetSchedule == .scheduled(reset))
        let now = reset.addingTimeInterval(-16 * 86_400)
        let recipe = LedgerRowRecipe(snapshot: snapshot, percentageMode: .remaining, now: now)
        #expect(recipe.primary?.column == nil)
        #expect(recipe.primary?.reset.text == "16d")
        #expect(recipe.primary?.reset.spoken == "resets in 16 days")
        let display = ResetPresentation(window: window, now: now, timeZone: TimeZone(secondsFromGMT: 0)!,
                                        locale: Locale(identifier: "en_GB"))
        #expect(display.minutesRemaining == 16 * 24 * 60)
        #expect(display.help?.contains("22 Dec at 17:52") == true)
    }

    @Test func accountStatusStillAcceptsLegacyTopLevelEmail() throws {
        let status = try JSONDecoder().decode(GrokCLIAuthStatusDTO.self, from: Data("""
        {"status":"authenticated","isAuthenticated":true,"email":"legacy@example.com"}
        """.utf8))
        #expect(status.email == "legacy@example.com")
    }

    @Test func exhaustedPoolIsLiveZeroRemaining() async {
        let body = Data("""
        {"config":{"creditUsagePercent":100,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","start":"2026-07-01T00:00:00Z","end":"2026-07-08T00:00:00Z"}}}
        """.utf8)
        let snapshot = await provider(.payload(body, transport: .stdio)).fetchSnapshot()
        #expect(snapshot.freshness == .live)
        #expect(snapshot.windows.first?.percentRemaining == 0)
    }

    @Test func missingRealPeriodEndFailsSafe() async {
        let body = Data("""
        {"config":{"creditUsagePercent":10,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","start":"2026-07-01T00:00:00Z"}}}
        """.utf8)
        let snapshot = await provider(.payload(body, transport: .stdio)).fetchSnapshot()
        guard case .stale(let reason) = snapshot.freshness else {
            Issue.record("expected stale snapshot")
            return
        }
        #expect(reason == .decode("Couldn’t read the Grok Build CLI usage response"))
    }

    @Test func wrappedACPResultDecodes() async {
        let body = Data("""
        {"result":{"config":{"creditUsagePercent":12,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","start":"2026-07-01T00:00:00Z","end":"2026-07-08T00:00:00Z"}}}}
        """.utf8)
        let snapshot = await provider(.payload(body, transport: .stdio)).fetchSnapshot()
        #expect(snapshot.freshness == .live)
        #expect(snapshot.windows.first?.utilization == 12)
    }

    @Test func setupFailuresAreTypedAndRedacted() async {
        let cases: [(GrokUsageSourceResult, ProviderSetupOutcome)] = [
            (.cliNotFound, .grokCLIMissing),
            (.methodUnavailable, .grokUpdateRequired),
            (.failure(.providerSetup(.grokTransientCapture)), .grokTransientCapture),
        ]
        for (result, expected) in cases {
            let snapshot = await provider(result).fetchSnapshot()
            guard case .stale(let reason) = snapshot.freshness else {
                Issue.record("expected stale snapshot")
                continue
            }
            #expect(reason.providerSetupOutcome == expected)
        }
    }

    @Test func fallbackRunsOnlyForMissingACPMethod() async {
        let primary = CountingGrokSource(.methodUnavailable)
        let fallback = CountingGrokSource(.payload(Data("{}".utf8), transport: .stdio))
        let source = GrokFallbackUsageSource(primary: primary, fallback: fallback)
        #expect(await source.fetchUsage() == .payload(Data("{}".utf8), transport: .stdio))
        #expect(primary.fetchCount == 1)
        #expect(fallback.fetchCount == 1)

        let failingPrimary = CountingGrokSource(.failure(.transient("Network unavailable")))
        let unusedFallback = CountingGrokSource(.payload(Data("{}".utf8), transport: .stdio))
        let noFallback = GrokFallbackUsageSource(primary: failingPrimary, fallback: unusedFallback)
        #expect(await noFallback.fetchUsage() == .failure(.transient("Network unavailable")))
        #expect(unusedFallback.fetchCount == 0)
    }

    @MainActor
    @Test func unifiedCLIRefreshesAfterHandoffAndOnManualRefresh() async throws {
        let fixture = try ScriptedGrok()
        defer { fixture.remove() }
        let account = ProviderAccount.builtIn(for: .grok)
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setSurfaceEnabled(true, for: .grokSubscription)
        let store = UsageStore(providers: [GrokProvider(source: fixture.source, accountStatus: fixture.status, now: { now })],
                               preferences: preferences)
        var finalRefresh: Task<Void, Never>?
        let coordinator = SetupSessionCoordinator(
            prepare: { _, _, _, _ in .failure(.stagingFailed) },
            open: { _ in .failure(.terminalRejected) },
            accountExists: { $0 == account.key },
            requestRefresh: { key in
                finalRefresh = Task { await store.refreshAccount(key, origin: .setupCheck) }
            },
            handoffBoundary: { store.invalidateUsageForHandoffBoundary($0) }
        )
        store.attachSetupCoordinator(coordinator)
        defer { store.attachSetupCoordinator(nil) }

        await store.refreshAccount(account.key, origin: .fullRefresh)
        #expect(store.snapshot(for: account.key).freshness == .stale(.providerSetup(.grokAuthAbsent)))
        coordinator.restoreActiveHandoff(account.key)
        try fixture.setUsage(to: 34.5)
        coordinator.handoffDidEnd(account.key, completion: .succeeded)
        let refresh = try #require(finalRefresh)
        await refresh.value

        let snapshot = store.snapshot(for: account.key)
        #expect(coordinator.state(for: account.key) == .connected)
        #expect(snapshot.freshness == .live)
        #expect(snapshot.windows.first?.utilization == 34.5)
        #expect(snapshot.windows.first?.kind == .other("Billing period"))
        #expect(snapshot.windows.first?.resetSchedule == .scheduled(DateParsing.iso8601("2027-01-20T00:00:00Z")!))

        try fixture.setUsage(to: 41)
        await store.refreshAccount(account.key, origin: .fullRefresh)
        #expect(store.snapshot(for: account.key).windows.first?.utilization == 41)
    }

    // P14
    @Test func unifiedUsageFailureWhileAuthenticatedDoesNotRequestSignIn() async throws {
        let fixture = try ScriptedGrok()
        defer { fixture.remove() }
        try fixture.setUsage(to: nil)
        let snapshot = await GrokProvider(source: fixture.source, accountStatus: fixture.status).fetchSnapshot()
        #expect(snapshot.freshness == .stale(.providerSetup(.grokTransientCapture)))
        #expect(!snapshot.accountHealth.needsSignIn)
        try fixture.setUsage(to: 42)
        let recovered = await GrokProvider(source: fixture.source, accountStatus: fixture.status).fetchSnapshot()
        #expect(recovered.windows.first?.utilization == 42)
        #expect(recovered.accountEmail == "fixture@example.com")
    }

    // P14
    @Test func slowUsageReportGetsItsOwnLimit() async throws {
        // Grok Build 2.0.5 takes 5–10 s to answer `usage --json`; the quick checks
        // keep the short limit, the usage read waits longer. The quick limit leaves
        // room for the scripted ACP and help steps under a loaded parallel run.
        let fixture = try ScriptedGrok(usageDelay: 13, timeout: 12, usageTimeout: 45)
        defer { fixture.remove() }
        try fixture.setUsage(to: 12)
        let snapshot = await GrokProvider(source: fixture.source, accountStatus: fixture.status).fetchSnapshot()
        #expect(snapshot.freshness == .live)
        #expect(snapshot.windows.first?.utilization == 12)
    }

    // P14
    @Test func usageReportPastItsLimitStaysATransientFailure() async throws {
        let fixture = try ScriptedGrok(usageDelay: 300, usageTimeout: 12)
        defer { fixture.remove() }
        try fixture.setUsage(to: 12)
        let snapshot = await GrokProvider(source: fixture.source, accountStatus: fixture.status).fetchSnapshot()
        #expect(snapshot.freshness == .stale(.providerSetup(.grokTransientCapture)))
        #expect(!snapshot.accountHealth.needsSignIn)
        #expect(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("usage-called").path))
    }

    // P15
    @Test func legacyCLIShowsAnUpdateWithoutStartingUsageOrSignIn() async throws {
        let fixture = try ScriptedGrok(supportsUsage: false)
        defer { fixture.remove() }
        try fixture.setUsage(to: nil)
        let result = await GrokProvider(source: fixture.source, accountStatus: fixture.status).fetchResult()
        #expect(result.snapshot.freshness == .stale(.providerSetup(.grokUpdateRequired)))
        #expect(!result.snapshot.accountHealth.needsSignIn)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("usage-called").path))
    }

    // P15
    @Test(arguments: [false, true])
    func stableDiagnosticsUseBillingFromTheSelectedHome(unknownSubcommand: Bool) async throws {
        let diagnostic = unknownSubcommand ? ["HELP_DIAGNOSTIC": "error: unrecognized subcommand 'usage'", "HELP_EXIT": "2"]
            : ["USAGE_DIAGNOSTIC": ScriptedGrok.stableRefusal, "USAGE_EXIT": "1"]
        let cli = try ScriptedGrok(diagnostics: diagnostic)
        defer { cli.remove() }
        try cli.writeCredential()
        let http = RecordingGrokBilling(response: .success(HTTPResult(status: 200, body: try fixture())))
        let snapshot = await GrokProvider(cli: cli.configuration, billingHTTP: http).fetchSnapshot()
        #expect(snapshot.freshness == .live)
        #expect(snapshot.windows.first?.utilization == 0)
        #expect(snapshot.windows.first?.kind == .billingPeriod(label: "Weekly", duration: 604_800))
        let requests = await http.requests
        let request = try #require(requests.first)
        #expect(requests.count == 1)
        #expect(request.url.absoluteString == "https://cli-chat-proxy.grok.com/v1/billing?format=credits")
        #expect(request.headers["Authorization"] == "Bearer fixture-bearer")
        #expect(request.headers["x-userid"] == "fixture-user")
        #expect(FileManager.default.fileExists(atPath: cli.root.appendingPathComponent("usage-called").path)
                == !unknownSubcommand)
    }

    @Test(arguments: [
        ["USAGE_DIAGNOSTIC": "grok usage can't show your plan's usage here yet.", "USAGE_EXIT": "1"],
        ["USAGE_DIAGNOSTIC": ScriptedGrok.stableRefusal, "USAGE_EXIT": "2"],
        ["USAGE_STDOUT": ScriptedGrok.stableRefusal, "USAGE_EXIT": "1"],
        ["HELP_DIAGNOSTIC": "error: unrecognized subcommand 'usage'", "HELP_EXIT": "0"],
        ["HELP_DIAGNOSTIC": "error: unrecognized subcommand 'whoami'", "HELP_EXIT": "2"],
        [:],
    ])
    func otherRepliesNeverEnterTheLegacyRead(diagnostics: [String: String]) async throws {
        let cli = try ScriptedGrok(diagnostics: diagnostics)
        defer { cli.remove() }
        try cli.writeCredential()
        if diagnostics.isEmpty { try cli.setUsage(to: 25.5) }
        let http = RecordingGrokBilling(response: .success(HTTPResult(status: 200, body: try fixture())))
        let snapshot = await GrokProvider(cli: cli.configuration, billingHTTP: http).fetchSnapshot()
        if diagnostics.isEmpty {
            #expect(snapshot.windows.first?.utilization == 25.5)
        } else {
            let expected: ProviderSetupOutcome = diagnostics["HELP_EXIT"] == "2" ? .grokUpdateRequired : .grokTransientCapture
            #expect(snapshot.freshness == .stale(.providerSetup(expected)))
        }
        #expect(await http.requests.isEmpty)

        // Calling the fallback would remove the marker even if no GET could run.
        let marker = cli.root.appendingPathComponent("legacy-not-called")
        try Data().write(to: marker)
        let source = GrokCLIUsageSource(configuration: cli.configuration, legacyBilling: LegacyReadMarker(url: marker))
        _ = await source.fetchUsage()
        #expect(FileManager.default.fileExists(atPath: marker.path))
    }

    // P14
    @Test(arguments: [nil, 401, 403, 500] as [Int?])
    func legacyFailuresUsePlainReasonsWithoutCredentialText(status: Int?) async throws {
        let cli = try ScriptedGrok(diagnostics: ["USAGE_DIAGNOSTIC": ScriptedGrok.stableRefusal, "USAGE_EXIT": "1"])
        defer { cli.remove() }
        if status != nil { try cli.writeCredential() }
        let http = RecordingGrokBilling(response: .success(HTTPResult(
            status: status ?? 200, body: Data("rejected fixture-bearer for fixture-user".utf8)
        )))
        let snapshot = await GrokProvider(cli: cli.configuration, billingHTTP: http).fetchSnapshot()
        let expected: ProviderSetupOutcome = switch status {
        case nil: .grokAuthAbsent
        case 401, 403: .grokRejectedAuth
        default: .grokTransientCapture
        }
        #expect(snapshot.freshness == .stale(.providerSetup(expected)))
        #expect(snapshot.accountHealth.needsSignIn == (status != 500))
        #expect(!String(reflecting: snapshot.freshness).contains("fixture-bearer"))
        #expect(await http.requests.count == (status == nil ? 0 : 1))
    }

    @Test func onlyTheOfficialStatusConfirmsSignOut() async throws {
        let fixture = try ScriptedGrok()
        defer { fixture.remove() }
        let provider = GrokProvider(source: fixture.source, accountStatus: fixture.status)
        #expect(await provider.fetchSnapshot().freshness == .stale(.providerSetup(.grokAuthAbsent)))
        try fixture.setUsage(to: 41)
        let recovered = await provider.fetchSnapshot()
        #expect(recovered.freshness == .live)
        #expect(recovered.accountEmail == "fixture@example.com")
    }

    @Test func aLoginChangeAcrossUsageDiscardsTheReading() async throws {
        let fixture = try ScriptedGrok()
        defer { fixture.remove() }
        try fixture.setUsage(to: 41)
        try Data().write(to: fixture.root.appendingPathComponent("switch-login"))
        let result = await GrokProvider(source: fixture.source, accountStatus: fixture.status).fetchResult()
        #expect(result == .identityUnreadable(for: .grok))
    }

    enum AliasCase: Sendable, CaseIterable {
        case grokOnly, agentOnly, same, stringID, differentID, missingID, missingEmail, differentReset, signedOut, missing
    }

    @MainActor @Test(arguments: AliasCase.allCases)
    func officialAliasesShareACardAndRequireIndependentMergeEvidence(_ scenario: AliasCase) async throws {
        let grok = try ScriptedGrok()
        defer { grok.remove() }
        let agent = try ScriptedGrok()
        defer { agent.remove() }
        let grokProvider: GrokProvider
        if scenario == .missing || scenario == .agentOnly {
            grokProvider = GrokProvider(cli: GrokACPUsageSource(grokPath: nil))
        } else {
            grokProvider = GrokProvider(source: grok.source, accountStatus: grok.status)
        }
        let hasAgent = scenario != .missing && scenario != .grokOnly
        let agentProvider = GrokBuildAgentProvider(
            resolveAgent: { hasAgent ? agent.status : nil },
            legacy: CursorProvider(source: MissingLegacyAgent())
        )
        if scenario != .signedOut {
            try grok.setUsage(to: 25.5)
            switch scenario {
            case .stringID: try agent.setAccount(userID: String(ScriptedGrok.fixtureUserID))
            case .differentID: try agent.setAccount(userID: ScriptedGrok.fixtureUserID + 1)
            case .missingID: try agent.setAccount(userID: nil)
            case .missingEmail: try agent.setAccount(email: nil)
            default: break
            }
            try agent.setUsage(
                to: scenario == .stringID || scenario == .differentID ? 26 : 25.5,
                resetsAt: scenario == .differentReset ? "2027-02-20T00:00:00Z" : "2027-01-20T00:00:00Z"
            )
        }
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setSurfaceEnabled(true, for: .grokSubscription)
        let store = UsageStore(providers: [grokProvider, agentProvider], preferences: preferences,
                               accountStorage: DemoAccountStorage())
        await store.refreshAll()
        #expect(store.providerOrder == [.grok])
        let rows = store.displayAccounts(for: .grok)
        switch scenario {
        case .grokOnly, .agentOnly:
            #expect(rows.map(\.key) == [scenario == .grokOnly ? grokProvider.accountKey : agentProvider.accountKey])
            #expect(rows.first.map { store.snapshot(for: $0.key).freshness } == .live)
        case .same, .stringID, .missingEmail:
            #expect(rows.map(\.key) == [grokProvider.accountKey])
            #expect(rows.map(\.label) == ["Main"])
            #expect(store.isMergedAway(agentProvider.accountKey))
            #expect(store.menuBarMeters.count == 1)
            let settingsRows = store.accountSettingsRows(for: .grok)
            #expect(settingsRows.count == 1)
            let row = try #require(settingsRows.first)
            #expect(store.grokBuildDefaultSources(for: row).map(\.key) == [grokProvider.accountKey, agentProvider.accountKey])
            #expect(store.strongAccountIdentity(for: agentProvider.accountKey)
                    == AccountIdentity.grokBuild(userID: String(ScriptedGrok.fixtureUserID), source: .cursor))
        case .differentID, .missingID, .differentReset:
            #expect(rows.map(\.key) == [grokProvider.accountKey, agentProvider.accountKey])
            #expect(rows.map(\.label) == ["Grok Build CLI", "Agent CLI"])
            #expect(store.accounts(for: .grok).first?.label == "Main")
            #expect(store.accounts(for: .cursor).first?.label == "Main")
            #expect(rows.allSatisfy { store.snapshot(for: $0.key).freshness == .live })
            #expect(store.menuBarMeters.count == 2)
            let reportTime = try #require(DateParsing.iso8601("2027-01-01T00:00:00Z"))
            let entries = AgentPaceReport.entries(store.agentPaceInput(now: reportTime), provider: .grok)
            let entry = try #require(entries.first)
            #expect(entries.count == 1)
            #expect(entry.home == "~/.grok")
            let latest = try #require(rows.map { store.snapshot(for: $0.key) }.max {
                ($1.capturedAt ?? .distantPast) > ($0.capturedAt ?? .distantPast)
            })
            #expect(entry.observedAt == latest.capturedAt)
            #expect(entry.main?.usedPercent == latest.windows.first.flatMap(UsagePercentageMode.used.displayedPercentage))
            let reset = try #require(latest.windows.first?.resetSchedule.deadline)
            #expect(entry.main?.resetsInHours == Int((reset.timeIntervalSince(reportTime) / 3600).rounded()))
            if scenario == .missingID {
                let snapshot = store.snapshot(for: agentProvider.accountKey)
                #expect(snapshot.identity?.identity?.strength == .weak)
                #expect(snapshot.accountEmail == store.snapshot(for: grokProvider.accountKey).accountEmail)
            }
        case .signedOut, .missing:
            let row = try #require(rows.first)
            #expect(rows.count == 1)
            let expected: ProviderSetupOutcome = scenario == .signedOut ? .grokAuthAbsent : .grokCLIMissing
            #expect(store.snapshot(for: row.key).freshness == .stale(.providerSetup(expected)))
            let settingsRows = store.accountSettingsRows(for: .grok)
            #expect(settingsRows.count == (scenario == .signedOut ? 2 : 1))
        }
    }

    @MainActor @Test func aliasLoginChangesSplitAndRestoreTheOriginalMeterChoices() async throws {
        let grok = try ScriptedGrok()
        defer { grok.remove() }
        let agent = try ScriptedGrok()
        defer { agent.remove() }
        try grok.setUsage(to: 25)
        try agent.setUsage(to: 25)
        try agent.setAccount(userID: ScriptedGrok.fixtureUserID + 1)

        let grokProvider = GrokProvider(source: grok.source, accountStatus: grok.status)
        let agentProvider = GrokBuildAgentProvider(
            resolveAgent: { agent.status }, legacy: CursorProvider(source: MissingLegacyAgent())
        )
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setSurfaceEnabled(true, for: .grokSubscription)
        let items: [MenuBarMeterSelection.Item] = [
            .init(account: agentProvider.accountKey, window: .limit("billing:fixture"), label: "Agent"),
            .init(account: grokProvider.accountKey, label: "Grok"),
        ]
        preferences.menuBarMeterSelection = MenuBarMeterSelection(items: items)
        let store = UsageStore(providers: [grokProvider, agentProvider], preferences: preferences,
                               accountStorage: DemoAccountStorage(), defaultLoginRecords: DemoDefaultLoginRecordStore())

        await store.refreshAll()
        #expect(store.menuBarMeterRows.map(\.item) == items)

        try agent.setAccount()
        await store.refreshAll()
        #expect(store.accountSettingsRows(for: .grok).filter { !$0.isRemembered }.count == 1)
        #expect(store.menuBarMeterRows.filter(\.isShown).map(\.item) == [items[0]])
        #expect(store.menuBarMeters.map(\.sourceAccountKey) == [grokProvider.accountKey])
        #expect(store.menuBarMeterSelection.items == items)

        try agent.setAccount(userID: ScriptedGrok.fixtureUserID + 1)
        await store.refreshAll()
        #expect(store.accountSettingsRows(for: .grok).count == 2)
        #expect(store.menuBarMeterRows.map(\.item) == items)
        #expect(store.menuBarMeters.map(\.sourceAccountKey) == [agentProvider.accountKey, grokProvider.accountKey])
        #expect(store.menuBarMeterSelection.items == items)
    }

    @Test func builtInCLIEnvironmentDropsInheritedAlternateHome() {
        let builtIn = GrokACPUsageSource.environment(
            inherited: ["GROK_HOME": "/tmp/wrong", "KEEP": "yes"],
            overrides: [:],
            loginPath: "/usr/bin:/bin"
        )
        #expect(builtIn["GROK_HOME"] == nil)
        #expect(builtIn["KEEP"] == "yes")
        #expect(builtIn["PATH"] == "/usr/bin:/bin")

        let extra = GrokACPUsageSource.environment(
            inherited: ["GROK_HOME": "/tmp/wrong"],
            overrides: ["GROK_HOME": "/tmp/pacemark-account"],
            loginPath: "/usr/bin:/bin"
        )
        #expect(extra["GROK_HOME"] == "/tmp/pacemark-account")
    }

    @Test func executableDisappearingBeforeProbeFailsClosedWithoutACPSpawn() async {
        let executable = FileManager.default.temporaryDirectory
            .appendingPathComponent("pacemark-removed-grok-\(UUID().uuidString)")
        #expect(FileManager.default.createFile(
            atPath: executable.path,
            contents: Data(),
            attributes: [.posixPermissions: 0o700]
        ))
        #expect(FileManager.default.isExecutableFile(atPath: executable.path))
        try? FileManager.default.removeItem(at: executable)

        #expect(await GrokACPUsageSource(grokPath: executable.path).fetchUsage() == .cliNotFound)
    }
}

private struct MissingLegacyAgent: CursorUsageSource {
    func capturePanel() async -> CursorPanelResult { .cliNotFound }
}

private struct LegacyReadMarker: GrokUsageSource {
    let url: URL
    func fetchUsage() async -> GrokUsageSourceResult {
        try? FileManager.default.removeItem(at: url)
        return .failure(.providerSetup(.grokAuthAbsent))
    }
}

private actor RecordingGrokBilling: UsageFetching {
    let response: Result<HTTPResult, FailureReason>
    private(set) var requests: [(url: URL, headers: [String: String])] = []

    init(response: Result<HTTPResult, FailureReason>) { self.response = response }

    func get(url: URL, headers: [String: String]) async -> Result<HTTPResult, FailureReason> {
        requests.append((url, headers))
        return response
    }
}

private struct ScriptedGrok {
    static let fixtureUserID: UInt64 = 9_007_199_254_740_993
    static let stableRefusal = "`grok usage`   can't show your plan's usage here yet.\nRun /usage inside grok instead."
    let root: URL
    let configuration: GrokACPUsageSource
    let source: GrokFallbackUsageSource
    let status: GrokCLIUsageSource

    init(supportsUsage: Bool = true, usageDelay: TimeInterval? = nil, timeout: TimeInterval = 30,
         usageTimeout: TimeInterval = GrokCLIUsageSource.defaultUsageTimeout,
         diagnostics: [String: String] = [:]) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("pacemark-grok-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cli = root.appendingPathComponent("grok")
        try #"""
        #!/bin/sh
        [ "${GROK_HOME:-}" -ef . ] || exit 99
        case "$*" in
          "agent stdio")
            read -r request
            printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{}}'
            read -r request
            printf '%s\n' '{"jsonrpc":"2.0","id":2,"error":{"code":-32601}}'
            ;;
          "help usage")
            [ -z "${HELP_DIAGNOSTIC:-}" ] || printf '%s\n' "$HELP_DIAGNOSTIC" >&2
            [ "${HELP_EXIT:-0}" -eq 0 ] || exit "$HELP_EXIT"
            [ "$SUPPORTS_USAGE" = yes ] || exit 2
            printf '%s\n' '  --json  Print plan usage as JSON'
            ;;
          "usage --json")
            touch usage-called
            [ -z "${USAGE_DIAGNOSTIC:-}" ] || printf '%s\n' "$USAGE_DIAGNOSTIC" >&2
            [ -z "${USAGE_STDOUT:-}" ] || printf '%s\n' "$USAGE_STDOUT"
            [ "${USAGE_EXIT:-0}" -eq 0 ] || exit "$USAGE_EXIT"
            [ -r usage.json ] || exit 1
            if [ -f switch-login ]; then rm signed-in; fi
            [ -z "${USAGE_DELAY:-}" ] || sleep "$USAGE_DELAY"
            cat usage.json
            ;;
          "help whoami")
            [ "${STABLE_NO_STATUS:-0}" -eq 0 ] || exit 2
            printf '%s\n' '  --format <FORMAT>  Print account status'
            ;;
          "whoami --format json")
            if [ -f signed-in ]; then
                cat whoami.json
            else
                printf '%s\n' '{"status":"unauthenticated","isAuthenticated":false}'
            fi
            ;;
          *) exit 99 ;;
        esac
        """#.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        var environment = ["GROK_HOME": root.path, "SUPPORTS_USAGE": supportsUsage ? "yes" : "no"]
        environment["USAGE_DELAY"] = usageDelay.map { String($0) }
        if !diagnostics.isEmpty { environment["STABLE_NO_STATUS"] = "1" }
        environment.merge(diagnostics) { _, diagnostic in diagnostic }
        configuration = GrokACPUsageSource(
            grokPath: cli.path, workingDirectory: root.path,
            environmentOverrides: environment, timeout: timeout
        )
        status = GrokCLIUsageSource(configuration: configuration, usageTimeout: usageTimeout)
        source = GrokFallbackUsageSource(primary: configuration, fallback: status)
        try setAccount()
    }

    func writeCredential() throws {
        let file = root.appendingPathComponent("auth.json")
        try #"{"https://auth.x.ai::fixture":{"key":"fixture-bearer","user_id":"fixture-user"}}"#
            .write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    func setAccount(userID: Any? = Self.fixtureUserID, email: String? = " Fixture@Example.COM ") throws {
        var userInfo: [String: Any] = [:]
        userInfo["userId"] = userID
        userInfo["email"] = email
        let response = try JSONSerialization.data(withJSONObject: [
            "status": "authenticated", "isAuthenticated": true, "userInfo": userInfo
        ])
        try response.write(to: root.appendingPathComponent("whoami.json"), options: .atomic)
    }

    func setUsage(to percent: Double?, resetsAt: String = "2027-01-20T00:00:00Z") throws {
        try Data().write(to: root.appendingPathComponent("signed-in"))
        guard let percent else { return }
        let report = """
        {"status":"ok","plan":"Free","period":null,"usedPercent":\(percent),"resetsAt":"\(resetsAt)","partialFailure":null}
        """
        try report.write(to: root.appendingPathComponent("usage.json"), atomically: true, encoding: .utf8)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}
