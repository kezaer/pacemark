import Foundation
import os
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

    // P15: The scoped billing read follows the two structured reads and the panel,
    // and neither a successful official read nor an unrelated CLI error opens it.
    @Test(arguments: [true, false])
    func stableRefusalTriesThePanelBeforeLegacyBilling(panelSucceeds: Bool) async throws {
        let fixture = try ScriptedGrok(usageRefusal: true)
        defer { fixture.remove() }
        try fixture.setUsage(to: nil)
        let trace = GrokReadTrace()
        let body = try self.fixture()
        let reading = GrokUsagePanelReading(window: UsageWindow(
            kind: .weekly, utilization: 18, resetSchedule: .unresolved(.absent)
        ), plan: "SuperGrok", observedAt: now)
        let fallback = GrokLegacyUsageFallback(allowsPanel: { true }, capturePanel: { _ in
            let cliRan = FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("usage-called").path)
            #expect(cliRan)
            await trace.record("panel")
            return panelSucceeds ? .panel(reading) : .failure(.providerSetup(.grokUsageFormatChanged))
        }, readBilling: { home, officialUserID in
            #expect(officialUserID == String(ScriptedGrok.fixtureUserID))
            #expect(home.path == fixture.root.resolvingSymlinksInPath().path)
            await trace.record("billing")
            return .payload(body, transport: .http)
        })
        let provider = GrokProvider(cli: fixture.status.configuration, legacyUsage: fallback)
        let result = await provider.fetchSnapshot()
        #expect(result.freshness == .live)
        #expect(result.windows.first?.utilization == (panelSucceeds ? 18 : 0))
        #expect(await trace.calls == (panelSucceeds ? ["panel"] : ["panel", "billing"]))
        if panelSucceeds {
            let agent = GrokBuildAgentProvider(resolveAgent: { fixture.status }, legacy: CursorProvider(source: MissingLegacyAgent()),
                                               legacyUsage: fallback)
            let aliasReading = await agent.fetchSnapshot()
            #expect(aliasReading.providerID == .cursor)
            #expect(aliasReading.windows.first?.utilization == 18)
            #expect(aliasReading.capturedAt == now)
            #expect(await trace.calls == ["panel"])
        }
    }

    @Test func aFailedPanelSharesOneHTTPGetAcrossBothAliases() async throws {
        let fixture = try ScriptedGrok(usageRefusal: true)
        defer { fixture.remove() }
        try fixture.setUsage(to: nil)
        let trace = GrokReadTrace()
        let http = CountingGrokBilling(body: try self.fixture())
        let fallback = GrokLegacyUsageFallback(allowsPanel: { true }, capturePanel: { _ in
            await trace.record("panel")
            return .failure(.providerSetup(.grokUsageFormatChanged))
        }, readBilling: { _, officialUserID in
            await GrokHTTPUsageSource(authReader: GrokAuthFixture(), officialUserID: officialUserID, http: http).fetchUsage()
        })
        let grok = GrokProvider(cli: fixture.status.configuration, legacyUsage: fallback)
        let agent = GrokBuildAgentProvider(resolveAgent: { fixture.status }, legacy: CursorProvider(source: MissingLegacyAgent()),
                                           legacyUsage: fallback)
        let first = await grok.fetchSnapshot()
        let second = await agent.fetchSnapshot()
        #expect(first.freshness == .live)
        #expect(second.freshness == .live)
        #expect(first.capturedAt == second.capturedAt)
        #expect(await trace.calls == ["panel"])
        #expect(await http.gets == 1)
    }

    @Test func aHandoffInvalidatesTheCachedPanelWithoutLiftingTheHomeCooldown() async throws {
        let fixture = try ScriptedGrok()
        defer { fixture.remove() }
        let trace = GrokReadTrace()
        let clock = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        let wall = OSAllocatedUnfairLock(initialState: now)
        let state = GrokUsageProbeState(directory: fixture.root.resolvingSymlinksInPath().appendingPathComponent("probe"))
        let reading = GrokUsagePanelReading(window: UsageWindow(
            kind: .weekly, utilization: 18, resetSchedule: .unresolved(.absent)
        ), plan: "SuperGrok", observedAt: now)
        let fallback = GrokLegacyUsageFallback(
            allowsPanel: { true }, uptime: { clock.withLock { $0 } }, now: { wall.withLock { $0 } },
            state: state,
            capturePanel: { _ in
                await trace.record("panel")
                return .panel(reading)
            },
            readBilling: { _, _ in
                await trace.record("billing")
                return .failure(.providerSetup(.grokCredentialIO))
            }
        )
        let cli = fixture.status
        let accountStatus = GrokAccountStatus.unavailable
        #expect(await fallback.fetch(using: cli, status: accountStatus) == .panel(reading))
        fallback.invalidatePanel(for: cli.configuration.environmentOverrides)
        clock.withLock { $0 += .seconds(1799) }
        wall.withLock { $0 = $0.addingTimeInterval(1799) }
        #expect(await fallback.fetch(using: cli, status: accountStatus) == .failure(.providerSetup(.grokTransientCapture)))
        clock.withLock { $0 += .seconds(1) }
        wall.withLock { $0 = $0.addingTimeInterval(1) }
        #expect(await fallback.fetch(using: cli, status: accountStatus) == .panel(reading))
        #expect(await trace.calls == ["panel", "panel"])
    }

    @Test func aChangedOfficialIDDiscardsTheOtherAliasBillingResult() async throws {
        let fixture = try ScriptedGrok()
        defer { fixture.remove() }
        let trace = GrokReadTrace()
        let fallback = GrokLegacyUsageFallback(allowsPanel: { false }, capturePanel: { _ in
            Issue.record("The panel is disabled")
            return .methodUnavailable
        }, readBilling: { _, id in
            await trace.record(id ?? "unknown")
            return .failure(.providerSetup(.grokBillingAccountMismatch))
        })
        let cli = fixture.status
        let first = GrokAccountStatus.signedIn(email: nil, userID: "fixture-one")
        let second = GrokAccountStatus.signedIn(email: nil, userID: "fixture-two")
        _ = await fallback.fetch(using: cli, status: first, provider: .grok)
        _ = await fallback.fetch(using: cli, status: second, provider: .cursor)
        #expect(await trace.calls == ["fixture-one", "fixture-two"])
    }

    @Test func aFailedAttemptFromBeforeRelaunchDoesNotAuthorizeBillingForAnUnknownLogin() async throws {
        let fixture = try ScriptedGrok()
        defer { fixture.remove() }
        let directory = fixture.root.resolvingSymlinksInPath().appendingPathComponent("probe")
        let trace = GrokReadTrace()
        let observedAt = now
        let makeFallback: () -> GrokLegacyUsageFallback = {
            GrokLegacyUsageFallback(allowsPanel: { true }, now: { observedAt },
                                    state: GrokUsageProbeState(directory: directory), capturePanel: { _ in
                await trace.record("panel")
                return .failure(.providerSetup(.grokUsageFormatChanged))
            }, readBilling: { _, _ in
                await trace.record("billing")
                return .failure(.providerSetup(.grokCredentialIO))
            })
        }
        _ = await makeFallback().fetch(using: fixture.status, status: .unavailable)
        let retry = await makeFallback().fetch(using: fixture.status, status: .unavailable)
        #expect(retry == .failure(.providerSetup(.grokTransientCapture)))
        #expect(await trace.calls == ["panel", "billing"])
    }

    @Test(arguments: [2, 0, 7])
    func onlyAbsentUsageOrAHelpWithoutJSONEntersFallback(helpExit: Int) async throws {
        let fixture = try ScriptedGrok(supportsUsage: false, usageHelpExit: helpExit)
        defer { fixture.remove() }
        try fixture.setUsage(to: nil)
        let trace = GrokReadTrace()
        let body = try self.fixture()
        let fallback = GrokLegacyUsageFallback(allowsPanel: { true }, capturePanel: { _ in
            await trace.record("panel")
            return .failure(.providerSetup(.grokUsageFormatChanged))
        }, readBilling: { _, _ in
            await trace.record("billing")
            return .payload(body, transport: .http)
        })
        let grok = GrokProvider(cli: fixture.status.configuration, legacyUsage: fallback)
        let agent = GrokBuildAgentProvider(resolveAgent: { fixture.status }, legacy: CursorProvider(source: MissingLegacyAgent()),
                                           legacyUsage: fallback)
        let expected: Freshness = helpExit == 7 ? .stale(.providerSetup(.grokTransientCapture)) : .live
        #expect(await grok.fetchSnapshot().freshness == expected)
        #expect(await agent.fetchSnapshot().freshness == expected)
        #expect(await trace.calls == (helpExit == 7 ? [] : ["panel", "billing"]))
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("usage-called").path))
    }

    @Test func onlyTheCompleteNormalizedExitOneRefusalEntersFallback() async throws {
        let fixture = try ScriptedGrok()
        defer { fixture.remove() }
        try fixture.setUsage(to: nil)
        let trace = GrokReadTrace()
        let fallback = GrokLegacyUsageFallback(allowsPanel: { true }, capturePanel: { _ in
            await trace.record("panel")
            return .failure(.providerSetup(.grokUsageFormatChanged))
        }, readBilling: { _, _ in
            await trace.record("billing")
            return .failure(.providerSetup(.grokCredentialIO))
        })
        let provider = GrokProvider(cli: fixture.status.configuration, legacyUsage: fallback)
        let refusal = "grok usage can't show your plan's usage here yet. Run /usage inside grok instead."
        for (message, exit) in [
            ("grok usage can't show your plan's usage here yet.", 1),
            ("Run /usage inside grok instead.", 1),
            (refusal, 2), (refusal + " Additional failure.", 1), ("Unrelated failure: " + refusal, 1)
        ] {
            try fixture.refuse(with: message, exit: exit)
            #expect(await provider.fetchSnapshot().freshness == .stale(.providerSetup(.grokTransientCapture)))
        }
        #expect(await trace.calls.isEmpty)
        try fixture.refuse(with: "Error: `grok usage` can't show your plan's usage here yet.\n Run `/usage` inside grok instead.", exit: 1)
        #expect(await provider.fetchSnapshot().freshness == .stale(.providerSetup(.grokCredentialIO)))
        #expect(await trace.calls == ["panel", "billing"])
    }

    @Test func otherUsageFailuresAndSuccessesDoNotAttemptEitherFallback() async throws {
        let fixture = try ScriptedGrok()
        defer { fixture.remove() }
        let trace = GrokReadTrace()
        let fallback = GrokLegacyUsageFallback(allowsPanel: { true }, capturePanel: { _ in
            await trace.record("panel")
            return .methodUnavailable
        }, readBilling: { _, _ in
            await trace.record("billing")
            return .methodUnavailable
        })
        let provider = GrokProvider(cli: fixture.status.configuration, legacyUsage: fallback)
        try fixture.setUsage(to: nil)
        #expect(await provider.fetchSnapshot().freshness == .stale(.providerSetup(.grokTransientCapture)))
        try fixture.setUsage(to: 34)
        #expect(await provider.fetchSnapshot().windows.first?.utilization == 34)
        #expect(await trace.calls.isEmpty)
    }

    @Test func switchingOffThePanelStillAllowsLegacyBilling() async throws {
        let fixture = try ScriptedGrok(usageRefusal: true)
        defer { fixture.remove() }
        try fixture.setUsage(to: nil)
        let trace = GrokReadTrace()
        let body = try self.fixture()
        let fallback = GrokLegacyUsageFallback(allowsPanel: { false }, capturePanel: { _ in
            await trace.record("panel")
            return .methodUnavailable
        }, readBilling: { _, _ in
            await trace.record("billing")
            return .payload(body, transport: .http)
        })
        let provider = GrokProvider(cli: fixture.status.configuration, legacyUsage: fallback)
        #expect(await provider.fetchSnapshot().freshness == .live)
        #expect(await trace.calls == ["billing"])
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

private struct ScriptedGrok {
    static let fixtureUserID: UInt64 = 9_007_199_254_740_993
    let root: URL
    let source: GrokFallbackUsageSource
    let status: GrokCLIUsageSource

    init(supportsUsage: Bool = true, usageRefusal: Bool = false, usageHelpExit: Int = 2, usageDelay: TimeInterval? = nil,
         timeout: TimeInterval = 30,
         usageTimeout: TimeInterval = GrokCLIUsageSource.defaultUsageTimeout) throws {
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
            [ "$SUPPORTS_USAGE" = yes ] || exit "$USAGE_HELP_EXIT"
            printf '%s\n' '  --json  Print plan usage as JSON'
            ;;
          "usage --json")
            touch usage-called
            if [ -f usage-refusal ]; then
                cat usage-refusal >&2
                exit "$(cat usage-exit)"
            fi
            if [ "${USAGE_REFUSAL:-}" = yes ]; then
                printf '%s\n' "Error: grok usage can't show your plan's usage here yet. Run /usage inside grok instead." >&2
                exit 1
            fi
            [ -r usage.json ] || exit 1
            if [ -f switch-login ]; then rm signed-in; fi
            [ -z "${USAGE_DELAY:-}" ] || sleep "$USAGE_DELAY"
            cat usage.json
            ;;
          "help whoami")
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
        environment["USAGE_HELP_EXIT"] = String(usageHelpExit)
        environment["USAGE_REFUSAL"] = usageRefusal ? "yes" : nil
        environment["USAGE_DELAY"] = usageDelay.map { String($0) }
        let configuration = GrokACPUsageSource(
            grokPath: cli.path, workingDirectory: root.path,
            environmentOverrides: environment, timeout: timeout
        )
        status = GrokCLIUsageSource(configuration: configuration, usageTimeout: usageTimeout)
        source = GrokFallbackUsageSource(primary: configuration, fallback: status)
        try setAccount()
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

    func refuse(with diagnostic: String, exit: Int) throws {
        try diagnostic.write(to: root.appendingPathComponent("usage-refusal"), atomically: true, encoding: .utf8)
        try String(exit).write(to: root.appendingPathComponent("usage-exit"), atomically: true, encoding: .utf8)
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


private actor GrokReadTrace {
    private(set) var calls: [String] = []
    func record(_ call: String) { calls.append(call) }
}


private struct GrokAuthFixture: GrokAuthReading {
    func readGrokCredential() throws(GrokAuthReadError) -> GrokCredential {
        GrokCredential(bearer: "fixture", userID: String(ScriptedGrok.fixtureUserID))
    }
}

private actor CountingGrokBilling: UsageFetching {
    let body: Data
    private(set) var gets = 0

    init(body: Data) { self.body = body }

    func get(url: URL, headers: [String: String]) async -> Result<HTTPResult, FailureReason> {
        gets += 1
        return .success(HTTPResult(status: 200, body: body))
    }
}
