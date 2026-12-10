import Foundation
import Testing
@testable import PacemarkCore

/// Assertions over the same replay share its immutable timeline. The determinism test
/// compares it with a separate replay that does not use this cache.
@MainActor
private enum ReplayFixtures {
    static var timelines: [PaceReplayScenario: Task<PaceReplayTimeline, Never>] = [:]

    static func timeline(_ scenario: PaceReplayScenario) async -> PaceReplayTimeline {
        if let existing = timelines[scenario] { return await existing.value }
        let task = Task { await PaceReplay.run(scenario) }
        timelines[scenario] = task
        return await task.value
    }
}

/// P3/P4 R13.1: the replay scenarios double as tests of the recorder, the ownership path and
/// the tier machine together, through a real `UsageStore` merge.
@MainActor
struct PaceReplayTests {
    func decisions(_ timeline: PaceReplayTimeline, series: String? = nil) -> [PaceCoachDecision] {
        timeline.decisions.filter { series == nil || $0.series == series }.map(\.decision)
    }

    func gates(_ timeline: PaceReplayTimeline) -> [PaceCoachMoment] {
        decisions(timeline).compactMap { if case .gateOpened(let moment, _) = $0 { moment } else { nil } }
    }

    func confirmations(_ timeline: PaceReplayTimeline) -> [PaceCoachTier] {
        decisions(timeline).compactMap { if case .confirmed(_, let to) = $0 { to } else { nil } }
    }

    @Test func everyScenarioRunsAndIsDeterministic() async {
        for scenario in PaceReplayScenario.allCases {
            let first = await ReplayFixtures.timeline(scenario)
            let second = await PaceReplay.run(scenario)
            #expect(first.text == second.text, "\(scenario.rawValue)")
            #expect(first.lines.first == "pace replay: \(scenario.rawValue)")
            #expect(!first.decisions.isEmpty, "\(scenario.rawValue)")
        }
    }

    @Test func fastThenRecoverWeek() async {
        let timeline = await ReplayFixtures.timeline(.fastThenRecoverWeek)
        #expect(confirmations(timeline) == [.yellow(.fast), .red(.fast), .yellow(.fast), .green])
        #expect(gates(timeline) == [.usingVeryFast])
    }

    @Test func boundaryHover() async {
        let timeline = await ReplayFixtures.timeline(.boundaryHover)
        let all = decisions(timeline)
        #expect(all.contains(.candidateDropped(.yellow(.fast), reason: .superseded)))
        #expect(all.filter { if case .heldByHysteresis = $0 { true } else { false } }.count == 4)
        #expect(all.contains(.rebaselined(.yellow(.fast))))
        #expect(confirmations(timeline) == [.yellow(.fast), .green, .yellow(.fast), .green, .green, .yellow(.fast)])
    }

    @Test func idleAccount() async {
        let timeline = await ReplayFixtures.timeline(.idleAccount)
        #expect(confirmations(timeline) == [.yellow(.slow), .red(.slow)])
        #expect(gates(timeline) == [.usingVerySlowly])
        #expect(timeline.banners.map(\.content.calloutText) == ["Weekly: 100% left, half the week gone"])
        #expect(decisions(timeline).contains(.cycleEnded(start: .unknown, lastTier: .red(.slow), exhaustionObserved: false)))
    }

    @Test func gapOverSleep() async {
        let timeline = await ReplayFixtures.timeline(.gapOverSleep)
        #expect(decisions(timeline).contains(.candidateDropped(.yellow(.fast), reason: .continuity)))
        #expect(timeline.lines.contains { $0.hasSuffix("-- failed poll: 0 observations recorded") })
        #expect(confirmations(timeline) == [.yellow(.fast)])
        // Plateaus split at both gaps, each with its own poll count.
        #expect(timeline.lines.contains { $0.contains("polls per sub-span [2,1,2g,2,2,1,1g]") })
    }

    @Test func fiveHourWindow() async {
        let timeline = await ReplayFixtures.timeline(.fiveHourWindow)
        #expect(gates(timeline) == [.usingVeryFast])
        #expect(decisions(timeline).contains(.exhaustionObserved))
        #expect(decisions(timeline).contains(.cycleEnded(start: .refill, lastTier: .green, exhaustionObserved: true)))
        #expect(timeline.lines.contains { $0.contains("previous cycle adjacent") })
    }

