import Foundation
import Testing
@testable import PacemarkCore

struct AgentWindowRolesTests {
    private let now = Date(timeIntervalSince1970: 1_794_502_800)

    @Test(arguments: [true, false])
    func claudeKeepsFableSeparateFromAllModels(hasFable: Bool) {
        let reset = now.addingTimeInterval(6 * 86_400)
        let text = """
            Current session: 6% used · resets Jul 31 at 5:20pm (America/Los_Angeles)
            Current week (all models): 14% used · resets Aug 6 at 10am (America/Los_Angeles)
            Current week (Sonnet): 99% used · resets Aug 6 at 10am (America/Los_Angeles)
            """
        let fable = "Current week (Fable): 15% used · resets Aug 6 at 10am (America/Los_Angeles)"
        let windows = ClaudeUsageParser.parse(hasFable ? text + "\n" + fable : text).map {
            UsageWindow(kind: $0.kind, utilization: $0.percentUsed, resetsAt: reset)
        }
        let entry = report(.claude, windows: windows).first
        #expect(entry?.main?.period == .weekly)
        #expect(entry?.main?.usedPercent == 14)
        #expect(entry?.main?.pace == 0.98)
        #expect(entry?.fable?.usedPercent == (hasFable ? 15 : nil))
        #expect(entry?.fable?.pace == (hasFable ? 1.06 : nil))
        let partial = report(.claude, windows: windows.filter { $0.kind != .weekly }).first
        #expect(partial?.main == nil)
        #expect(partial?.fable == entry?.fable)
    }

    @Test func codexSkipsModelCountersAndCanLackAMainWindow() {
        let reset = now.addingTimeInterval(3600)
        let fiveHour = CodexLimitWindow(usedPercent: 44, windowSeconds: 18_000, resetsAt: reset)
        let weekly = CodexLimitWindow(usedPercent: 15, windowSeconds: 604_800, resetsAt: reset)
        let spark = CodexLimitWindow(usedPercent: 100, windowSeconds: 604_800, resetsAt: reset)
        let sparkBucket = CodexLimitBucket(label: "GPT-5.3-Codex-Spark", primary: fiveHour, secondary: spark)
        let windows = CodexWindowMapping.windows([.init(label: nil, primary: fiveHour, secondary: weekly),
                                                 sparkBucket])
        #expect(report(.codex, windows: windows).first?.main?.usedPercent == 15)
        let shortOnly = CodexWindowMapping.windows([.init(label: nil, primary: fiveHour, secondary: nil), sparkBucket])
        let entry = report(.codex, windows: shortOnly).first
        #expect(entry?.main == nil)
        #expect(entry?.observedAt == now)
        #expect(entry?.unreadable == nil)
    }

    @Test func grokKeepsWeeklyMonthlyAndUnknownBillingPeriods() async throws {
        let weeklyURL = try #require(Bundle.module.url(forResource: "grok-billing", withExtension: "json"))
        let weeklyData = try Data(contentsOf: weeklyURL)
        let monthlyData = Data("""
            {"config":{"creditUsagePercent":42.5,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_MONTHLY",
            "start":"2026-07-01T00:00:00Z","end":"2026-08-01T00:00:00Z"}}}
            """.utf8)
        let legacyData = Data("""
            {"config":{"monthlyLimit":{"val":"2000"},"used":{"val":500},
            "billingPeriodStart":"2026-07-01T00:00:00Z","billingPeriodEnd":"2026-08-01T00:00:00Z"}}
            """.utf8)
        let observed = try #require(DateParsing.iso8601("2026-07-30T12:00:00Z"))
        let periods: [AgentPacePeriod?] = [.weekly, .monthly, nil]
        for (data, period) in zip([weeklyData, monthlyData, legacyData], periods) {
            let source = MockGrokSource(result: .payload(data, transport: .stdio))
            let snapshot = await GrokProvider(source: source, now: { observed }).fetchSnapshot()
            let entry = try #require(paceEntries(snapshot, now: observed).first)
            let main = try #require(entry.main)
            #expect(main.period == period)
            if period == nil {
                #expect(main.usedPercent == 25)
                #expect(main.pace == nil)
            }
        }
    }

