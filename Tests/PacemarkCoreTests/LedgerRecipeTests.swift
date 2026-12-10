import Foundation
import Observation
import Testing
@testable import PacemarkCore

struct LedgerRecipeTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func window(
        _ kind: WindowKind = .fiveHour, used: Double, resetsIn: TimeInterval,
        freshness: UsageWindowFreshness = .live
    ) -> UsageWindow {
        UsageWindow(kind: kind, utilization: used, resetsAt: now.addingTimeInterval(resetsIn), freshness: freshness)
    }

    private func row(
        _ windows: [UsageWindow], freshness: Freshness = .live, capturedMinutesAgo: Double = 42,
        attention: String? = nil, remembered: Bool = false, providerID: ProviderID = .claude,
        choice: MenuBarWindowChoice = .weekly, showsAntigravityFiveHourWindows: Bool = true,
        bankedResets: Int? = nil, paceTolerance: PaceTolerance = .default
    ) -> LedgerRowRecipe {
        let snapshot = UsageSnapshot(
            providerID: providerID, windows: windows, planLabel: nil, bankedResets: bankedResets,
            capturedAt: now.addingTimeInterval(-capturedMinutesAgo * 60), freshness: freshness
        )
        return LedgerRowRecipe(snapshot: snapshot, percentageMode: .remaining, now: now,
                               paceTolerance: paceTolerance, windowChoice: choice,
                               attention: attention, showsCodexSparkCounters: true,
                               showsAntigravityFiveHourWindows: showsAntigravityFiveHourWindows,
                               isRemembered: remembered)
    }

    /// A failed refresh can keep a window's reset while it hides the value of a window whose
    /// cached reset has passed (`UsageContinuityCache`). The cell still says when it reset.
    @Test func aHiddenValuePastItsCachedResetStillSaysWhenItReset() throws {
        let failed = Freshness.stale(.transient("Offline"))
        let expired = window(.weekly, used: 70, resetsIn: -3_600, freshness: .unavailable(since: now.addingTimeInterval(-3_600)))
        let reset = try #require(row([expired], freshness: failed).windows.first?.reset)
        #expect(reset.isMissed)
        #expect(reset.text?.hasPrefix("Reset ") == true)
        #expect(reset.spoken != "reset time unavailable")
    }

    /// A stale reading keeps its percentage until its cached reset passes, then every surface
    /// drops the number at once: the ledger, the compact row and Menu Bar settings (which
    /// reads the ledger recipe through `MenuBarWindowResolver`).
    @Test func aStaleWindowDropsItsPercentageWhenItsCachedResetPasses() {
        let failed = Freshness.stale(.transient("Offline"))
        func readings(resetsIn: TimeInterval) -> (ledger: Int?, compact: Int?, menuBar: Int?) {
            let weekly = window(.weekly, used: 70, resetsIn: resetsIn, freshness: .stale(observedAt: now.addingTimeInterval(-600)))
            let snapshot = UsageSnapshot(providerID: .claude, windows: [weekly], planLabel: nil,
                                         capturedAt: now.addingTimeInterval(-600), freshness: failed)
            let ledger = LedgerRowRecipe(snapshot: snapshot, percentageMode: .remaining, now: now)
            let compact = CompactAccountRowRecipe(
                snapshot: snapshot, meterStyle: .default, percentageMode: .remaining, now: now,
                requiresStandardSection: false, showsCodexSparkCounters: true)
            let menuBar = MenuBarWindowResolver(
                snapshot: snapshot, choice: nil, ledgerChoice: .weekly, percentageMode: .remaining, now: now,
                showsCodexSparkCounters: true, showsAntigravityFiveHourWindows: true)
            return (ledger.windows.first?.value.displayedPercentage,
                    compact.shownWindows.first?.displayedPercentage,
                    menuBar.selected?.value.displayedPercentage)
        }
        let before = readings(resetsIn: 60)
        #expect(before.ledger == 30 && before.compact == 30 && before.menuBar == 30)
        let at = readings(resetsIn: 0)
        #expect(at.ledger == nil && at.compact == nil && at.menuBar == nil)
    }

    /// A full Antigravity pool is still full after its reset, so a stale reading keeps its
    /// 100% and names no reset on every surface, whether the deadline passed before or after
    /// the reading was taken.
    @Test func aStaleUnusedPoolKeepsItsValueAfterItsReset() {
        let failed = Freshness.stale(.transient("Offline"))
        for resetsIn in [-7_200.0, -60] {
            let pool = window(.other("Gemini weekly"), used: 0, resetsIn: resetsIn,
                              freshness: .stale(observedAt: now.addingTimeInterval(-3_600)))
            let ledger = row([pool], freshness: failed, providerID: .antigravity)
            #expect(ledger.windows.first?.value.displayedPercentage == 100)
            #expect(ledger.windows.first?.reset.isMissed == false)
            let snapshot = UsageSnapshot(providerID: .antigravity, windows: [pool], planLabel: nil,
                                         capturedAt: now.addingTimeInterval(-3_600), freshness: failed)
            let compact = CompactAccountRowRecipe(
                snapshot: snapshot, meterStyle: .default, percentageMode: .remaining, now: now,
                requiresStandardSection: false, showsCodexSparkCounters: true)
            #expect(compact.shownWindows.first?.displayedPercentage == 100)
        }
    }

    @Test func inlineMessagesReplaceOnlyRowsThatNeedWords() {
        let critical = window(used: 80, resetsIn: 8_960)
        #expect(row([critical]).message == nil)
        #expect(row([critical], attention: "Signed out").message == "Signed out")
        #expect(row([critical], attention: "Waiting in Terminal").message == "Waiting in Terminal")
        let stale = row([critical], freshness: .stale(.transient("Offline")))
        #expect(stale.message == nil)
        #expect(stale.isDimmed)
        #expect(stale.primary?.value.displayedPercentage == 20)
        #expect(stale.accessibilityHint == nil)
        #expect(row([critical], freshness: .stale(.transient("Offline")), remembered: true).message == "Last read 42m ago")
        #expect(row([], freshness: .pending).message == "Checking usage…")
        #expect(row([], providerID: .copilot).message == "No reading yet this month")
        let noPlan = UsageSnapshot(providerID: .opencode, windows: [], planLabel: nil, capturedAt: now,
                                   freshness: .live, planStatus: .noActivePlan)
        #expect(LedgerRowRecipe(snapshot: noPlan, percentageMode: .remaining, now: now).message
                == "No Go plan on this workspace")
    }

    /// Limit rows under the name read in sentence case: the view never uppercases them.
    @Test func limitLabelsAreSentenceCase() {
        let windows = [
            window(.fiveHour, used: 68, resetsIn: 11_700),
            window(.weekly, used: 62, resetsIn: 345_600),
            window(.other("Weekly (Fable)"), used: 46, resetsIn: 345_600),
        ]
        #expect(row(windows).windows.map(\.detailLabel) == ["5h", "Weekly", "Fable"])
    }

    /// A transiently stale account keeps every last reading for the dimmed rows.
    @Test func aTransientlyStaleAccountKeepsEveryLastReading() {
        let windows = [window(.fiveHour, used: 30, resetsIn: 3_600), window(.weekly, used: 44, resetsIn: 86_400)]
        let stale = row(windows, freshness: .stale(.transient("Offline")), capturedMinutesAgo: 120)
        #expect(stale.message == nil)
        #expect(stale.isDimmed)
        #expect(stale.windows.map(\.value.displayedPercentage) == [70, 56])
        #expect(stale.windows.allSatisfy { $0.pace == nil })
    }

    @Test func updatedAgesStayCompact() {
        func age(_ minutes: Double) -> String? {
            Countdown.updatedLabel(capturedAt: now.addingTimeInterval(-minutes * 60), now: now)
        }
        #expect(age(0) == "just now")
        #expect(age(4) == "4m ago")
        #expect(age(120) == "2h ago")
        #expect(age(23 * 60 + 59) == "23h ago")
        #expect(age(3 * 24 * 60) == "3d ago")
        #expect(Countdown.updatedLabel(capturedAt: nil, now: now) == nil)
    }

    @Test func staleReadingExplainsItsFailureAsSoonAsItIsStale() {
        let reason = FailureReason.providerSetup(.claudeTransientCapture)
        let stale = UsageSnapshot(
            providerID: .claude,
            windows: [window(used: 45, resetsIn: 3_600)],
            planLabel: nil, capturedAt: now, freshness: .stale(reason)
        )
        let row = LedgerRowRecipe(snapshot: stale, percentageMode: .remaining, now: now)
        #expect(row.health.isTransientlyStale)
        #expect(row.health.retainedReadingTip == "Stale reading\n\(reason.message)")
        #expect(row.primary?.reset.text == "1h")
    }

    @Test func weeklyWinsEvenWhenTheSessionRunsOutFirst() {
        let short = window(used: 97, resetsIn: 9_000)
        let week = window(.weekly, used: 15, resetsIn: 322_000)
        let month = window(.billingPeriod(label: "Monthly", duration: 2_592_000), used: 80, resetsIn: 1_296_000)
        let model = window(.other("Weekly (Fable)"), used: 55, resetsIn: 302_400)
        let recipe = row([month, model, week, short])
        #expect(recipe.message == nil)
        #expect(recipe.primary?.value.window.kind == .weekly)
        #expect(recipe.primary?.column == "Week")
        #expect(recipe.primary?.pace?.tier == .farOffPace(.slow))
        #expect(recipe.windows.map(\.value.window.kind) == [.fiveHour, .weekly, model.kind, month.kind])
        #expect(recipe.windows.map(\.detailLabel) == ["5h", "Weekly", "Fable", "Monthly"])
        #expect(recipe.windows.first { $0.detailLabel == "Fable" }?.pace?.expectedRemaining == 0.5)
        #expect(recipe.windows.first { $0.detailLabel == "Fable" }?.pace?.tier == .onPace)
        #expect(row([short, model]).primary?.value.window.kind == .fiveHour)
        let unavailable = window(.weekly, used: 65, resetsIn: 9_000, freshness: .unavailable(since: now))
        #expect(row([short, unavailable]).primary?.value.window.kind == .weekly)
    }

    @Test func usesTheSavedWindowOrFallsBackToTheClosestReading() {
        let session = window(used: 80, resetsIn: 9_000)
        let week = window(.weekly, used: 30, resetsIn: 320_000)
        let fable = window(.other("Weekly (Fable)"), used: 50, resetsIn: 250_000)
        let windows = [session, week, fable]
        let choice = MenuBarWindowChoice.window(id: fable.kind.persistentID)
        let selected = row(windows, choice: choice)
        #expect(selected.primary?.column == "Fable")
        #expect(selected.primary?.value.displayedPercentage == 50)
        #expect(selected.primary?.reset.deadline == fable.resetSchedule.deadline)
        #expect(selected.windows.count == windows.count)
        #expect(row(windows, choice: .fiveHour).primary?.column == "5h")
        #expect(row(windows, choice: .closest).primary?.value.window == session)
        #expect(row([session, week], choice: choice).primary?.value.window == session)
        let unavailable = fable.withFreshness(.unavailable(since: now))
        #expect(row([session, week, unavailable], choice: choice).primary?.value.window == session)
    }

    @Test func prefersLongestNonSessionWindowThenAnyAvailableKind() {
        let month = WindowKind.billingPeriod(label: "Monthly", duration: 2_592_000)
        let pool = WindowKind.billingPeriod(label: "Cursor Models", duration: 1_209_600)
        let fiveHour = window(used: 10, resetsIn: 9_000)
        let monthly = window(month, used: 20, resetsIn: 1_296_000)
        #expect(row([fiveHour, monthly, window(pool, used: 95, resetsIn: 20_000)]).primary?.value.window.kind == month)
        #expect(row([window(.other("Fable"), used: 10, resetsIn: 500)]).primary?.detailLabel == "Fable")
        #expect(row([fiveHour]).primary?.value.window.kind == .fiveHour)
        let billingWeek = window(.billingPeriod(label: "Weekly", duration: 604_800), used: 45, resetsIn: 300_000)
        #expect(row([monthly, billingWeek]).primary?.value.window.kind == billingWeek.kind)
    }

    @Test func openCodeShowsWeeklyAndKeepsLimitAccessible() {
        let limitedWeek = UsageWindow(kind: .weekly, utilization: 100,
                                      resetSchedule: .scheduled(now.addingTimeInterval(302_400)), isLimited: true)
        let limited = row([window(used: 10, resetsIn: 9_000), limitedWeek], providerID: .opencode)
        #expect(limited.primary?.value.window.kind == .weekly)
        #expect(limited.message == nil)
        #expect(limited.accessibilityHint?.contains("weekly limit is reached") == true)
    }

    @Test func antigravityChoosesTheTighterWeeklyPoolAndKeepsAllWindows() {
        let session = window(.other("Gemini 5h"), used: 98, resetsIn: 9_000)
        let other = window(.other("Other weekly"), used: 45, resetsIn: 500_000)
        let gemini = window(.other("Gemini weekly"), used: 60, resetsIn: 100_000)
        let pools = row([session, other, gemini], providerID: .antigravity)
        #expect(pools.windows.map(\.detailLabel) == ["Gemini 5h", "Gemini weekly", "Other weekly"])
        #expect(pools.primary?.column == "Other wk")
        let choice = MenuBarWindowChoice.window(id: gemini.kind.persistentID)
        #expect(row([session, other, gemini], providerID: .antigravity, choice: choice).primary?.column == "Gemini wk")
        let sessionChoice = MenuBarWindowChoice.window(id: session.kind.persistentID)
        #expect(row([session, other, gemini], providerID: .antigravity, choice: sessionChoice).primary?.value.window == session)
        #expect(row([session, other, gemini], providerID: .antigravity, choice: sessionChoice,
                    showsAntigravityFiveHourWindows: false).primary?.value.window == gemini)
        let replay = row([window(.weekly, used: 60, resetsIn: 302_400)], providerID: .antigravity)
        #expect(replay.windows.map(\.column) == ["Week"])
        #expect(replay.windows.first?.pace?.expectedRemaining == 0.5)
    }

    @Test func antigravityPoolRankingUsesCustomBandDirectionAndAbsoluteDeviation() {
        let gemini = WindowKind.other("Gemini weekly")
        let other = WindowKind.other("Other weekly")
        let halfWeek: TimeInterval = 302_400
        let tolerance = PaceTolerance(greenLimit: 3, yellowLimit: 8)
        func primary(_ first: UsageWindow, _ second: UsageWindow) -> UsageWindow? {
            row([first, second], providerID: .antigravity, paceTolerance: tolerance).primary?.value.window
        }
        let yellowSlow = window(gemini, used: 45, resetsIn: halfWeek)
        let redSlow = window(other, used: 34, resetsIn: halfWeek)
        #expect(primary(yellowSlow, redSlow) == redSlow)

        let lessRedSlow = window(gemini, used: 40, resetsIn: halfWeek)
        #expect(primary(lessRedSlow, redSlow) == redSlow)

        let redFast = window(gemini, used: 59, resetsIn: halfWeek)
        #expect(primary(redFast, redSlow) == redFast)

        let yellowFast = window(gemini, used: 58, resetsIn: halfWeek)
        #expect(primary(yellowFast, redSlow) == redSlow)
        #expect(row([yellowFast, redSlow], providerID: .antigravity).primary?.value.window == redSlow)
        #expect(row([redFast, redSlow], providerID: .antigravity).primary?.value.window == redSlow)
        let staleRed = redSlow.withFreshness(.stale(observedAt: now))
        #expect(primary(yellowFast, staleRed) == yellowFast)

        let sameReading = window(gemini, used: 34, resetsIn: halfWeek)
        #expect(primary(redSlow, sameReading) == sameReading)
    }

    @Test func redSlowNeverOutranksProjectedDepletionInTightestSummary() throws {
        let slowKey = ProviderAccount.builtIn(for: .claude).key
        let fastKey = ProviderAccount.builtIn(for: .codex).key
        let slow = window(used: 15, resetsIn: 9_000)
        let fast = window(used: 60, resetsIn: 9_000)
        #expect(row([slow]).primary?.pace?.tier == .farOffPace(.slow))
        let tightest = try #require(PopoverSummaryRecipe.tightest(candidates: [
            .init(key: slowKey, title: "Slow", window: slow),
            .init(key: fastKey, title: "Fast", window: fast)
        ], now: now))
        #expect(tightest.candidate.key == fastKey)
        #expect(tightest.projection != nil)
    }

    @Test func nextResetIncludesTheTightestWindowWhenItResetsFirst() throws {
        let claude = ProviderAccount.builtIn(for: .claude).key
        let session = window(used: 90, resetsIn: 3_600)
        let week = window(.weekly, used: 15, resetsIn: 250_000)
        let candidates = PopoverSummaryRecipe.Candidate.readings(
            key: claude, title: "Main", row: row([session, week]))
        let summary = PopoverSummaryRecipe(slots: [.nextReset, .tightest], candidates: candidates, spend: [], now: now,
                                           paceTolerance: PaceTolerance(greenLimit: 3, yellowLimit: 8))
        #expect(summary.tiles.count == 2)
        guard case .nextReset(let next) = summary.tiles.first, case .tightest(let tightest) = summary.tiles.last else {
            Issue.record("Expected both summary tiles")
            return
        }
        #expect(tightest.candidate.window == session)
        #expect(next.candidate.key == claude)
        #expect(next.candidate.window == session)
        #expect(next.pace.tier == .farOffPace(.fast))
        #expect(tightest.pace.tier == .farOffPace(.fast))
        #expect(next.nextResetCaption == "5h · 10% left")
        #expect(tightest.tightestCaption == "5h · empty in ~27m")
    }

    @Test func creditsFollowTheAggregateCodexWindowsOnly() {
        let session = window(used: 80, resetsIn: 9_000)
        let week = window(.weekly, used: 30, resetsIn: 320_000)
        let spark = window(.other("Codex Spark Weekly"), used: 50, resetsIn: 250_000)
        let readings = [session, week, spark]
        let sparkChoice = MenuBarWindowChoice.window(id: spark.kind.persistentID)
        let selected = row(readings, providerID: .codex, choice: sparkChoice, bankedResets: 3)
        #expect(selected.primary?.value.window == spark)
        #expect(selected.primary?.bankedResets == nil)
        #expect(selected.windows.map(\.bankedResets) == [3, 3, nil])
        #expect(row(readings, providerID: .codex, choice: .fiveHour, bankedResets: 3).primary?.bankedResets == 3)
        #expect(row(readings, providerID: .codex, bankedResets: 3).primary?.bankedResets == 3)
        #expect(row(readings, providerID: .codex, bankedResets: 0).windows.allSatisfy { $0.bankedResets == nil })
        #expect(row([week], bankedResets: 3).primary?.bankedResets == nil)
    }

    @MainActor @Test func perMeterChoiceLeavesTheLedgerWindowAlone() throws {
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setMenuBarWindowChoice(.fiveHour, for: .claude)
        let fixture = DemoFixture.multiFixture(for: .menubar)
        let store = UsageStore(providers: fixture.providers, preferences: preferences, accounts: fixture.accounts)
        let meter = try #require(store.menuBarMeterRows.first { $0.key.providerID == .claude })
        let readings = [window(used: 80, resetsIn: 9_000), window(.weekly, used: 30, resetsIn: 320_000)]
        store.setMenuBarWindow(.limit("weekly"), for: meter)
        #expect(row(readings, choice: store.menuBarWindowChoice(for: .claude)).primary?.column == "5h")
    }

    @Test func unusedAntigravityPoolShowsOnlyAGenuineFutureReset() {
        let kind = WindowKind.other("Other weekly")
        let elapsed = row([window(kind, used: 0, resetsIn: -30)], providerID: .antigravity)
        #expect(elapsed.primary?.value.displayedPercentage == 100)
        #expect(elapsed.primary?.reset.text == nil)
        #expect(elapsed.primary?.reset.deadline == nil)
        #expect(elapsed.primary?.pace == nil)
        let future = row([window(kind, used: 0, resetsIn: 10_800)], providerID: .antigravity)
        #expect(future.primary?.reset.text == "3h")
        #expect(future.primary?.reset.deadline == now.addingTimeInterval(10_800))
        #expect(future.primary?.pace?.expectedRemaining != nil)
    }

    @Test func unavailableReadingsHaveNoPercentageOrPace() {
        let unavailable = window(used: 95, resetsIn: 9_000, freshness: .unavailable(since: now))
        let recipe = row([unavailable])
        #expect(recipe.windows.first?.value.displayedPercentage == nil)
        #expect(recipe.windows.first?.reset.deadline == nil)
        #expect(recipe.windows.first?.pace == nil)
        let remembered = row([window(used: 70, resetsIn: -100)], remembered: true)
        #expect(remembered.windows.first?.value.displayedPercentage == nil)
        #expect(remembered.windows.first?.reset.text?.hasPrefix("Not read since reset") == true)
    }

    @Test func tightestPrioritizesRunoutAndNextResetUsesTheSoonestDeadline() {
        let keys = [ProviderAccount.builtIn(for: .grok).key, ProviderAccount.builtIn(for: .claude).key]
        let lowButOnPace = window(used: 90, resetsIn: 1_700)
        let ahead = window(used: 65, resetsIn: 9_000)
        let snapshot = [
            PopoverSummaryRecipe.Candidate(key: keys[0], title: "Main", window: lowButOnPace),
            .init(key: keys[1], title: "Work", window: ahead)
        ]
        let result = PopoverSummaryRecipe(slots: [.tightest, .nextReset], candidates: snapshot, spend: [], now: now)
        guard result.tiles.count == 2, case .tightest(let tightest) = result.tiles[0],
              case .nextReset(let next) = result.tiles[1] else {
            Issue.record("Expected tightest and next reset tiles")
            return
        }
        #expect(tightest.candidate.key == keys[1])
        #expect(tightest.projection != nil)
        #expect(next.candidate.key == keys[0])
        #expect(next.countdown == "28m")
        #expect(next.tightestCaption == "5h · resets in 28m")
    }

    @Test func aWindowAlreadyEmptyBeatsAnyProjectedRunout() throws {
        let claude = ProviderAccount.builtIn(for: .claude).key
        let codex = ProviderAccount.builtIn(for: .codex).key
        let earlyEmpty = window(used: 100, resetsIn: 17_900)
        let laterRunout = window(used: 65, resetsIn: 9_000)
        let result = try #require(PopoverSummaryRecipe.tightest(candidates: [
            .init(key: codex, title: "Work", window: laterRunout),
            .init(key: claude, title: "Main", window: earlyEmpty)
        ], now: now))
        #expect(result.candidate.key == claude)
        #expect(result.projection?.timeToEmpty == 0)
    }

    @Test func anEmptyWindowWithoutAResetDeadlineStillWinsTightest() throws {
        let empty = UsageWindow(kind: .weekly, utilization: 100, resetSchedule: .unresolved(.absent))
        let projectedRunout = window(used: 65, resetsIn: 9_000)
        let key = ProviderAccount.builtIn(for: .claude).key
        let candidates = PopoverSummaryRecipe.Candidate.readings(
            key: key, title: "Main", row: row([projectedRunout, empty]))
        let tightest = try #require(PopoverSummaryRecipe.tightest(candidates: candidates, now: now))
        #expect(tightest.candidate.window.kind == .weekly)
        #expect(tightest.projection?.timeToEmpty == 0)
        #expect(tightest.countdown == nil)
    }

    @Test func nextResetAppearsWhenOnlyTightestHasAReset() throws {
        let key = ProviderAccount.builtIn(for: .claude).key
        let session = window(used: 90, resetsIn: 3_600)
        let week = UsageWindow(kind: .weekly, utilization: 25, resetSchedule: .unresolved(.absent))
        let candidates = PopoverSummaryRecipe.Candidate.readings(
            key: key, title: "Main", row: row([session, week]))
        let summary = PopoverSummaryRecipe(slots: [.tightest, .nextReset], candidates: candidates, spend: [], now: now)
        #expect(summary.tiles.count == 2)
        guard case .tightest(let tightest) = try #require(summary.tiles.first) else {
            Issue.record("Expected the Tightest tile")
            return
        }
        #expect(tightest.candidate.window.kind == .fiveHour)
    }

    @Test func summarySlotSwapsOnlyOccupiedOptions() {
        #expect(PopoverSummarySlot.tightest.otherSlot(afterSelecting: .apiSpend, opposite: .apiSpend) == .tightest)
        #expect(PopoverSummarySlot.off.otherSlot(afterSelecting: .nextReset, opposite: .nextReset) == .off)
        #expect(PopoverSummarySlot.tightest.otherSlot(afterSelecting: .off, opposite: .off) == .off)
    }

    @Test func absentSpendAndOffSlotsLeaveOnlyAvailableTiles() {
        let key = ProviderAccount.builtIn(for: .claude).key
        let candidate = PopoverSummaryRecipe.Candidate(key: key, title: "Main", window: window(used: 20, resetsIn: 9_000))
        let candidates = [candidate, .init(key: key, title: "Main", window: window(used: 5, resetsIn: 9_000))]
        let result = PopoverSummaryRecipe(slots: [.apiSpend, .tightest], candidates: candidates, spend: [], now: now)
        guard result.tiles.count == 1, case .tightest(let tightest) = result.tiles.first else {
            Issue.record("Expected only the tightest account tile")
            return
        }
        #expect(tightest.candidate.window == candidate.window)
        #expect(PopoverSummaryRecipe(slots: [.off, .off], candidates: candidates, spend: [], now: now).tiles.isEmpty)
        let spend = APISpendSnapshot.pending(providerID: .claude, displayName: "Anthropic API", periodLabel: "November")
        let withSpend = PopoverSummaryRecipe(slots: [.off, .apiSpend], candidates: [], spend: [spend], now: now)
        guard case .apiSpend(let rows) = withSpend.tiles.first else {
            Issue.record("Expected a configured spend source while it is pending")
            return
        }
        #expect(rows == [spend])
    }

    @Test func slotPreferencesPersistIndependently() {
        let defaults = DemoMemoryDefaults()
        let preferences = Preferences(defaults: defaults)
        #expect(preferences.popoverSummarySlot1 == .off)
        #expect(preferences.popoverSummarySlot2 == .off)
        preferences.popoverSummarySlot1 = .off
        preferences.popoverSummarySlot2 = .nextReset
        let reloaded = Preferences(defaults: defaults)
        #expect(reloaded.popoverSummarySlot1 == .off)
        #expect(reloaded.popoverSummarySlot2 == .nextReset)
    }

}

