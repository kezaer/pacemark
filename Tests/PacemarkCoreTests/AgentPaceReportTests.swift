import Foundation
import Synchronization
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
        // AgentPaceModels omits absent fields, including detail on readable entries.
        #expect(Set(object.keys) == ["provider", "account", "home", "observed_at", "main", "five_hour"])
        #expect((object["main"] as? [String: Any])?["period"] as? String == "weekly")
        let encoded = String(decoding: try AgentPaceReport.encodeAccounts(entries), as: UTF8.self)
        #expect(!encoded.contains("null"))
        #expect(!encoded.contains("{}"))
        #expect(!encoded.contains("private plan"))
    }

    @Test(arguments: [(1.1599999999999999, "1.16"), (1.2, "1.2"), (1.0, "1")])
    func jsonEncoderWritesPaceAsADecimalNumber(_ pace: Double, _ literal: String) throws {
        let main = AgentPaceMain(period: .weekly, pace: pace, usedPercent: 54,
                                 resetsInHours: 84, exhaustedUntil: nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = String(decoding: try encoder.encode(main), as: UTF8.self)
        #expect(json == #"{"pace":\#(literal),"period":"weekly","resets_in_hours":84,"used_pct":54}"#)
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

    @Test func unreadableEntriesIncludeDetailAlongsideTheExistingReason() throws {
        let snapshots: [UsageSnapshot] = [
            .stale(for: .codex, reason: .providerSetup(.codexAuthAbsent)),
            .stale(for: .claude, reason: .decode("Invalid status report")),
            .pending(for: .antigravity),
            .init(providerID: .opencode, windows: [
                .init(kind: .weekly, utilization: 4, resetSchedule: .unresolved(.absent),
                      freshness: .unavailable(since: now))
            ], planLabel: nil, capturedAt: now, freshness: .live)
        ]
        let input = AgentPaceInput(accounts: snapshots.map { self.input($0) }, now: now)
        let entries = AgentPaceReport.entries(input, provider: nil)
        let json = try objects(entries)
        #expect(json.allSatisfy { Set($0.keys) == ["provider", "account", "home", "unreadable", "detail"] })
        #expect(json.compactMap { $0["unreadable"] as? String } == ["signed_out", "unavailable", "unavailable", "unavailable"])
        #expect(entries.compactMap { $0.detail?.code } == ["codex_auth_absent", "decode_failed", "no_reading_yet", "no_usable_reading"])
    }

    @Test(arguments: [
        (.grokCLIMissing, .unavailable, "grok_cli_missing", "curl -fsSL https://x.ai/cli/install.sh | bash"),
        (.grokUpdateRequired, .unavailable, "grok_update_required", "grok update"),
        (.grokAuthAbsent, .signedOut, "grok_auth_absent", "grok login"),
        (.grokPermissionDenied, .unavailable, "grok_permission_denied", "check access"),
        (.grokUnsafePermissions, .unavailable, "grok_unsafe_permissions", "restore private access"),
        (.grokMalformedAuth, .unavailable, "grok_malformed_auth", "grok login"),
        (.grokCredentialIO, .unavailable, "grok_credential_io", "Check Now"),
        (.grokRejectedAuth, .signedOut, "grok_rejected_auth", "grok login"),
        (.grokTransientCapture, .unavailable, "transient_capture", "Check Now"),
    ] as [(ProviderSetupOutcome, AgentUnreadableReason, String, String)])
    func grokSetupDetailsKeepTheExistingReason(
        _ setup: ProviderSetupOutcome, _ unreadable: AgentUnreadableReason, _ code: String, _ recovery: String
    ) throws {
        let snapshot = UsageSnapshot.stale(for: .grok, reason: .providerSetup(setup))
        let entry = try #require(AgentPaceReport.entries(.init(accounts: [input(snapshot)], now: now), provider: .grok).first)
        let detail: AgentPaceDetail = try #require(entry.detail)
        #expect(entry.unreadable == unreadable)
        #expect(detail.code == code)
        #expect(detail.message.contains(recovery))
        #expect(detail.lastSuccessAt == nil)
        #expect(detail.lastAttemptAt == nil)
        if setup == .grokCLIMissing {
            #expect(detail.message.contains("Grok Bot desktop app"))
        }
    }

    @Test func antigravitySetupAndGenericSignOutGetSeparateCodes() {
        let snapshots: [UsageSnapshot] = [
            .stale(for: .antigravity, reason: .providerSetup(.antigravityUnsupportedClient)),
            .stale(for: .codex, reason: .notLoggedIn("Sign in required")),
            .stale(for: .claude, reason: .providerSetup(.claudeTrustRequired)),
        ]
        let accounts = snapshots.map { input($0) }
        let entries = AgentPaceReport.entries(.init(accounts: accounts, now: now), provider: nil)
        #expect(entries.map(\.unreadable) == [.unavailable, .signedOut, .unavailable])
        #expect(entries.compactMap { $0.detail?.code } == ["antigravity_unsupported_client", "signed_out", "claude_trust_required"])
        #expect(entries.first?.detail?.message.contains("could not verify that the status command finished without a model turn") == true)
        #expect(entries.first?.detail?.message.contains("Update the selected Antigravity CLI") == true)
        #expect(entries.first?.detail?.message.contains("If it is already current, report") == true)
    }

    @MainActor
    @Test func lastAttemptUsesTheProbeStartAcrossCadenceCorrectionsAndClearsOnReset() async {
        let clock = Mutex(now)
        let key = ProviderAccount.builtIn(for: .codex).key
        let provider = StubProvider(
            id: .codex, displayName: "Codex",
            snapshot: .stale(for: .codex, reason: .transient("Fixture timeout"))
        )
        let store = UsageStore(
            providers: [provider], preferences: .init(defaults: DemoMemoryDefaults()),
            accountStorage: DemoAccountStorage(), now: { clock.withLock { $0 } }
        )
        func lastAttempt() -> Date? {
            AgentPaceReport.entries(store.agentPaceInput(now: clock.withLock { $0 }), provider: .codex)
                .first?.detail?.lastAttemptAt
        }
        await store.refreshAccount(key)
        #expect(lastAttempt() == now)

        // Recomputing the wake after a clock correction clamps the cadence record.
        let earlier = now.addingTimeInterval(-3600)
        clock.withLock { $0 = earlier }
        _ = store.scheduler.wakeDelay()
        #expect(lastAttempt() == now)

        store.invalidateUsageForAccountReset(key)
        #expect(lastAttempt() == nil)
        await store.refreshAccount(key)
        #expect(lastAttempt() == earlier)
    }

    @MainActor
    @Test func lastSuccessSurvivesExpiryAndContinuingFailureUntilResetOrRelaunch() async throws {
        let key = ProviderAccount.builtIn(for: .codex).key
        let captured = now.addingTimeInterval(-3600)
        let cache = UsageContinuityCache(defaults: DemoMemoryDefaults())
        let live = UsageSnapshot.live(.codex, windows: [
            .init(kind: .weekly, utilization: 25, resetsAt: now.addingTimeInterval(-1))
        ], at: captured)
        let failure = UsageSnapshot.stale(for: .codex, reason: .transient("Fixture timeout"))
        let provider = MutableStubProvider(id: .codex, displayName: "Codex", snapshot: live)
        func makeStore() -> UsageStore {
            UsageStore(providers: [provider], preferences: .init(defaults: DemoMemoryDefaults()),
                       accountStorage: DemoAccountStorage(), continuityCache: cache, now: { now })
        }
        func detail(_ store: UsageStore) throws -> AgentPaceDetail {
            let entry = try #require(AgentPaceReport.entries(store.agentPaceInput(now: now), provider: .codex).first)
            #expect(entry.unreadable == .unavailable)
            return try #require(entry.detail)
        }

        let store = makeStore()
        await store.refreshAccount(key)
        provider.set(failure)
        await store.refreshAccount(key)
        #expect(store.snapshot(for: key).windows.isEmpty)
        #expect(try detail(store).lastSuccessAt == captured)
        await store.refreshAccount(key)
        #expect(try detail(store).lastSuccessAt == captured)

        let relaunched = makeStore()
        await relaunched.refreshAccount(key)
        #expect(try detail(relaunched).lastSuccessAt == nil)
        #expect(try detail(relaunched).lastAttemptAt == now)

        store.invalidateUsageForAccountReset(key)
        #expect(try detail(store).lastSuccessAt == nil)
    }

    @MainActor
    @Test func legacyAntigravityObservationWithoutSourceDoesNotFollowAT3Reading() throws {
        let key = ProviderAccount.builtIn(for: .antigravity).key
        let captured = now.addingTimeInterval(-3600)
        let defaults = DemoMemoryDefaults()
        let cache = UsageContinuityCache(defaults: defaults)
        let old = UsageSnapshot(providerID: .antigravity, windows: [
            .init(kind: .other("Other weekly"), utilization: 50, resetsAt: .distantFuture),
        ], planLabel: nil, capturedAt: captured, freshness: .live)
        cache.save(old, for: key)
        let storageKey = "usageContinuitySnapshots.v2"
        let data = try #require(defaults.data(forKey: storageKey))
        var envelope = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var records = try #require(envelope["records"] as? [[String: Any]])
        records[0]["observation"] = ["account": captured.timeIntervalSinceReferenceDate,
                                     "claudeGPT": captured.timeIntervalSinceReferenceDate]
        envelope["records"] = records
        defaults.set(try JSONSerialization.data(withJSONObject: envelope), forKey: storageKey)

        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setSurfaceEnabled(true, for: .antigravitySubscription)
        let source = AntigravitySignInTarget.t3Instance(T3Installation.instanceHash("fixture"))
        let reading = UsageSnapshot(providerID: .antigravity, windows: [
            .init(kind: .other("Gemini weekly"), utilization: 25, resetsAt: .distantFuture),
        ], planLabel: nil, capturedAt: now, freshness: .live, antigravitySource: source)
        let provider = StubProvider(id: .antigravity, displayName: "Antigravity", snapshot: reading)
        let store = UsageStore(providers: [provider], preferences: preferences, accountStorage: DemoAccountStorage(),
                               continuityCache: cache, now: { now })
        #expect(store.snapshot(for: key).windows.count == 1)
        #expect(store.schedulerMerge(key: key, result: .init(snapshot: reading), attachmentGeneration: 0))

        let entries = AgentPaceReport.entries(store.agentPaceInput(now: now), provider: .antigravity)
        let missing = try #require(entries.first { $0.pool == .claudeGPT })
        #expect(missing.home.contains("antigravity"))
        #expect(try #require(missing.detail).lastSuccessAt == nil)
    }

    @MainActor
    @Test func firstFailedSystemAntigravityReadDoesNotReportExpiredT3Observation() async throws {
        let key = ProviderAccount.builtIn(for: .antigravity).key
        let captured = now.addingTimeInterval(-3600)
        let source = AntigravitySignInTarget.t3Instance(T3Installation.instanceHash("fixture"))
        let reading = UsageSnapshot(providerID: .antigravity, windows: [
            .init(kind: .other("Gemini weekly"), utilization: 25, resetsAt: now.addingTimeInterval(-1)),
        ], planLabel: nil, capturedAt: captured, freshness: .live, antigravitySource: source)
        let signOut = UsageSnapshot.stale(for: .antigravity, reason: .providerSetup(.antigravitySignedOut))
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setSurfaceEnabled(true, for: .antigravitySubscription)
        let provider = StubProvider(id: .antigravity, displayName: "Antigravity", snapshot: signOut)
        let store = UsageStore(providers: [provider], preferences: preferences,
                               accountStorage: DemoAccountStorage(), now: { now })
        #expect(store.schedulerMerge(key: key, result: .init(snapshot: reading), attachmentGeneration: 0))
        let transient = UsageSnapshot.stale(for: .antigravity, reason: .transient("Fixture timeout"))
        #expect(store.schedulerMerge(key: key, result: .init(snapshot: transient).withProbeTarget(.antigravity(source)),
                                     attachmentGeneration: 0))
        #expect(store.snapshot(for: key).windows.isEmpty)
        let beforeSwitch = try #require(AgentPaceReport.entries(store.agentPaceInput(now: now), provider: .antigravity).first)
        #expect(try #require(beforeSwitch.detail).lastSuccessAt == captured)

        await store.refreshAccount(key)
        let switched = try #require(AgentPaceReport.entries(store.agentPaceInput(now: now), provider: .antigravity).first)
        #expect(switched.home == "~/.gemini")
        #expect(switched.unreadable == .signedOut)
        #expect(try #require(switched.detail).lastSuccessAt == nil)
    }

    @MainActor
    @Test func firstFailedT3AntigravityReadDoesNotReportExpiredSystemObservation() async throws {
        let account = ProviderAccount.builtIn(for: .antigravity)
        let reading = UsageSnapshot(providerID: .antigravity, windows: [
            .init(kind: .other("Gemini weekly"), utilization: 25, resetsAt: now.addingTimeInterval(-1)),
        ], planLabel: nil, capturedAt: now.addingTimeInterval(-3600), freshness: .live, antigravitySource: .system)
        let failure = UsageSnapshot.stale(for: .antigravity, reason: .providerSetup(.antigravityT3SignInUnverified))
        let provider = MutableStubProvider(id: .antigravity, displayName: "Antigravity", snapshot: reading)
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setSurfaceEnabled(true, for: .antigravitySubscription)
        let store = UsageStore(providers: [provider], preferences: preferences,
                               accountStorage: DemoAccountStorage(), now: { now })
        await store.refreshAccount(account.key)
        provider.set(failure)
        await store.refreshAccount(account.key)

        let entry = try #require(AgentPaceReport.entries(store.agentPaceInput(now: now), provider: .antigravity).first)
        #expect(entry.unreadable == .unavailable)
        #expect(entry.home == "unavailable")
        #expect(entry.detail?.code == "antigravity_t3_sign_in_unverified")
        #expect(entry.detail?.lastSuccessAt == nil)
    }

    @MainActor
    @Test func firstFailedGrokAgentReadDoesNotReportRetainedCursorObservation() async throws {
        let account = ProviderAccount.builtIn(for: .cursor)
        let reading = UsageSnapshot.live(.cursor, windows: [
            .init(kind: .billingPeriod(label: "Cursor Models", duration: 30 * 86_400), utilization: 25, resetsAt: now.addingTimeInterval(3600)),
        ], at: now.addingTimeInterval(-3600))
        let failure = UsageSnapshot.stale(for: .cursor, reason: .providerSetup(.grokAuthAbsent))
        let provider = MutableStubProvider(id: .cursor, displayName: "Agent CLI", snapshot: reading)
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setSurfaceEnabled(true, for: .grokSubscription)
        let store = UsageStore(providers: [provider], preferences: preferences,
                               accountStorage: DemoAccountStorage(), now: { now })
        await store.refreshAccount(account.key)
        provider.set(failure)
        await store.refreshAccount(account.key)

        #expect(store.snapshot(for: account.key).windows.count == 1)
        let entry = try #require(AgentPaceReport.entries(store.agentPaceInput(now: now), provider: .grok).first)
        #expect(entry.unreadable == .signedOut)
        #expect(entry.home == "~/.grok")
        #expect(entry.detail?.code == "grok_auth_absent")
        #expect(entry.detail?.lastSuccessAt == nil)
    }

    @MainActor
    @Test func unreadableSourceSwitchesUseOnlySuccessesForTheFailedHome() async throws {
        let t3 = T3Installation.instanceHash("fixture")
        let t3Home = T3Installation.antigravityDataDirectory(userHome: userHome, instanceHash: t3)
        let builtInCodex = userHome.appendingPathComponent(".codex")
        let attachedCodex = userHome.appendingPathComponent(".codex-t3/fixture")
        let ownedCodex = userHome.appendingPathComponent("accounts/codex/owned")
        let builtInClaude = userHome.appendingPathComponent(".claude")
        let ownedClaude = userHome.appendingPathComponent("accounts/claude/owned/config")
        let builtInGrok = userHome.appendingPathComponent(".grok")
        let ownedGrok = userHome.appendingPathComponent("accounts/grok/owned")
        let switches: [(ProviderID, UsageProbeTarget, UsageProbeTarget, FailureReason, String)] = [
            (.antigravity, .antigravity(.system), .antigravity(.t3Instance(t3)),
             .providerSetup(.antigravityT3SignInUnverified), AgentAccountHome.displayPath(t3Home, userHome: userHome)),
            (.antigravity, .antigravity(.t3Instance(t3)), .antigravity(.system),
             .providerSetup(.antigravityFormatChanged), "~/.gemini"),
            (.antigravity, .antigravity(.system), .antigravity(.t3Managed),
             .providerSetup(.antigravityManagedSourceUnavailable), "unavailable"),
            (.cursor, .cursorLegacy, .grokAgent, .decode("Fixture format change"), "~/.grok"),
            (.cursor, .grokAgent, .cursorLegacy, .providerSetup(.cursorTrustRequired), "~/.cursor"),
            (.codex, .home(builtInCodex), .home(attachedCodex), .providerSetup(.codexSignedOutInT3), "~/.codex-t3/fixture"),
            (.codex, .home(attachedCodex), .home(ownedCodex), .providerSetup(.codexHomeMissing), "~/accounts/codex/owned"),
            (.codex, .home(ownedCodex), .home(builtInCodex), .transient("Fixture timeout"), "~/.codex"),
            (.claude, .home(builtInClaude), .home(ownedClaude), .providerSetup(.claudeTrustRequired), "~/accounts/claude/owned/config"),
            (.claude, .home(ownedClaude), .home(builtInClaude), .scopeDenied("Fixture denial"), "~/.claude"),
            (.grok, .home(builtInGrok), .home(ownedGrok), .providerSetup(.grokUpdateRequired), "~/accounts/grok/owned"),
            (.grok, .home(ownedGrok), .home(builtInGrok), .providerSetup(.grokAuthAbsent), "~/.grok"),
        ]
        let exactSuccess = now.addingTimeInterval(-7200)
        let retainedSuccess = now.addingTimeInterval(-3600)
        let borrowed = BorrowedHomeEnvironment(scanT3: { .unreadable }, canonicalize: { _ in .failure(.unsupportedProvider) },
                                               userHome: userHome)
        for (providerID, old, target, reason, expectedHome) in switches {
            for seedExactHome in [false, true] {
                let key = ProviderAccount.builtIn(for: providerID).key
                let preferences = Preferences(defaults: DemoMemoryDefaults())
                preferences.setSurfaceEnabled(true, for: try #require(UsageSurface.subscription(for: providerID)))
                func reading(_ source: UsageProbeTarget, at date: Date) -> UsageProviderFetchResult {
                    let kind: WindowKind = switch (providerID, source) {
                    case (.antigravity, _): .other("Gemini weekly")
                    case (.cursor, .cursorLegacy): .billingPeriod(label: "Cursor Models", duration: 30 * 86_400)
                    default: .weekly
                    }
                    let antigravitySource: AntigravitySignInTarget? = if case .antigravity(let source) = source {
                        source
                    } else {
                        nil
                    }
                    let reading = UsageSnapshot(providerID: providerID, windows: [
                        .init(kind: kind, utilization: 25, resetsAt: now.addingTimeInterval(-1)),
                    ], planLabel: nil, capturedAt: date, freshness: .live, antigravitySource: antigravitySource)
                    return .init(snapshot: reading).withProbeTarget(source)
                }
                let provider = MutableCapabilityStubProvider(id: providerID, displayName: providerID.displayName,
                                                             result: reading(target, at: exactSuccess))
                let store = UsageStore(providers: [provider], preferences: preferences, accountStorage: DemoAccountStorage(),
                                       borrowedHomes: borrowed, now: { now })
                if seedExactHome { await store.refreshAccount(key) }
                provider.setResult(reading(old, at: retainedSuccess))
                await store.refreshAccount(key)
                provider.setResult(.init(snapshot: .stale(for: providerID, reason: reason)).withProbeTarget(target))
                await store.refreshAccount(key)

                let entry = try #require(AgentPaceReport.entries(store.agentPaceInput(now: now),
                                                                 provider: providerID.subscriptionCardID).first)
                #expect(entry.unreadable != nil, "\(providerID) \(reason)")
                #expect(entry.home == expectedHome, "\(providerID) \(reason)")
                #expect(entry.detail?.lastSuccessAt == (seedExactHome && expectedHome != "unavailable" ? exactSuccess : nil),
                        "\(providerID) \(reason)")
            }
        }
    }

    @MainActor
    @Test func unreadablePoolUsesTheFailedHomeAlongsideAReadableRetainedPool() async throws {
        let key = ProviderAccount.builtIn(for: .antigravity).key
        let t3 = T3Installation.instanceHash("fixture")
        let t3Source = AntigravitySignInTarget.t3Instance(t3)
        let t3Home = T3Installation.antigravityDataDirectory(userHome: userHome, instanceHash: t3)
        let gemini = UsageWindow(kind: .other("Gemini weekly"), utilization: 25, resetsAt: .distantFuture)
        let claudeGPT = UsageWindow(kind: .other("Other weekly"), utilization: 50, resetsAt: .distantFuture)
        let t3Date = now.addingTimeInterval(-3600)
        let t3Reading = UsageSnapshot(providerID: .antigravity, windows: [gemini, claudeGPT], planLabel: nil,
                                      capturedAt: t3Date, freshness: .live, antigravitySource: t3Source)
        let systemReading = UsageSnapshot(providerID: .antigravity, windows: [gemini], planLabel: nil,
                                          capturedAt: now, freshness: .live, antigravitySource: .system)
        let provider = MutableCapabilityStubProvider(id: .antigravity, displayName: "Antigravity",
                                                     result: .init(snapshot: t3Reading))
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setSurfaceEnabled(true, for: .antigravitySubscription)
        let borrowed = BorrowedHomeEnvironment(scanT3: { .unreadable }, canonicalize: { _ in .failure(.unsupportedProvider) },
                                               userHome: userHome)
        let store = UsageStore(providers: [provider], preferences: preferences, accountStorage: DemoAccountStorage(),
                               borrowedHomes: borrowed, now: { now })
        await store.refreshAccount(key)
        provider.setResult(.init(snapshot: systemReading))
        await store.refreshAccount(key)
        let failure = UsageSnapshot.stale(for: .antigravity, reason: .providerSetup(.antigravityFormatChanged))
        provider.setResult(.init(snapshot: failure).withProbeTarget(.antigravity(t3Source)))
        await store.refreshAccount(key)

        let entries = AgentPaceReport.entries(store.agentPaceInput(now: now), provider: .antigravity)
        let readable = try #require(entries.first { $0.pool == .gemini })
        #expect(readable.home == "~/.gemini")
        #expect(readable.observedAt == now)
        let unreadable = try #require(entries.first { $0.pool == .claudeGPT })
        #expect(unreadable.home == AgentAccountHome.displayPath(t3Home, userHome: userHome))
        #expect(unreadable.detail?.lastSuccessAt == t3Date)
    }

    @MainActor
    @Test func antigravityPoolObservationSurvivesPartialReadsButDoesNotCrossSources() async throws {
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setSurfaceEnabled(true, for: .antigravitySubscription)
        let captured = now.addingTimeInterval(-3600)
        let gemini = UsageWindow(kind: .other("Gemini weekly"), utilization: 25, resetsAt: .distantFuture)
        let claudeGPT = UsageWindow(kind: .other("Other weekly"), utilization: 50, resetsAt: .distantFuture)
        let both = UsageSnapshot(providerID: .antigravity, windows: [gemini, claudeGPT], planLabel: nil,
                                 capturedAt: captured, freshness: .live, antigravitySource: .system)
        let provider = MutableStubProvider(id: .antigravity, displayName: "Antigravity", snapshot: both)
        let store = UsageStore(providers: [provider], preferences: preferences,
                               accountStorage: DemoAccountStorage(), now: { now })
        let key = ProviderAccount.builtIn(for: .antigravity).key
        func readGemini(source: AntigravitySignInTarget) async throws -> AgentPaceDetail {
            provider.set(UsageSnapshot(providerID: .antigravity, windows: [gemini], planLabel: nil,
                                       capturedAt: now, freshness: .live, antigravitySource: source))
            await store.refreshAccount(key)
            let entries = AgentPaceReport.entries(store.agentPaceInput(now: now), provider: .antigravity)
            return try #require(entries.first { $0.pool == .claudeGPT }?.detail)
        }

        await store.refreshAccount(key)
        #expect(try await readGemini(source: .system).lastSuccessAt == captured)
        #expect(try await readGemini(source: .t3Instance(T3Installation.instanceHash("fixture"))).lastSuccessAt == nil)
        #expect(try await readGemini(source: .t3Managed).lastSuccessAt == nil)
    }

    @Test func providerErrorPayloadsNeverReachDetailMessages() throws {
        let body = "person@example.test sk-proj-fixture-token fixture-account-id"
        let failures: [FailureReason] = [.transient(body), .needsReauth(body), .scopeDenied(body), .decode(body), .notLoggedIn(body)]
        for failure in failures {
            let snapshot = UsageSnapshot.stale(for: .claude, reason: failure)
            let accounts = [input(snapshot)]
            let entries = AgentPaceReport.entries(.init(accounts: accounts, now: now), provider: nil)
            let message = try #require(entries.first?.detail?.message)
            #expect(!message.contains("@"))
            #expect(!message.contains("sk-"))
            #expect(!message.contains("fixture-account-id"))
        }
    }

    @MainActor
    @Test func claudeCapabilityFailureExplainsAnUnreadablePendingAccount() async {
        let provider = CapabilityStubProvider(
            id: .claude, accountID: .primary, displayName: "Claude",
            result: .init(snapshot: .pending(for: .claude), capability: .confirmedAbsent)
        )
        let store = UsageStore(providers: [provider], preferences: .init(defaults: DemoMemoryDefaults()),
                               accountStorage: DemoAccountStorage(), now: { now })
        await store.refreshAll()
        let entry = AgentPaceReport.entries(store.agentPaceInput(now: now), provider: .claude).first
        #expect(store.snapshot(for: .claude).freshness == .pending)
        #expect(entry?.unreadable == .unavailable)
        #expect(entry?.detail?.code == "claude_cli_missing")
        #expect(entry?.detail?.lastAttemptAt == now)
        #expect(entry?.detail?.lastSuccessAt == nil)
    }

    @Test func grokReportIncludesExactDetailAndVersionJSON() throws {
        let captured = now.addingTimeInterval(-3600)
        let snapshot = UsageSnapshot(providerID: .grok, windows: [], planLabel: nil, capturedAt: captured,
                                     freshness: .stale(.providerSetup(.grokUpdateRequired)))
        let account = input(snapshot, lastAttemptAt: now, lastSuccessByPool: [nil: captured])
        let entries = AgentPaceReport.entries(.init(accounts: [account], now: now), provider: .grok)
        let json = try AgentPaceReport.encodeAccounts(entries, bundleInfo: [
            "CFBundleShortVersionString": "1.5.16", "CFBundleVersion": "161",
        ])
        let expected = #"{"accounts":[{"account":"default","detail":{"code":"grok_update_required","last_attempt_at":"2027-01-15T08:00:00Z","last_success_at":"2027-01-15T07:00:00Z","message":"Pacemark tried `x.ai/billing` over ACP and checked `grok help usage`, finding that this CLI build supports neither billing nor `grok usage --json`. This is a local CLI compatibility issue, so run `grok update` for a build with `grok usage`, or run `grok update --channel unified` if the legacy CLI stays on its old channel."},"home":"~/.fixture","provider":"grok","unreadable":"unavailable"}],"pacemark":{"build":"161","version":"1.5.16"}}"#
        #expect(String(decoding: json, as: UTF8.self) == expected)
    }

    @MainActor
    @Test func onlyTransientContinuityExportsRetainedQuota() async throws {
        let key = ProviderAccount.builtIn(for: .codex).key
        let captured = now.addingTimeInterval(-600)
        let reading = UsageSnapshot(providerID: .codex, windows: [
            .init(kind: .weekly, utilization: 25, resetsAt: now.addingTimeInterval(86_400))
        ], planLabel: nil, capturedAt: captured, freshness: .live)
        let signOut = UsageSnapshot.stale(for: .codex, reason: .providerSetup(.codexAuthAbsent))
        let provider = StubProvider(id: .codex, displayName: "Codex", snapshot: signOut)
        let store = UsageStore(providers: [provider], preferences: .init(defaults: DemoMemoryDefaults()),
                               accountStorage: DemoAccountStorage(), now: { now })
        func merge(_ snapshot: UsageSnapshot) {
            #expect(store.schedulerMerge(key: key, result: .init(snapshot: snapshot), attachmentGeneration: 0))
        }
        merge(reading)
        merge(.stale(for: .codex, reason: .transient("Fixture timeout")))
        let retained = AgentPaceReport.entries(store.agentPaceInput(now: now), provider: .codex)
        #expect(retained.first?.main?.usedPercent == 25)
        #expect(retained.first?.observedAt == captured)

        // Exercise the real attempt timestamp through UsageStore+AgentPace.
        await store.refreshAccount(key)
        #expect(store.snapshot(for: key).windows.first?.utilization == 25)
        let signedOut = AgentPaceReport.entries(store.agentPaceInput(now: now), provider: .codex)
        let encoded = try #require(objects(signedOut).first)
        #expect(Set(encoded.keys) == ["provider", "account", "home", "unreadable", "detail"])
        #expect(encoded["unreadable"] as? String == "signed_out")
        #expect(signedOut.first?.detail?.lastAttemptAt == now)
        #expect(signedOut.first?.detail?.lastSuccessAt == captured)
    }

    @Test func theOldestEmittedObservationWinsAndAnOmittedWindowDoesNotCount() {
        let previous = now.addingTimeInterval(-1800)
        let weekly = UsageWindow(kind: .weekly, utilization: 10, resetsAt: now.addingTimeInterval(86_400))
        let fable = UsageWindow(kind: .other("Weekly (Fable)"), utilization: 30,
                                resetsAt: now.addingTimeInterval(86_400), freshness: .stale(observedAt: previous))
        let quiet = UsageWindow(kind: .fiveHour, utilization: 0, resetsAt: now.addingTimeInterval(3600),
                                observedAt: now.addingTimeInterval(-3600))
        let snapshot = UsageSnapshot(providerID: .claude, windows: [weekly, fable, quiet], planLabel: nil,
                                     capturedAt: now, freshness: .live)
        let entry = AgentPaceReport.entries(.init(accounts: [input(snapshot)], now: now), provider: .claude).first
        #expect(entry?.main?.usedPercent == 10)
        #expect(entry?.fable?.usedPercent == 30)
        #expect(entry?.fiveHour == nil)
        #expect(entry?.observedAt == previous)
    }

    @Test(arguments: [true, false])
    func aliasesWithTheSameOrUnknownIdentityShareTheirBestWindow(verified: Bool) throws {
        let captured = now.addingTimeInterval(-3600)
        let reset = now.addingTimeInterval(5 * 86_400)
        let older = UsageSnapshot(providerID: .grok, windows: [
            .init(kind: .weekly, utilization: 100, resetsAt: reset)
        ], planLabel: nil, capturedAt: captured, freshness: .live,
           identity: AccountIdentity.grokBuild(userID: "fixture").map(AccountIdentityOutcome.known))
        let newer = UsageSnapshot(providerID: .cursor, windows: [
            .init(kind: OpenCodeProvider.monthlyKind, utilization: 20, resetsAt: reset)
        ], planLabel: nil, capturedAt: now, freshness: .live,
           identity: verified ? AccountIdentity.grokBuild(userID: "fixture", source: .cursor).map(AccountIdentityOutcome.known) : nil)
        let entries = AgentPaceReport.entries(.init(accounts: [input(newer), input(older)], now: now), provider: .grok)
        let entry = try #require(entries.first)
        #expect(entries.count == 1)
        #expect(entry.main?.period == .weekly)
        #expect(entry.main?.exhaustedUntil == reset)
        #expect(entry.observedAt == captured)
    }

    @Test func eachProviderHomeAndPoolAppearsOnlyOnce() {
        let codex = UsageSnapshot.pending(for: .codex)
        let antigravity = UsageSnapshot(providerID: .antigravity, windows: [
            .init(kind: AntigravityProvider.windowKind(.gemini, .weekly), utilization: 0,
                  resetSchedule: .unresolved(.elapsed))
        ], planLabel: nil, capturedAt: now, freshness: .live)
        let entries = AgentPaceReport.entries(
            .init(accounts: [codex, codex, antigravity, antigravity].map { input($0) }, now: now), provider: nil
        )
        let keys = entries.map { "\($0.provider)|\($0.home)|\($0.pool?.rawValue ?? "")" }
        #expect(entries.count == 3)
        #expect(Set(keys).count == entries.count)
    }

    @Test func continuityRoundTripsADeclaredCodexWindowAndReadsOlderRecords() throws {
        let cache = UsageContinuityCache(defaults: DemoMemoryDefaults())
        let key = ProviderAccount.builtIn(for: .codex).key
        let duration: TimeInterval = 14 * 86_400
        let limit = CodexLimitWindow(usedPercent: 34, windowSeconds: duration,
                                     resetsAt: now.addingTimeInterval(86_400))
        let windows = CodexWindowMapping.windows([.init(label: nil, primary: limit, secondary: nil)])
        let original = UsageSnapshot(providerID: .codex, windows: windows, planLabel: nil,
                                     capturedAt: now, freshness: .live)
        func report(_ reading: UsageSnapshot) -> AgentPaceEntry? {
            AgentPaceReport.entries(.init(accounts: [input(reading)], now: now), provider: .codex).first
        }
        cache.save(original, for: key)
        let restored = try #require(cache.load()[key])
        #expect(restored.windows.first?.declaredDuration == duration)
        #expect(report(original)?.main?.usedPercent == 34)
        #expect(report(restored) == report(original))

        let oldRecord = try #require(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(StoredSnapshot(key: key, snapshot: original))) as? [String: Any])
        var oldWindows = try #require(oldRecord["windows"] as? [[String: Any]])
        oldWindows[0].removeValue(forKey: "declaredDuration")
        var wire = oldRecord
        wire["windows"] = oldWindows
        let old = try JSONDecoder().decode(StoredSnapshot.self, from: JSONSerialization.data(withJSONObject: wire))
        #expect(old.snapshot?.windows.first?.declaredDuration == nil)
    }

    @MainActor
    @Test(arguments: [AntigravitySignInTarget?.some(.system), .some(.t3Instance(T3Installation.instanceHash("fixture"))), nil])
    func antigravityKeepsTrackedAccountThroughTransientMergeAndRelaunch(source: AntigravitySignInTarget?) throws {
        let home = userHome
        let borrowed = BorrowedHomeEnvironment(scanT3: { .unreadable }, canonicalize: { _ in .failure(.unsupportedProvider) },
                                               userHome: home)
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setSurfaceEnabled(true, for: .antigravitySubscription)
        preferences.antigravitySourcePreference = source == .system ? .t3Managed : .systemCLI
        let cache = UsageContinuityCache(defaults: DemoMemoryDefaults())
        let reading = UsageSnapshot(providerID: .antigravity, windows: [
            .init(kind: AntigravityProvider.windowKind(.gemini, .weekly), utilization: 25,
                  resetsAt: now.addingTimeInterval(86_400))
        ], planLabel: nil, capturedAt: now, freshness: .live, antigravitySource: source)
        let provider = StubProvider(id: .antigravity, displayName: "Antigravity", snapshot: reading)
        func store() -> UsageStore {
            UsageStore(providers: [provider], preferences: preferences, accountStorage: DemoAccountStorage(),
                       borrowedHomes: borrowed, continuityCache: cache, now: { now })
        }
        let first = store()
        let key = ProviderAccount.builtIn(for: .antigravity).key
        #expect(first.schedulerMerge(key: key, result: .init(snapshot: reading), attachmentGeneration: 0))
        #expect(first.schedulerMerge(key: key, result: .init(snapshot: .stale(for: .antigravity, reason: .transient("Fixture timeout"))),
                                     attachmentGeneration: 0))
        let expected: URL? = switch source {
        case .system: home.appendingPathComponent(".gemini", isDirectory: true)
        case .t3Instance(let hash): T3Installation.antigravityDataDirectory(userHome: home, instanceHash: hash)
        case .t3Managed, nil: nil
        }
        for phase in [first, store()] {
            let input = phase.agentPaceInput(now: now)
            let tracked = try #require(input.trackedHomes.first { $0.provider == .antigravity })
            #expect(tracked.homeURL == expected)
            let entries = AgentPaceReport.entries(input, provider: .antigravity)
            #expect(entries.first { $0.pool == .gemini }?.home == (expected.map { AgentAccountHome.displayPath($0, userHome: home) } ?? "unavailable"))
            #expect(entries.first { $0.pool == .gemini }?.observedAt == now)
        }
    }

    @Test func accountLabelsAndHomesUseOnlyExplicitSafeNamesAndConfiguredPaths() throws {
        let supportPath = "Library/Application Support/\(AccountStorage.sharedSupportFolder)/Accounts"
        let base = userHome.appendingPathComponent(supportPath)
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
            (owned, "~/\(supportPath)/claude/owned/config"),
            (.init(id: AccountID("other"), providerID: .grok, label: ""),
             "~/\(supportPath)/grok/other"),
            (.init(id: AccountID("other"), providerID: .opencode, label: ""),
             "~/\(supportPath)/opencode/other/config/opencode"),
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
        let schema = try #require(JSONSerialization.jsonObject(with: AgentPaceTool.outputSchemaJSON) as? [String: Any])
        #expect(schema["required"] as? [String] == ["accounts", "pacemark"])
        let fields = try #require(schema["properties"] as? [String: Any])
        let accounts = try #require(fields["accounts"] as? [String: Any])
        let item = try #require(accounts["items"] as? [String: Any])
        #expect(item["dependentRequired"] as? [String: [String]] == ["unreadable": ["detail"], "detail": ["unreadable"]])
        let properties = try #require(item["properties"] as? [String: Any])
        let detail = try #require(properties["detail"] as? [String: Any])
        #expect(detail["required"] as? [String] == ["code", "message"])
        let empty = try AgentPaceReport.encodeAccounts([], bundleInfo: [:])
        #expect(String(decoding: empty, as: UTF8.self) == #"{"accounts":[],"pacemark":{"build":"unknown","version":"unknown"}}"#)
    }

    private func input(
        _ snapshot: UsageSnapshot, label: String = "", home: URL? = nil, lastAttemptAt: Date? = nil,
        lastSuccessByPool: [AgentPool?: Date] = [:]
    ) -> AgentPaceAccountInput {
        .init(account: .builtIn(for: snapshot.providerID), userLabel: label, ordinal: 2,
              homeURL: home ?? userHome.appendingPathComponent(".fixture"), userHome: userHome,
              snapshot: snapshot, lastAttemptAt: lastAttemptAt, lastSuccessByPool: lastSuccessByPool)
    }

    private func objects(_ entries: [AgentPaceEntry]) throws -> [[String: Any]] {
        let data = try AgentPaceReport.encodeAccounts(entries)
        let report = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(report["accounts"] as? [[String: Any]])
    }
}