    @Test func openCodeRolling() async {
        let timeline = await ReplayFixtures.timeline(.openCodeRolling)
        let rolling = decisions(timeline, series: "key(opencode/primary) fiveHour")
        // R7 (fix round 3): a rolling window has no pace tier anywhere.
        #expect(!rolling.isEmpty)
        #expect(rolling.allSatisfy { $0 == .ineligible })
        #expect(Set(timeline.decisions.map(\.series)) == [
            "key(opencode/primary) fiveHour", "key(opencode/primary) weekly", "key(opencode/primary) billing:Monthly",
        ])
        let summary = timeline.lines.first { $0.contains("key(opencode/primary) fiveHour ·") }
        #expect(summary?.contains("rolling") == true)
        #expect(summary?.contains("non-monotone") == false)
    }

    @Test func accountSwitch() async {
        let timeline = await ReplayFixtures.timeline(.accountSwitch)
        #expect(Set(timeline.decisions.map(\.series)) == ["owner#1 weekly", "owner#2 weekly"])
        // A's tier state resumes: it baselines once, B baselines once.
        #expect(decisions(timeline).filter { if case .baselined = $0 { true } else { false } }.count == 2)
        #expect(timeline.lines.contains { $0.contains("now writes as owner#2") })
        #expect(timeline.lines.contains { $0.contains("now writes as owner#1") })
        #expect(timeline.lines.contains { $0.hasPrefix("  owner#1 weekly · 5 plateaus") })
    }

    @Test func correctionVsRefill() async {
        let timeline = await ReplayFixtures.timeline(.correctionVsRefill)
        let ends = decisions(timeline).compactMap { if case .cycleEnded(let start, _, _) = $0 { start } else { nil } }
        // Fix round 2 (H2): the correction (deadline +3 h, no drop) stays in the coach's cycle.
        #expect(ends == [.refill, .unknown])
    }

    // MARK: Fix round 1 scenarios (S5)

    @Test func slowBurnOpensW2AtHalfway() async {
        let timeline = await ReplayFixtures.timeline(.slowBurnW2)
        #expect(confirmations(timeline) == [.yellow(.slow), .red(.slow)])
        #expect(decisions(timeline).contains(.gateOpened(.usingVerySlowly, elapsed: 0.5)))
        #expect(timeline.banners.map(\.content.calloutText) == ["Weekly: 80% left, half the week gone"])
    }

    @Test func steadyOnPaceWeekBreaksEachMorningAndConfirmsNothing() async {
        let timeline = await ReplayFixtures.timeline(.steadyOnPaceWeek)
        #expect(confirmations(timeline).isEmpty)
        #expect(timeline.lines.filter { $0.contains("[history: after a gap]") }.count == 6)
        #expect(timeline.lines.contains { $0.contains("longest gap 9h 0m") })
        #expect(!timeline.lines.contains { $0.contains("non-monotone") })
    }

    /// P1 (fix round 2): the first cycle reaches red fast and 100%; the ineligible Available
    /// reading at 06:00 still ends it as a refill, and the first prompt at 06:50 baselines.
    @Test func fiveHourAvailableGapEndsTheCycleOnTheAvailableReading() async {
        let timeline = await ReplayFixtures.timeline(.fiveHourAvailableGap)
        #expect(confirmations(timeline).contains(.red(.fast)))
        #expect(decisions(timeline).contains(.exhaustionObserved))
        let at = { (offset: TimeInterval) in timeline.decisions.filter { $0.offset == offset }.map(\.decision) }
        #expect(at(6 * 3_600).contains { if case .cycleEnded(.refill, _, _) = $0 { true } else { false } })
        #expect(at(6 * 3_600 + 50 * 60) == [.baselined(.green)])
    }

    /// P7 (fix round 2): Claude's 5-hour readings are whole percentages, as from the panel.
    @Test func fiveHourWindowUsesClaudesWholePercentResolution() async {
        let timeline = await ReplayFixtures.timeline(.fiveHourWindow)
        #expect(timeline.lines.contains { $0.contains("fiveHour ·") && $0.contains("resolution whole %") })
        #expect(!timeline.lines.contains { $0.contains("resolution 0.1%") })
    }

    /// P2/P7 (fix round 2): Grok's omitted zero is whole percent, used ÷ limit fractional.
    @Test func grokBillingResolutionBecomesFractionalOnlyWithARatio() async {
        let timeline = await ReplayFixtures.timeline(.grokBillingResolution)
        #expect(timeline.lines.contains { $0.contains("billing:Monthly ·") && $0.contains("resolution 0.1%") })
    }

    @Test func fiveHourAvailableGapIsARefillWithAnAdoptedDeadline() async {
        let timeline = await ReplayFixtures.timeline(.fiveHourAvailableGap)
        #expect(timeline.lines.contains { $0.contains("[history: new cycle, refill evidence]") && $0.contains("not pace-eligible") })
        #expect(timeline.lines.contains { $0.contains("cycle start refill") && $0.contains("previous cycle adjacent") })
        #expect(!timeline.lines.contains { $0.contains("non-monotone") })
        #expect(timeline.lines.contains { $0.contains("resolution 0.1%") })
    }

    @Test func busyThenStallCountsPollsAfterTheLastRise() async {
        let timeline = await ReplayFixtures.timeline(.busyThenStall)
        #expect(timeline.lines.contains { $0.contains("9 polls after the last rise") })
    }

    @Test func copilotStaleEvidenceRecordsNothingStale() async {
        let timeline = await ReplayFixtures.timeline(.copilotStaleEvidence)
        #expect(timeline.lines.filter { $0.contains("live reading with no live window: nothing recorded") }.count == 4)
        #expect(timeline.lines.contains { $0.contains("billing:Monthly · 4 plateaus") })
    }

    @Test func monthlyDayPrecisionKeepsASameDayShiftInTheCycle() async {
        let timeline = await ReplayFixtures.timeline(.monthlyDayPrecision)
        let ends = decisions(timeline).compactMap { if case .cycleEnded(let start, _, _) = $0 { start } else { nil } }
        #expect(ends == [.refill])
        #expect(timeline.lines.contains { $0.contains("deadline precision day") })
    }

    @Test func nonMonotoneMidCycleIsMarked() async {
        let timeline = await ReplayFixtures.timeline(.nonMonotoneMidCycle)
        #expect(timeline.lines.contains { $0.contains("[history: value fell, non-monotone]") })
        #expect(timeline.lines.contains { $0.contains("weekly · 5 plateaus") && $0.contains("non-monotone") })
    }

    @Test func replayOutputCarriesNoIdentityOrEmail() async {
        for scenario in PaceReplayScenario.allCases {
            let text = await ReplayFixtures.timeline(scenario).text
            #expect(!text.contains("@"))
            #expect(!text.contains("replay-"))
            #expect(!text.contains(" t:") && !text.contains("owner t:"))
            #expect(text.range(of: #"t:[0-9a-f]{8}-"#, options: .regularExpression) == nil)
        }
    }
}

