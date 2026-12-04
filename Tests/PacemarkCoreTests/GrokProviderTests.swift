import Foundation
import Testing
@testable import PacemarkCore

struct GrokProviderTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func provider(_ result: GrokUsageSourceResult) -> GrokProvider {
        // No emailSource: pins that the default is inert (nil identity, no file reads) —
        // these tests must never touch a developer's real ~/.grok/auth.json.
        GrokProvider(source: MockGrokSource(result: result), now: { now })
    }

    private func fixture() throws -> Data {
        let url = try #require(Bundle.module.url(forResource: "grok-billing", withExtension: "json"))
        return try Data(contentsOf: url)
    }

    @Test func liveCaptureFixtureDecodesWeeklyZeroUsage() async throws {
        let snapshot = await provider(.payload(try fixture(), transport: .http)).fetchSnapshot()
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
        let omitted = await provider(.payload(try fixture(), transport: .http)).fetchSnapshot()
        #expect(omitted.windows.first?.utilizationQuantumTenths == UtilizationQuantum.wholePercent)
        let ratio = await provider(.payload(Data("""
        {"config":{"monthlyLimit":{"val":"2000"},"used":{"val":500},"billingPeriodStart":"2026-07-01T00:00:00Z","billingPeriodEnd":"2026-08-01T00:00:00Z"}}
        """.utf8), transport: .http)).fetchSnapshot()
        #expect(ratio.windows.first?.utilizationQuantumTenths == UtilizationQuantum.fractional)
        let percent = await provider(.payload(Data("""
        {"config":{"creditUsagePercent":42.5,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_MONTHLY","start":"2026-07-01T00:00:00Z","end":"2026-08-01T00:00:00Z"}}}
        """.utf8), transport: .http)).fetchSnapshot()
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

    @Test func deprecatedCentFieldsRemainSupported() async {
        let body = Data("""
        {"config":{"monthlyLimit":{"val":"2000"},"used":{"val":500},"billingPeriodStart":"2026-07-01T00:00:00Z","billingPeriodEnd":"2026-08-01T00:00:00Z"}}
        """.utf8)
        let snapshot = await provider(.payload(body, transport: .http)).fetchSnapshot()
        #expect(snapshot.freshness == .live)
        #expect(snapshot.windows.first?.utilization == 25)
        #expect(snapshot.windows.first?.kind == .billingPeriod(label: "Monthly", duration: 31 * 24 * 60 * 60))
    }

    @Test func exhaustedPoolIsLiveZeroRemaining() async {
        let body = Data("""
        {"config":{"creditUsagePercent":100,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","start":"2026-07-01T00:00:00Z","end":"2026-07-08T00:00:00Z"}}}
        """.utf8)
        let snapshot = await provider(.payload(body, transport: .http)).fetchSnapshot()
        #expect(snapshot.freshness == .live)
        #expect(snapshot.windows.first?.percentRemaining == 0)
    }

    @Test func missingRealPeriodEndFailsSafe() async {
        let body = Data("""
        {"config":{"creditUsagePercent":10,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","start":"2026-07-01T00:00:00Z"}}}
        """.utf8)
        let snapshot = await provider(.payload(body, transport: .http)).fetchSnapshot()
        guard case .stale(let reason) = snapshot.freshness else {
            Issue.record("expected stale snapshot")
            return
        }
        #expect(reason == .decode("Couldn’t read Grok usage response"))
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
            (.authAbsent, .grokAuthAbsent),
            (.authPermissionDenied, .grokPermissionDenied),
            (.authUnsafePermissions, .grokUnsafePermissions),
            (.authMalformed, .grokMalformedAuth),
            (.authIOFailure, .grokCredentialIO),
            (.rejectedAuth, .grokRejectedAuth),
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
        let fallback = CountingGrokSource(.payload(Data("{}".utf8), transport: .http))
        let source = GrokFallbackUsageSource(primary: primary, fallback: fallback)
        #expect(await source.fetchUsage() == .payload(Data("{}".utf8), transport: .http))
        #expect(primary.fetchCount == 1)
        #expect(fallback.fetchCount == 1)

        let failingPrimary = CountingGrokSource(.failure(.transient("Network unavailable")))
        let unusedFallback = CountingGrokSource(.payload(Data("{}".utf8), transport: .http))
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
        let store = UsageStore(providers: [GrokProvider(source: fixture.source, now: { now })],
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
        let snapshot = await GrokProvider(source: fixture.source).fetchSnapshot()
        #expect(snapshot.freshness == .stale(.providerSetup(.grokTransientCapture)))
        #expect(!snapshot.accountHealth.needsSignIn)
    }

    // P14
    @Test func slowUsageReportGetsItsOwnLimit() async throws {
        // Grok Build 2.0.5 takes 5–10 s to answer `usage --json`; the quick checks
        // keep the short limit, the usage read waits longer. The quick limit leaves
        // room for the scripted ACP and help steps under a loaded parallel run.
        let fixture = try ScriptedGrok(usageDelay: 3, timeout: 2, usageTimeout: 10)
        defer { fixture.remove() }
        try fixture.setUsage(to: 12)
        let snapshot = await GrokProvider(source: fixture.source).fetchSnapshot()
        #expect(snapshot.freshness == .live)
        #expect(snapshot.windows.first?.utilization == 12)
    }

    // P14
    @Test func usageReportPastItsLimitStaysATransientFailure() async throws {
        let fixture = try ScriptedGrok(usageDelay: 1.5, usageTimeout: 0.5)
        defer { fixture.remove() }
        try fixture.setUsage(to: 12)
        let snapshot = await GrokProvider(source: fixture.source).fetchSnapshot()
        #expect(snapshot.freshness == .stale(.providerSetup(.grokTransientCapture)))
        #expect(!snapshot.accountHealth.needsSignIn)
    }

    @Test func legacyCLIWithoutUsageJSONStillUsesItsBillingFallback() async throws {
        let fixture = try ScriptedGrok(supportsUsage: false)
        defer { fixture.remove() }
        #expect(await fixture.source.fetchUsage() == .authMalformed)
    }

    @Test func authBlobUsesOnlyFirstPartyOIDCScope() throws {
        let data = Data("""
        {"xai::api_key":{"key":"wrong","user_id":"wrong"},"https://auth.x.ai::client":{"auth_mode":"oidc","key":"secret","user_id":"user"}}
        """.utf8)
        let credential = try GrokAuthBlob.parse(data)
        #expect(credential.accessToken == "secret")
        #expect(credential.userID == "user")
    }

    // P15
    @Test(.disabled("P15: migration in progress (fix/official-clients-only, PR #87)"))
    func missingOfficialGrokUsageDoesNotTryToReadACredential() async {
        let source = GrokFallbackUsageSource(
            primary: MockGrokSource(result: .methodUnavailable),
            fallback: GrokHTTPUsageSource(authReader: UnreadableGrokCredential(),
                                          http: MockFetcher(status: 200, body: "{}"))
        )
        #expect(await source.fetchUsage() == .methodUnavailable)
    }

    @Test func malformedAuthNeverFallsBackToArbitraryScope() {
        let data = Data("""
        {"https://enterprise.invalid::client":{"auth_mode":"oidc","key":"secret","user_id":"user"}}
        """.utf8)
        #expect(throws: CredentialError.malformed) { try GrokAuthBlob.parse(data) }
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

private struct UnreadableGrokCredential: GrokAuthReading {
    func readGrokCredential() throws -> GrokCredential { throw CredentialError.notLoggedIn }
}

private struct ScriptedGrok {
    let root: URL
    let source: GrokFallbackUsageSource

    init(supportsUsage: Bool = true, usageDelay: TimeInterval? = nil, timeout: TimeInterval = 8,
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
            [ "$SUPPORTS_USAGE" = yes ] || exit 2
            printf '%s\n' '  --json  Print plan usage as JSON'
            ;;
          "usage --json")
            [ -r usage.json ] || exit 1
            [ -z "${USAGE_DELAY:-}" ] || sleep "$USAGE_DELAY"
            cat usage.json
            ;;
          "whoami --format json")
            if [ -f signed-in ]; then
                printf '%s\n' '{"status":"authenticated","isAuthenticated":true}'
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
        source = GrokFallbackUsageSource(cli: GrokACPUsageSource(
            grokPath: cli.path, workingDirectory: root.path,
            environmentOverrides: environment, timeout: timeout
        ), authReader: LegacyGrokAuth(), usageTimeout: usageTimeout)
    }

    func setUsage(to percent: Double?) throws {
        try Data().write(to: root.appendingPathComponent("signed-in"))
        guard let percent else { return }
        let report = """
        {"status":"ok","plan":"Free","period":null,"usedPercent":\(percent),"resetsAt":"2027-01-20T00:00:00Z","partialFailure":null}
        """
        try report.write(to: root.appendingPathComponent("usage.json"), atomically: true, encoding: .utf8)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    private struct LegacyGrokAuth: GrokAuthReading {
        func readGrokCredential() throws -> GrokCredential { throw CredentialError.malformed }
    }
}