    @Test(arguments: [true, false])
    func cursorSelectsMostUsedPoolAndFiltersAsGrok(monthly: Bool) async throws {
        let url = try #require(Bundle.module.url(forResource: "cursor-usage", withExtension: "txt"))
        let text = try String(contentsOf: url, encoding: .utf8)
        let panel = monthly ? text : text.replacingOccurrences(of: "Monthly plan and on-demand usage\n", with: "")
        let observed = try #require(DateParsing.iso8601("2026-08-20T12:00:00Z"))
        let snapshot = await CursorProvider(source: CursorPanel(text: panel), now: { observed }).fetchSnapshot()
        let entry = try #require(paceEntries(snapshot, now: observed, provider: .grok).first)
        #expect(entry.provider == "grok")
        #expect(entry.main?.usedPercent == 3)
        #expect(entry.main?.period == (monthly ? .monthly : nil))
        if !monthly { #expect(entry.main?.pace == nil) }
    }

    @Test func copilotUsesItsMonthlyAllowance() {
        let monthly = BillingPeriodWindowClassifier.kind(periodType: "monthly", durationSeconds: 31 * 86_400)
        let window = UsageWindow(kind: monthly, utilization: 40, resetsAt: now.addingTimeInterval(10 * 86_400))
        #expect(report(.copilot, windows: [window]).first?.main?.period == .monthly)
    }

    @Test func openCodeGoRanksBothLongWindowsAndSuppressesRollingForecasts() async throws {
        let url = try #require(Bundle.module.url(forResource: "opencode-go-real", withExtension: "stdout"))
        let envelope = try JSONDecoder().decode(OpenCodeUsageEnvelopeDTO.self, from: Data(contentsOf: url))
        let usage = try #require(envelope.data?.go?.usage)
        let weekly = OpenCodeGoWindow(percentUsed: 80, isLimited: false, resetsAt: usage.weekly.resetsAt)
        let monthly = OpenCodeGoWindow(percentUsed: 5, isLimited: false,
                                       resetsAt: usage.monthly.resetsAt.addingTimeInterval(-15 * 86_400))
        let rolling = OpenCodeGoWindow(percentUsed: 90, isLimited: false, resetsAt: now.addingTimeInterval(3600))
        let source = OpenCodeFixture(capture: .goUsage(.init(rolling: rolling, weekly: weekly, monthly: monthly)))
        let snapshot = await OpenCodeProvider(source: source, home: .builtIn, now: { now }).fetchSnapshot()
        let entry = try #require(paceEntries(snapshot, now: now).first)
        #expect(entry.main?.period == .weekly)
        #expect(entry.fiveHour == nil)

        let alternate = OpenCodeFixture(capture: .goUsage(.init(
            rolling: .init(percentUsed: 100, isLimited: true, resetsAt: rolling.resetsAt),
            weekly: .init(percentUsed: 5, isLimited: false, resetsAt: weekly.resetsAt),
            monthly: .init(percentUsed: 80, isLimited: false, resetsAt: monthly.resetsAt)
        )))
        let alternateSnapshot = await OpenCodeProvider(source: alternate, home: .builtIn, now: { now }).fetchSnapshot()
        let alternateEntry = try #require(paceEntries(alternateSnapshot, now: now).first)
        #expect(alternateEntry.main?.period == .monthly)
        #expect(alternateEntry.fiveHour == .exhausted(until: rolling.resetsAt))
    }

    @Test func highestPaceWinsThenExhaustionThenLength() {
        let weekly = UsageWindow(kind: .weekly, utilization: 10, resetSchedule: .unresolved(.absent))
        let exhausted = UsageWindow(kind: .weekly, utilization: 100, resetsAt: now.addingTimeInterval(86_400))
        let monthly = UsageWindow(kind: OpenCodeProvider.monthlyKind, utilization: 1,
                                  resetSchedule: .unresolved(.absent))
        let paced = UsageWindow(kind: OpenCodeProvider.monthlyKind, utilization: 10,
                                resetsAt: now.addingTimeInterval(15 * 86_400))
        #expect(report(.opencode, windows: [weekly, monthly]).first?.main?.period == .monthly)
        #expect(report(.opencode, windows: [exhausted, monthly]).first?.main?.period == .weekly)
        #expect(report(.opencode, windows: [exhausted, paced]).first?.main?.period == .weekly)
        let expired = UsageWindow(kind: .weekly, utilization: 100, resetsAt: now)
        #expect(report(.opencode, windows: [expired, paced]).first?.main?.period == .monthly)
    }

    @Test func longWindowRankingUsesUnroundedPace() {
        let weekly = UsageWindow(kind: .weekly, utilization: 50.02,
                                 resetsAt: now.addingTimeInterval(3.5 * 86_400))
        let monthly = UsageWindow(kind: OpenCodeProvider.monthlyKind, utilization: 50.01,
                                  resetsAt: now.addingTimeInterval(15 * 86_400))
        let entry = report(.opencode, windows: [weekly, monthly]).first
        #expect(entry?.main?.period == .weekly)
        #expect(entry?.main?.pace == 1)
    }

    @Test func restoredOpenCodeFiveHourStillSuppressesRollingForecasts() throws {
        let rolling = UsageWindow(kind: .fiveHour, utilization: 90,
                                  resetSchedule: .scheduled(now.addingTimeInterval(3600)), behavior: .rolling)
        let restored = try #require(StoredWindow(rolling).usageWindow)
        #expect(restored.behavior == .scheduled)
        #expect(AgentPaceMath.fiveHour(window: restored, capturedAt: now, now: now) != nil)
        #expect(report(.opencode, windows: [restored]).first?.fiveHour == nil)
    }

    @Test func antigravityKeepsBothPoolsIncludingAnUnusedPool() throws {
        let url = try #require(Bundle.module.url(forResource: "antigravity-usage-live", withExtension: "stdout"))
        let stdout = try Data(contentsOf: url)
        let output = AntigravityRunOutput(exitCode: 0, stdout: stdout, overflowed: false, timedOut: false)
        guard case .usage(let usage) = AntigravityUsageClassifier.classifyUsage(output) else {
            Issue.record("Expected the live Antigravity fixture to contain usage")
            return
        }
        let windows = AntigravityProvider.windows(for: usage.buckets)
        let bothActive = report(.antigravity, windows: windows, now: now.addingTimeInterval(5 * 86_400))
        #expect(bothActive.map(\.pool) == [.gemini, .claudeGPT])
        #expect(bothActive[1].main?.resetsInHours != nil)
        let geminiOnly = AntigravityProvider.windows(for: usage.buckets.filter { $0.pool == .gemini })
        let missing = try #require(report(.antigravity, windows: geminiOnly).first { $0.pool == .claudeGPT })
        #expect(missing.unreadable == .unavailable)
        #expect(missing.detail?.code == "pool_missing")
        #expect(missing.detail?.message.contains("Claude and GPT") == true)
        #expect(missing.detail?.lastSuccessAt == nil)
        #expect(bothActive.allSatisfy { $0.detail == nil })
        #expect(missing.observedAt == nil)
        #expect(missing.main == nil)

        let oldCapture = now.addingTimeInterval(-3600)
        let expired = try #require(windows.first { AntigravityRowLabels.parse($0.kind)?.pool == .other })
            .withFreshness(.unavailable(since: now), observedAt: oldCapture)
        let retained = report(.antigravity, windows: geminiOnly + [expired]).first { $0.pool == .claudeGPT }
        #expect(retained?.detail?.lastSuccessAt == nil)
        let attributed = report(.antigravity, windows: geminiOnly + [expired], lastSuccessByPool: [.claudeGPT: oldCapture])
        #expect(attributed.first { $0.pool == .claudeGPT }?.detail?.lastSuccessAt == oldCapture)

        let afterReset = try #require(DateParsing.iso8601("2026-11-24T01:00:00Z"))
        let unused = report(.antigravity, windows: windows, now: afterReset)
        #expect(unused[1].main == .init(period: .weekly, pace: nil, usedPercent: 0,
                                      resetsInHours: nil, exhaustedUntil: nil))
    }

    private func report(
        _ provider: ProviderID, windows: [UsageWindow], now date: Date? = nil, lastSuccessByPool: [AgentPool?: Date] = [:]
    ) -> [AgentPaceEntry] {
        let observed = date ?? now
        let snapshot = UsageSnapshot(providerID: provider, windows: windows, planLabel: nil,
                                     capturedAt: observed, freshness: .live)
        return paceEntries(snapshot, now: observed, lastSuccessByPool: lastSuccessByPool)
    }

    private struct CursorPanel: CursorUsageSource {
        let text: String
        func capturePanel() async -> CursorPanelResult { .panel(text) }
    }

    private struct OpenCodeFixture: OpenCodeUsageSource {
        let capture: OpenCodeCapture
        func capture(home: OpenCodeAccountHome) async -> OpenCodeCapture { capture }
    }
}

private func paceEntries(
    _ snapshot: UsageSnapshot, now: Date, provider: ProviderID? = nil, lastSuccessByPool: [AgentPool?: Date] = [:]
) -> [AgentPaceEntry] {
    let userHome = URL(fileURLWithPath: "/fake-home")
    let account = AgentPaceAccountInput(account: .builtIn(for: snapshot.providerID), userLabel: "", ordinal: 1,
                                        homeURL: userHome, userHome: userHome, snapshot: snapshot,
                                        lastSuccessByPool: lastSuccessByPool)
    return AgentPaceReport.entries(.init(accounts: [account], now: now), provider: provider)
}