/// R12: a distinctive history value never reaches DemoCapture, feedback diagnostics or the
/// replay output.
/// P3/P4 package 2: the replay runs through the real coach. Each shipped moment fires exactly
/// once on its golden path, and never on hover, idle, gap, rolling or merged-away paths.
@MainActor
struct PaceReplayBannerTests {
    func titles(_ scenario: PaceReplayScenario) async -> [String] {
        await ReplayFixtures.timeline(scenario).banners.map(\.content.title)
    }

    @Test func veryFastThenBackOnPaceEachFireOnce() async {
        let timeline = await ReplayFixtures.timeline(.fastThenRecoverWeek)
        #expect(timeline.banners.map(\.content.title) == ["ChatGPT Weekly is running out fast", "ChatGPT Weekly is back on pace"])
        #expect(timeline.banners.map(\.content.level) == [.active, .passive])
        #expect(timeline.lines.last == "banners posted: 2")
    }

    @Test func outOfQuotaFiresOnceAfterVeryFast() async {
        #expect(await titles(.outOfQuotaWeek) == ["ChatGPT Weekly is running out fast", "ChatGPT Weekly: limit reached"])
    }

    @Test func backOnPaceFromSlowFiresOnce() async {
        let timeline = await ReplayFixtures.timeline(.slowThenBackOnPace)
        #expect(timeline.banners.map(\.content.calloutPaceMoment) == [.usingVerySlowly, .backOnPace])
        #expect(timeline.banners.last?.content.body.hasPrefix("Usage caught up") == true)
    }