@MainActor
struct PopoverWindowVisibilityTests {
    private let main = ProviderAccount.builtIn(for: .claude)
    private let work = ProviderAccount(id: AccountID("work"), providerID: .claude, label: "Work")
    private let fable = WindowKind.other("Weekly (Fable)").persistentID

    @Test func hiddenWindowsSurviveReloadRenameAndAbsenceAndDoNotAffectOtherReadings() async throws {
        let defaults = DemoMemoryDefaults()
        let prefs = Preferences(defaults: defaults)
        let registry = AccountRegistry(defaults: defaults)
        registry.seed([main, work])
        defaults.set(Data(), forKey: "t3.popover.expandedAccounts")
        let store = makeStore([main, work], prefs: prefs, registry: registry)
        await store.refreshAll()
        #expect(defaults.object(forKey: "t3.popover.expandedAccounts") == nil)
        #expect(store.hiddenPopoverWindowIDs(for: main.key).isEmpty)
        #expect(store.popoverSummaryCandidates(at: DemoFixture.now).contains { $0.key == main.key && $0.window.kind.persistentID == fable })

        store.setPopoverWindowShown(false, for: main.key, windowID: fable)
        store.renameAccount(main.key, to: "Personal")
        #expect(store.hiddenPopoverWindowIDs(for: main.key) == [fable])
        #expect(store.hiddenPopoverWindowIDs(for: work.key).isEmpty)
        #expect(store.popoverSummaryCandidates(at: DemoFixture.now).filter { $0.window.kind.persistentID == fable }.map(\.key) == [work.key])
        let meter = try #require(store.menuBarMeterRows.first { $0.key == main.key })
        #expect(store.menuBarReading(for: meter, at: DemoFixture.now).ledger.windows
            .contains { $0.value.window.kind.persistentID == fable })
        #expect(store.snapshot(for: main.key).windows.contains { $0.kind.persistentID == fable })

        _ = makeStore([work], prefs: prefs, registry: registry)
        let reopened = makeStore([main, work], prefs: prefs, registry: registry)
        #expect(reopened.accounts(for: .claude).contains { $0.key == main.key && $0.label == "Personal" })
        #expect(reopened.hiddenPopoverWindowIDs(for: main.key) == [fable])
        #expect(!reopened.hiddenPopoverWindowIDs(for: main.key).contains(WindowKind.weekly.persistentID))
        reopened.setPopoverWindowShown(true, for: main.key, windowID: fable)
        #expect(makeStore([main], prefs: prefs).hiddenPopoverWindowIDs(for: main.key).isEmpty)
    }

    @Test func hidingEveryPopoverWindowLeavesTheTightestMenuBarMeterIntact() async throws {
        let store = makeStore([main], prefs: Preferences(defaults: DemoMemoryDefaults()))
        await store.refreshAll()
        store.setMenuBarMode(.tightest)
        let date = DemoFixture.now
        let before = try #require(store.menuBarMeters(at: date).first)
        #expect(before.summary.detail != nil)

        for window in store.snapshot(for: main.key).windows {
            store.setPopoverWindowShown(false, for: main.key, windowID: window.kind.persistentID)
        }

        #expect(store.popoverSummaryCandidates(at: date).isEmpty)
        #expect(store.menuBarMeters(at: date) == [before])
    }

    @Test func choicesMadeBeforeBindingAndWhileDetachedFollowTheNextKnownReading() async {
        let rig = DefaultLoginRig()
        rig.store.setPopoverWindowShown(false, for: rig.key, windowID: "weekly")
        await rig.read(rig.reading("a"))
        #expect(rig.store.hiddenPopoverWindowIDs(for: rig.key) == ["weekly"])

        rig.advance(60)
        await rig.read(rig.reading(nil))
        #expect(rig.store.hiddenPopoverWindowIDs(for: rig.key).isEmpty)
        rig.store.setPopoverWindowShown(false, for: rig.key, windowID: "fiveHour")
        rig.launch()
        rig.advance(60)
        await rig.read(rig.reading("a"))
        #expect(rig.store.hiddenPopoverWindowIDs(for: rig.key) == ["weekly", "fiveHour"])
        #expect(Preferences(defaults: rig.defaults).popoverHiddenWindows == [rig.key: ["weekly", "fiveHour"]])
    }

    @Test func aKnownLoginKeepsChoicesAcrossSlotsAndRemovingItsRememberedRowClearsThem() async throws {
        let rig = DefaultLoginRig(extraLabels: ["Work"])
        let extra = try #require(rig.extras.first)
        await rig.read(rig.reading("a"))
        rig.store.setPopoverWindowShown(false, for: rig.key, windowID: "weekly")
        rig.advance(60)
        await rig.read(rig.reading("b"))
        let remembered = try #require(rig.rows.first?.key)
        #expect(rig.store.hiddenPopoverWindowIDs(for: remembered) == ["weekly"])
        #expect(rig.store.hiddenPopoverWindowIDs(for: rig.key).isEmpty)

        extra.set(rig.reading("a"))
        await rig.store.refreshAccount(extra.accountKey, origin: .fullRefresh)
        #expect(rig.store.hiddenPopoverWindowIDs(for: extra.accountKey) == ["weekly"])
        rig.store.setPopoverWindowShown(false, for: extra.accountKey, windowID: "fiveHour")
        extra.set(rig.reading("c"))
        await rig.store.refreshAccount(extra.accountKey, origin: .fullRefresh)
        #expect(rig.store.hiddenPopoverWindowIDs(for: remembered) == ["weekly", "fiveHour"])
        #expect(rig.store.removeRememberedAccount(remembered))
        #expect(rig.store.hiddenPopoverWindowIDs(for: remembered).isEmpty)
        rig.launch()
        rig.advance(60)
        await rig.read(rig.reading("a"))
        #expect(rig.store.hiddenPopoverWindowIDs(for: rig.key).isEmpty)
    }

    @Test func weakIdentityChangesDiscardThePreviousLoginsChoices() async {
        let rig = DefaultLoginRig()
        func reading(_ login: String) -> UsageSnapshot {
            let identity = AccountIdentity(providerID: rig.providerID, strength: .weak, digest: login,
                                           digestVersion: AccountIdentity.currentDigestVersion)
            return rig.reading(login, identity: .some(.known(identity)))
        }
        await rig.read(reading("old"))
        rig.store.setPopoverWindowShown(false, for: rig.key, windowID: "weekly")
        rig.advance(60)
        await rig.read(reading("new"))
        #expect(Preferences(defaults: rig.defaults).popoverHiddenWindows.isEmpty)
        #expect(rig.state.remembered.isEmpty)
        rig.advance(60)
        await rig.read(reading("old"))
        #expect(rig.store.hiddenPopoverWindowIDs(for: rig.key).isEmpty)
    }

    @Test func aPartialClaudeReadKeepsTheHiddenSessionChoice() async {
        let rig = DefaultLoginRig(provider: .claude)
        await rig.read(rig.reading("a"))
        rig.store.setPopoverWindowShown(false, for: rig.key, windowID: "fiveHour")

        rig.advance(60)
        let reading = rig.reading("a")
        await rig.read(reading.replacingWindows(reading.windows.filter { $0.kind == .weekly }))
        #expect(rig.snapshot.windows.map(\.kind) == [.weekly])
        rig.launch()
        #expect(rig.store.hiddenPopoverWindowIDs(for: rig.key) == ["fiveHour"])
        await rig.read(reading)
        #expect(rig.store.hiddenPopoverWindowIDs(for: rig.key) == ["fiveHour"])
    }

    @Test func anOpenCodeReadWithoutAnActivePlanKeepsHiddenWindows() async {
        let provider = ScriptedAccountProvider(id: .opencode)
        let prefs = Preferences(defaults: DemoMemoryDefaults())
        prefs.setSurfaceEnabled(true, for: .opencodeSubscription)
        let store = UsageStore(providers: [provider], preferences: prefs)
        provider.set(DemoFixture.opencodeSnapshot)
        await store.refreshAll()
        store.setPopoverWindowShown(false, for: provider.accountKey, windowID: "weekly")

        provider.set(DemoFixture.opencodeNoGoSnapshot)
        await store.refreshAll()
        #expect(store.snapshot(for: provider.accountKey).planStatus == .noActivePlan)
        #expect(store.hiddenPopoverWindowIDs(for: provider.accountKey) == ["weekly"])
        provider.set(DemoFixture.opencodeSnapshot)
        await store.refreshAll()
        #expect(store.hiddenPopoverWindowIDs(for: provider.accountKey) == ["weekly"])
    }

    @Test func anExtraSlotRestoresChoicesWhenTheSameLoginReturnsAfterReset() async throws {
        let rig = DefaultLoginRig(extraLabels: ["Work"])
        let extra = try #require(rig.extras.first)
        extra.set(rig.reading("a"))
        await rig.store.refreshAccount(extra.accountKey, origin: .fullRefresh)
        rig.store.setPopoverWindowShown(false, for: extra.accountKey, windowID: "weekly")
        rig.store.invalidateUsageForAccountReset(extra.accountKey)
        #expect(rig.store.hiddenPopoverWindowIDs(for: extra.accountKey).isEmpty)
        #expect(rig.state.slot(for: extra.accountKey)?.parked?.reminders.hiddenPopoverWindows == ["weekly"])

        rig.launch()
        await rig.store.refreshAccount(extra.accountKey, origin: .fullRefresh)
        #expect(rig.store.hiddenPopoverWindowIDs(for: extra.accountKey) == ["weekly"])
        #expect(rig.store.accounts(for: .codex).first { $0.key == extra.accountKey }?.label == "Work")
    }

    @Test func removingAnOwnedAccountClearsBothDisplayPreferences() async throws {
        let rig = DefaultLoginRig(extraLabels: ["Work"])
        let extra = try #require(rig.extras.first)
        rig.store.setPopoverWindowShown(false, for: extra.accountKey, windowID: "weekly")
        let meter = try #require(rig.store.menuBarMeterRows.first { $0.key == extra.accountKey })
        rig.store.setMenuBarShown(false, for: meter)
        #expect(rig.store.menuBarMeterSelection.hidden.contains { $0.account == extra.accountKey })

        #expect(await rig.store.removeAccount(extra.accountKey) == .removed)
        let prefs = Preferences(defaults: rig.defaults)
        #expect(prefs.popoverHiddenWindows[extra.accountKey] == nil)
        #expect(prefs.menuBarMeterSelection?.hidden.contains { $0.account == extra.accountKey } == false)
        #expect(prefs.menuBarMeterSelection?.seenAccounts?.contains(extra.accountKey) == false)
    }

    @Test func launchPreservesBothSettingsForTemporarilyAbsentAccounts() {
        let prefs = Preferences(defaults: DemoMemoryDefaults())
        let registry = AccountRegistry(defaults: prefs.defaults)
        registry.seed([main, work])
        // A resume or rediscovery can restore a row that is absent from this launch's catalog.
        let absent = (0...AccountRegistry.testedEnvelope).map { index in
            AccountKey(providerID: .codex, accountID: AccountID(String(format: "home-%016x", index)))
        }
        let absentExtra = AccountKey(providerID: .claude, accountID: AccountID(UUID().uuidString))
        let keys = [main.key, work.key, absentExtra] + absent
        let chosen = keys.prefix(4).map { MenuBarMeterSelection.Item(account: $0, label: "Saved") }
        let hidden = keys.dropFirst(4).map { MenuBarMeterSelection.Item(account: $0, window: .limit("weekly")) }
        let choices = Dictionary(uniqueKeysWithValues: keys.map { ($0, ["weekly"]) })
        prefs.popoverHiddenWindows = choices
        var selection = MenuBarMeterSelection(items: chosen, hidden: hidden)
        selection.seenAccounts = Set(keys)
        prefs.menuBarMeterSelection = selection

        let reopened = makeStore([main], prefs: prefs, registry: registry)
        #expect(prefs.popoverHiddenWindows == choices)
        #expect(reopened.menuBarMeterSelection == selection)
        #expect(prefs.menuBarMeterSelection == selection)
    }

    @Test func aStoppedSourceKeepsItsHiddenMeterAndPopoverWindowOnResume() async throws {
        let prefs = Preferences(defaults: DemoMemoryDefaults())
        let registry = AccountRegistry(defaults: prefs.defaults)
        let provider = ScriptedAccountProvider(id: .claude)
        let key = provider.accountKey
        func launch(_ providers: [ScriptedAccountProvider]) -> UsageStore {
            UsageStore(providers: providers, preferences: prefs, accountRegistry: registry,
                       accountStorage: DemoAccountStorage(), providerFactory: { _ in provider })
        }
        let store = launch([provider])
        let row = try #require(store.menuBarMeterRows.first { $0.key == key })
        store.setMenuBarShown(false, for: row)
        store.setPopoverWindowShown(false, for: key, windowID: fable)
        let selection = store.menuBarMeterSelection
        #expect(selection.hidden.map(\.account) == [key])
        #expect(selection.seenAccounts == [key])
        #expect(await store.stopTrackingBuiltInAccount(for: .claude, allowingEmpty: true) == .removed)

        let stopped = launch([])
        #expect(stopped.accountSettingsProviderOrder == [.claude])
        #expect(stopped.registeredProviderOrder.isEmpty)
        #expect(stopped.menuBarMeterSelection == selection)
        #expect(stopped.hiddenPopoverWindowIDs(for: key) == [fable])
        #expect(stopped.resumeTrackingBuiltInAccount(for: .claude)?.key == key)
        #expect(stopped.menuBarMeterRows.first { $0.key == key }?.isShown == false)
        #expect(stopped.hiddenPopoverWindowIDs(for: key) == [fable])
    }

    @Test func hiddenWindowCapKeepsTheNewestChoicesAcrossRelaunch() {
        let prefs = Preferences(defaults: DemoMemoryDefaults())
        let store = makeStore([main], prefs: prefs)
        let ids = (0..<35).map { "other:fixture-\($0)" }
        for id in ids { store.setPopoverWindowShown(false, for: main.key, windowID: id) }
        #expect(prefs.popoverHiddenWindows[main.key] == Array(ids.dropFirst(3)))

        let reopened = makeStore([main], prefs: prefs)
        reopened.setPopoverWindowShown(true, for: main.key, windowID: ids[3])
        reopened.setPopoverWindowShown(false, for: main.key, windowID: ids[3])
        reopened.setPopoverWindowShown(false, for: main.key, windowID: "other:new")
        #expect(prefs.popoverHiddenWindows[main.key] == Array(ids.dropFirst(5)) + [ids[3], "other:new"])
    }

    @Test func evictionDropsTheRememberedLoginsWindowChoices() async throws {
        let rig = DefaultLoginRig()
        await rig.read(rig.reading("first"))
        rig.store.setPopoverWindowShown(false, for: rig.key, windowID: "weekly")
        for index in 0...DefaultLoginRecordsCodec.rememberedCap {
            rig.advance(60)
            await rig.read(rig.reading("login-\(index)"))
            if index == 0 {
                let first = try #require(rig.rows.first)
                #expect(first.reminders.hiddenPopoverWindows == ["weekly"])
            }
        }

        #expect(rig.state.remembered.allSatisfy { $0.identity != rig.identity("first") })
        rig.advance(60)
        await rig.read(rig.reading("first"))
        #expect(rig.store.hiddenPopoverWindowIDs(for: rig.key).isEmpty)
    }

    @Test func launchMigratesDraftAccountAndIdentityTokensWithoutKeepingOrphans() async {
        let rig = DefaultLoginRig()
        await rig.read(rig.reading("a"))
        let identity = rig.identity("a")
        let key = "t3.popover.hiddenWindows"
        rig.defaults.set([
            "key:\(rig.key.description)": ["fiveHour"],
            "id:codex:\(identity.digestVersion):\(identity.digest)": ["weekly"],
            "slot:codex/deleted:1:expired": ["weekly"],
        ], forKey: key)
        rig.launch()

        let prefs = Preferences(defaults: rig.defaults)
        #expect(rig.store.hiddenPopoverWindowIDs(for: rig.key) == ["weekly", "fiveHour"])
        #expect(prefs.popoverHiddenWindows == [rig.key: ["fiveHour", "weekly"]])
        #expect(prefs.legacyPopoverHiddenWindows == nil)
    }

    private func makeStore(
        _ accounts: [ProviderAccount], prefs: Preferences, registry: AccountRegistry? = nil
    ) -> UsageStore {
        let providers = accounts.map { account in
            DemoUsageProvider(id: .claude, displayName: "Claude", snapshot: DemoFixture.claudeSnapshot, accountID: account.id)
        }
        return UsageStore(providers: providers, preferences: prefs, accounts: registry == nil ? accounts : nil,
                          accountRegistry: registry, now: { DemoFixture.now })
    }
}