    @Test func fiveHourWindowsWarnThenReportZero() async {
        #expect(await titles(.fiveHourWindow) == ["Claude 5h is running out fast", "Claude 5h reports 0% left"])
    }

    /// L7: a second W1 in one cycle waits for the D/7 cooldown; a third red stint gets none.
    @Test func aSecondVeryFastWaitsForItsCooldownAndAThirdNeverFires() async {
        let timeline = await ReplayFixtures.timeline(.secondVeryFast)
        let veryFast = timeline.banners.filter { $0.content.title.hasSuffix("running out fast") }
        #expect(veryFast.map(\.offset) == [18 * 3_600, 42 * 3_600])
        #expect(timeline.banners.filter { $0.content.level == .passive }.count == 2, "one P2 per red stint")
    }

    /// L7: the sides of green are not the same recovery (M3).
    @Test func aSideFlipEarnsNoPraise() async {
        #expect(await titles(.sideFlip) == ["ChatGPT Weekly is running out fast"])
    }

    /// L7: a refill into week two ends the cycle with adjacent evidence, silently.
    @Test func weekTwoRefillEndsTheCycleAsARefill() async {
        let timeline = await ReplayFixtures.timeline(.weekTwoRefill)
        #expect(timeline.banners.isEmpty)
        #expect(timeline.decisions.map(\.decision).contains(.cycleEnded(start: .refill, lastTier: .green, exhaustionObserved: false)))
    }

    @Test func noBannerOnHoverGapRollingOrStaleEvidence() async {
        for scenario: PaceReplayScenario in [
            .boundaryHover, .gapOverSleep, .openCodeRolling, .steadyOnPaceWeek,
            .copilotStaleEvidence, .busyThenStall, .accountSwitch, .correctionVsRefill, .monthlyDayPrecision,
            .nonMonotoneMidCycle, .grokBillingResolution, .lateExhaustion, .yellowOnlyDip, .weekTwoRefill,
        ] {
            #expect(await titles(scenario).isEmpty, "\(scenario.rawValue)")
        }
    }
}

@MainActor
struct UsageHistoryPrivacyTests {
    @Test func aDistinctiveHistoryValueStaysInHistory() async throws {
        let rig = DefaultLoginRig()
        // 61.7% only ever lives in history: the current reading is 70%.
        await rig.read(rig.reading("private", weeklyUsed: 61.7))
        rig.advance(300)
        await rig.read(rig.reading("private", weeklyUsed: 70))
        #expect(rig.series()?.tail.map(\.tenths) == [617, 700])

        let capture = DemoCapture(store: rig.store, preferences: Preferences(defaults: rig.defaults), at: rig.clock.now(),
                                  hasT3Claude: false, hasT3Antigravity: false)
        let encoded = try #require(String(data: JSONEncoder().encode(capture), encoding: .utf8))
        #expect(encoded.contains("0.7"))
        for needle in ["61.7", "0.617", "617"] { #expect(!encoded.contains(needle), "\(needle)") }

        let diagnostics = FeedbackDiagnosticsCollector.diagnostics(
            store: rig.store, platform: .init(appVersion: "1.0", operatingSystem: "macOS 15.0", architecture: "arm64"),
            cliVersions: []
        )
        let lines = diagnostics.lines.joined(separator: "\n")
        for needle in ["61.7", "617", "70"] { #expect(!lines.contains(needle), "\(needle)") }

        for scenario in PaceReplayScenario.allCases {
            let text = await ReplayFixtures.timeline(scenario).text
            #expect(!text.contains("61.7%"), "\(scenario.rawValue)")
            #expect(!text.contains("private"), "\(scenario.rawValue)")
        }
    }
}
