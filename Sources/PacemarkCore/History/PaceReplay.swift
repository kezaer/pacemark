import Foundation

/// `--replay-pace <scenario>` (P3/P4 R13.1, package 2): synthetic readings run through a real
/// `UsageStore` merge, the real default-login ownership, the real history recorder and the real
/// pace coach (tier machine, owed moments, delivery contract). Prints the decision timeline and
/// every banner the coach would post. Nothing reaches the system: the coordinator posts to an
/// in-memory recorder. The pace switches are on and Applies to covers every family, so 5-hour
/// scenarios show their moments too. Scenarios use invented accounts only; the harness never
/// reads the user's history file, so no real data can reach its output (R12).
public enum PaceReplayScenario: String, CaseIterable, Sendable {
    case fastThenRecoverWeek = "fast-then-recover-week"
    case boundaryHover = "boundary-hover"
    case idleAccount = "idle-account"
    case gapOverSleep = "gap-over-sleep"
    case fiveHourWindow = "five-hour-window"
    case openCodeRolling = "opencode-rolling"
    case accountSwitch = "account-switch"
    case correctionVsRefill = "correction-vs-refill"
    case slowBurnW2 = "slow-burn-w2"
    case steadyOnPaceWeek = "steady-on-pace-week"
    case fiveHourAvailableGap = "five-hour-available-gap"
    case busyThenStall = "busy-then-stall"
    case copilotStaleEvidence = "copilot-stale-evidence"
    case monthlyDayPrecision = "monthly-day-precision"
    case nonMonotoneMidCycle = "non-monotone-mid-cycle"
    case grokBillingResolution = "grok-billing-resolution"
    case outOfQuotaWeek = "out-of-quota-week"
    case slowThenBackOnPace = "slow-then-back-on-pace"
    case secondVeryFast = "second-very-fast"
    case lateExhaustion = "late-exhaustion"
    case yellowOnlyDip = "yellow-only-dip"
    case sideFlip = "side-flip"
    case weekTwoRefill = "week-two-refill"

    public var summary: String {
        switch self {
        case .fastThenRecoverWeek: "A weekly limit used fast for two days, then idle until back on pace."
        case .boundaryHover: "Readings hovering at the green limit: confirmation and recovery-only hysteresis."
        case .idleAccount: "An account that never uses its weekly limit: red slow, but W2 never opens and the next cycle is unknown."
        case .gapOverSleep: "A candidate broken by sleep: wake, gap, a failed poll that records nothing, and a split plateau."
        case .fiveHourWindow: "A 5-hour window with 5-minute polls, then a refill into the next window."
        case .openCodeRolling: "OpenCode's rolling 5-hour window beside its scheduled weekly, recorded under the account key."
        case .accountSwitch: "The default login moves A → B → A: each account keeps its own series and tier state."
        case .correctionVsRefill: "A deadline correction, a refill and a skipped cycle: only the refill is adjacent."
        case .slowBurnW2: "A weekly limit used at 40% of the even rate: red slow from a third in, W2 opens when e reaches 0.50."
        case .steadyOnPaceWeek: "An on-pace week polled 16 hours a day: each morning is after a gap, nothing is confirmed."
        case .fiveHourAvailableGap: "Antigravity's 5-hour pool runs out, sits unused past its reset, then starts a new session."
        case .busyThenStall: "Usage rises every poll for two hours, then stops: polls after the last rise accumulate."
        case .copilotStaleEvidence: "Copilot's monthly window goes stale while readings keep arriving: nothing stale is recorded."
        case .monthlyDayPrecision: "A Cursor billing month with a day-only deadline: a same-day shift stays in the cycle."
        case .nonMonotoneMidCycle: "A weekly value falls mid-cycle with the same deadline: the cycle is marked non-monotone."
        case .grokBillingResolution: "Grok's billing month: an omitted zero proves nothing (whole %), used ÷ limit is fractional."
        case .outOfQuotaWeek: "A weekly limit used very fast until the source reports it limited on day 4: W1, then W3 once."
        case .slowThenBackOnPace: "A weekly limit barely used for three days, then caught up: red slow, then P2 once (W2 ships later)."
        case .secondVeryFast: "Three red stints in one week: W1, a second W1 held by the D/7 cooldown, then none (two per cycle)."
        case .lateExhaustion: "On pace all week, then 100% with less than a tenth of the window left: no W3 (e > 0.90)."
        case .yellowOnlyDip: "A day a little fast (yellow), then back on pace: no warning and no praise."
        case .sideFlip: "Very fast for two days, then unread until it lands on the slow side of green: no P2 (same-side rule)."
        case .weekTwoRefill: "An on-pace week that refills into week two: the cycle ends with adjacent refill evidence (for P4/F1)."
        }
    }
}

/// One timeline of decisions, as printed.
public struct PaceReplayTimeline: Sendable, Equatable {
    public let scenario: PaceReplayScenario
    public let lines: [String]
    /// Every decision, in order, keyed by series (owner alias and window), for tests.
    public let decisions: [Entry]
    /// Every banner the coach posted, in order.
    public let banners: [PaceReplay.Banner]

    public struct Entry: Sendable, Equatable {
        public let offset: TimeInterval
        public let series: String
        public let decision: PaceCoachDecision
    }

    public var text: String { lines.joined(separator: "\n") }
}

@MainActor
public enum PaceReplay {
    /// A fixed Monday 00:00 UTC, so every run prints the same timeline.
    static let start = Date(timeIntervalSince1970: 1_798_934_400)

    public static func run(_ scenario: PaceReplayScenario) async -> PaceReplayTimeline {
        await Runner(scenario: scenario, script: script(for: scenario)).run()
    }

    // MARK: Scripts

    enum Value {
        case used(Double)
        /// Signed deviation in points (negative: fast), turned into percent used at the
        /// reading's elapsed fraction.
        case deviation(Double)
    }

    struct Window {
        var kind: WindowKind
        var value: Value
        /// Seconds from `start`.
        var deadline: TimeInterval
        var behavior: WindowBehavior = .scheduled
        var limited = false
        /// S5: the deadline's precision (Cursor's day-only date).
        var precision: ResetPrecision = .exact
        /// S5: when set, the window is stale since this many seconds from `start` (Copilot's
        /// evidence that has stopped advancing); nil is live.
        var staleSince: TimeInterval?
        /// When set, the source gives no deadline at all.
        var noDeadline = false
        /// P7: the source's resolution when the provider decides it per reading (Grok).
        var quantum: UInt8?
    }

    enum Step {
        case read(at: TimeInterval, account: String?, windows: [Window])
        case fail(at: TimeInterval)
        case wake(at: TimeInterval)
        case tolerance(PaceTolerance)
        case note(String)
    }

    struct Script {
        var provider: ProviderID
        var intervalMinutes: Int
        var tolerance: PaceTolerance = .default
        var steps: [Step]
    }

    static let hour: TimeInterval = 3_600
    static let day: TimeInterval = 86_400
    static let week: TimeInterval = 7 * day

    static func script(for scenario: PaceReplayScenario) -> Script {
        switch scenario {
        case .fastThenRecoverWeek:
            // Two days at 25%/day, two idle days, then steady to 92%: hourly polls.
            let steps = stride(from: 0.0, through: 7 * 24 - 1, by: 1).map { hours -> Step in
                let days = hours / 24
                let used = days < 2 ? days * 25 : (days < 4 ? 50 : 50 + (days - 4) * 14)
                return .read(at: hours * hour, account: "work", windows: [Window(kind: .weekly, value: .used(used), deadline: week)])
            }
            return Script(provider: .codex, intervalMinutes: 60, steps: steps)
        case .boundaryHover:
            // Three hours apart, the most a 60-minute poll allows without a gap, and every
            // step moves the deviation by less than the clock does, so the value keeps rising.
            let first: [Double] = [-9.5, -10.5, -9.9, -10.5, -10.6, -9.0, -8.5, -7.9, -7.5, -10.3, -10.1,
                                   -8.4, -7.0, -5.5, -4.0, -2.5, -1.5]
            let second: [Double] = [-1.6, -1.2, -0.9, -0.5, -0.4, -1.1, -1.2]
            let read = { (index: Int, deviation: Double) -> Step in
                .read(at: (24 + 3 * Double(index)) * hour, account: "work",
                      windows: [Window(kind: .weekly, value: .deviation(deviation), deadline: week)])
            }
            return Script(provider: .codex, intervalMinutes: 60,
                          steps: [.note("Green limit 10, yellow 20: h = 2 points")]
                            + first.enumerated().map(read)
                            + [.tolerance(PaceTolerance(greenLimit: 1, yellowLimit: 2)),
                               .note("Tolerance 1/2, the legal minimum: h = 0.5 points")]
                            + second.enumerated().map { read(first.count + $0, $1) })
        case .idleAccount:
            var steps = stride(from: 0.0, through: 7 * 24 - 1, by: 1).map { hours -> Step in
                .read(at: hours * hour, account: "idle", windows: [Window(kind: .weekly, value: .used(0), deadline: week)])
            }
            steps.append(.note("W2 needs at least 1 point used, so an idle account never opens it"))
            steps.append(.note("The deadline moves a week on, but 0% → 0% is no refill evidence"))
            steps += (0..<3).map { index in
                .read(at: week + Double(index) * hour, account: "idle",
                      windows: [Window(kind: .weekly, value: .used(0), deadline: 2 * week)])
            }
            return Script(provider: .codex, intervalMinutes: 60, steps: steps)
        case .gapOverSleep:
            let window = { (hours: Double, deviation: Double) -> Step in
                .read(at: hours * hour, account: "work", windows: [Window(kind: .weekly, value: .deviation(deviation), deadline: week)])
            }
            return Script(provider: .codex, intervalMinutes: 5, steps: [
                window(48, -5), window(48 + 5.0 / 60, -5), window(48 + 10.0 / 60, -12),
                .note("Lid closed for 8 hours"),
                .wake(at: 56 * hour + 60),
                .fail(at: 56 * hour + 120),
            ] + stride(from: 5.0, through: 35, by: 5).map { window(56 + $0 / 60, -12) } + [
                .note("Polling stops for 30 minutes (> 20 min gap threshold) in a confirmed stint"),
                window(57 + 5.0 / 60, -12),
            ])
        case .fiveHourWindow:
            var steps: [Step] = stride(from: 0.0, through: 295, by: 5).map { minutes in
                // P7 (fix round 2): Claude's panel reports whole percentages.
                let used = min(100, (minutes * 0.5).rounded(.down))
                return .read(at: minutes * 60, account: "work",
                             windows: [Window(kind: .fiveHour, value: .used(used), deadline: 5 * hour)])
            }
            steps.append(.note("The window refills: deadline +5 h and the value drops"))
            steps += stride(from: 300.0, through: 320, by: 5).map { minutes in
                .read(at: minutes * 60, account: "work",
                      windows: [Window(kind: .fiveHour, value: .used(((minutes - 300) / 5).rounded(.down)), deadline: 10 * hour)])
            }
            return Script(provider: .claude, intervalMinutes: 5, steps: steps)
        case .openCodeRolling:
            let monthly = WindowKind.billingPeriod(label: "Monthly", duration: 30 * day)
            let steps = stride(from: 0.0, through: 120, by: 10).map { minutes -> Step in
                let rolling = [20.0, 24, 28, 31, 26, 22, 18, 23, 27, 25, 21, 19, 22][Int(minutes / 10)]
                return .read(at: 3 * day + minutes * 60, account: nil, windows: [
                    Window(kind: .fiveHour, value: .used(rolling), deadline: 3 * day + minutes * 60 + 5 * hour, behavior: .rolling),
                    Window(kind: .weekly, value: .used(30 + minutes / 60), deadline: week),
                    Window(kind: monthly, value: .used(12 + minutes / 120), deadline: 30 * day),
                ])
            }
            return Script(provider: .opencode, intervalMinutes: 10, steps: [
                .note("No identity: every window is recorded under the account key (R1)"),
                .note("The rolling 5-hour value falls and its deadline moves every poll: no new cycle, not non-monotone"),
                .note("R7: a rolling window has no pace tier, on the meter or in the coach: every reading is not pace-eligible"),
            ] + steps)
        case .accountSwitch:
            let read = { (hours: Double, account: String, used: Double) -> Step in
                .read(at: hours * hour, account: account, windows: [Window(kind: .weekly, value: .used(used), deadline: week)])
            }
            return Script(provider: .codex, intervalMinutes: 60, steps: [
                read(24, "a", 40), read(25, "a", 42), read(26, "a", 44),
                .note("The default login becomes account B"),
                read(27, "b", 5), read(28, "b", 6),
                .note("The default login is account A again"),
                read(29, "a", 46), read(30, "a", 47),
            ])
        case .correctionVsRefill:
            let read = { (hours: Double, used: Double, deadline: TimeInterval) -> Step in
                .read(at: hours * hour, account: "work", windows: [Window(kind: .weekly, value: .used(used), deadline: deadline)])
            }
            return Script(provider: .codex, intervalMinutes: 60, steps: [
                read(100, 60, week), read(101, 61, week),
                .note("Correction: the deadline moves 3 hours, the value does not drop"),
                read(102, 61, week + 3 * hour),
                .note("Refill: the deadline moves one week on and the value drops"),
                read(7 * 24 + 4, 2, 2 * week + 3 * hour), read(7 * 24 + 5, 3, 2 * week + 3 * hour),
                .note("Skip: two weeks pass unread; deadline +2 weeks with a drop is not adjacent"),
                read(21 * 24 + 4, 1, 4 * week + 3 * hour),
            ])
        case .slowBurnW2:
            let steps = stride(from: 0.0, through: 7 * 24 - 1, by: 1).map { hours -> Step in
                .read(at: hours * hour, account: "work",
                      windows: [Window(kind: .weekly, value: .used(hours / 168 * 40), deadline: week)])
            }
            return Script(provider: .codex, intervalMinutes: 60, steps: steps)
        case .steadyOnPaceWeek:
            var steps: [Step] = []
            for day in 0..<7 {
                let morning: TimeInterval = Double(day) * Self.day + 7 * hour
                if day > 0 { steps.append(.wake(at: morning - 60)) }
                for hourOfDay in stride(from: 7.0, to: 23, by: 1) {
                    let at: TimeInterval = Double(day) * Self.day + hourOfDay * hour
                    // Half a point ahead of even use all week: the value rises with the clock.
                    let window = Window(kind: .weekly, value: .deviation(-0.5), deadline: week)
                    steps.append(.read(at: at, account: "work", windows: [window]))
                }
            }
            return Script(provider: .codex, intervalMinutes: 60, steps: steps)
        case .fiveHourAvailableGap:
            let kind = AntigravityProvider.windowKind(.gemini, .fiveHour)
            // P1 (fix round 2): fast enough to reach red fast, then 100% well before the reset.
            var steps: [Step] = stride(from: 0.0, through: 290, by: 10).map { minutes in
                .read(at: minutes * 60, account: nil,
                      windows: [Window(kind: kind, value: .used(min(100, minutes / 2)), deadline: 5 * hour)])
            }
            steps.append(.note("The pool resets at 5 h; unused, Antigravity keeps reporting the elapsed reset"))
            steps += stride(from: 360.0, through: 400, by: 10).map { minutes in
                .read(at: minutes * 60, account: nil, windows: [Window(kind: kind, value: .used(0), deadline: 5 * hour)])
            }
            steps.append(.note("The first prompt starts a session that runs 5 hours from now"))
            steps += stride(from: 410.0, through: 440, by: 10).map { minutes in
                .read(at: minutes * 60, account: nil,
                      windows: [Window(kind: kind, value: .used((minutes - 400) / 5), deadline: 410 * 60 + 5 * hour)])
            }
            return Script(provider: .antigravity, intervalMinutes: 10, steps: steps)
        case .busyThenStall:
            var steps: [Step] = stride(from: 0.0, through: 120, by: 5).map { minutes in
                .read(at: 2 * Self.day + minutes * 60, account: "work",
                      windows: [Window(kind: .weekly, value: .used(30 + minutes / 10), deadline: week)])
            }
            steps.append(.note("Usage stops; polls keep arriving every 5 minutes"))
            steps += stride(from: 125.0, through: 165, by: 5).map { minutes in
                .read(at: 2 * Self.day + minutes * 60, account: "work",
                      windows: [Window(kind: .weekly, value: .used(42), deadline: week)])
            }
            return Script(provider: .codex, intervalMinutes: 5, steps: steps)
        case .copilotStaleEvidence:
            let monthly = WindowKind.billingPeriod(label: "Monthly", duration: 30 * Self.day)
            var steps: [Step] = stride(from: 0.0, through: 30, by: 10).map { minutes in
                .read(at: 10 * Self.day + minutes * 60, account: "octo",
                      windows: [Window(kind: monthly, value: .used(20 + minutes / 30), deadline: 30 * Self.day)])
            }
            steps.append(.note("The session logs stop advancing: the window turns stale 15 minutes after its evidence"))
            steps += stride(from: 40.0, through: 70, by: 10).map { minutes in
                .read(at: 10 * Self.day + minutes * 60, account: "octo",
                      windows: [Window(kind: monthly, value: .used(21), deadline: 30 * Self.day,
                                       staleSince: 10 * Self.day + 30 * 60)])
            }
            return Script(provider: .copilot, intervalMinutes: 10, steps: steps)
        case .monthlyDayPrecision:
            let monthly = WindowKind.billingPeriod(label: "Included", duration: 30 * Self.day)
            return Script(provider: .cursor, intervalMinutes: 60, steps: [
                .read(at: 10 * Self.day, account: "work",
                      windows: [Window(kind: monthly, value: .used(30), deadline: 30 * Self.day, precision: .day)]),
                .read(at: 10 * Self.day + hour, account: "work",
                      windows: [Window(kind: monthly, value: .used(31), deadline: 30 * Self.day, precision: .day)]),
                .note("The billing date is re-read as a time 20 hours later on the same day: same cycle"),
                .read(at: 10 * Self.day + 2 * hour, account: "work",
                      windows: [Window(kind: monthly, value: .used(31), deadline: 30 * Self.day + 20 * hour, precision: .day)]),
                .note("The month renews: deadline +30 days and the value drops"),
                .read(at: 30 * Self.day + 21 * hour, account: "work",
                      windows: [Window(kind: monthly, value: .used(1), deadline: 60 * Self.day + 20 * hour, precision: .day)]),
            ])
        case .grokBillingResolution:
            // P2/P7 (fix round 2): the resolution GrokProvider sets per payload branch.
            let monthly = WindowKind.billingPeriod(label: "Monthly", duration: 30 * Self.day)
            let read = { (hours: Double, used: Double, quantum: UInt8) -> Step in
                .read(at: 10 * Self.day + hours * hour, account: "work",
                      windows: [Window(kind: monthly, value: .used(used), deadline: 30 * Self.day, quantum: quantum)])
            }
            return Script(provider: .grok, intervalMinutes: 60, steps: [
                .note("The percentage is omitted with a period: the protobuf default 0, whole percent"),
                read(0, 0, UtilizationQuantum.wholePercent), read(1, 0, UtilizationQuantum.wholePercent),
                .note("Credits are used: used ÷ limit, fractional"),
                read(2, 0.25, UtilizationQuantum.fractional), read(3, 0.75, UtilizationQuantum.fractional),
            ])
        case .outOfQuotaWeek:
            // 30%/day from Monday 00:00: red fast within the first day, 100% at day 3 08:00.
            let steps = stride(from: 0.0, through: 5 * 24, by: 1).map { hours -> Step in
                let used = min(100, hours / 24 * 30)
                return .read(at: hours * hour, account: "work",
                             windows: [Window(kind: .weekly, value: .used(used), deadline: week, limited: !(used < 100))])
            }
            return Script(provider: .codex, intervalMinutes: 60, steps: steps)
        case .slowThenBackOnPace:
            // 2%/day for three days (red slow), 30%/day for two, then the even rate.
            let steps = stride(from: 0.0, through: 6 * 24, by: 1).map { hours -> Step in
                let days = hours / 24
                let used = days < 3 ? days * 2 : (days < 5 ? 6 + (days - 3) * 30 : 66 + (days - 5) * 100 / 7)
                return .read(at: hours * hour, account: "work", windows: [Window(kind: .weekly, value: .used(used), deadline: week)])
            }
            return Script(provider: .codex, intervalMinutes: 60, steps: steps)
        case .secondVeryFast:
            let read = { (hours: Double, used: Double) -> Step in
                .read(at: hours * hour, account: "work", windows: [Window(kind: .weekly, value: .used(used), deadline: week)])
            }
            var steps: [Step] = [read(0, 0), read(17, 30.3)]
            steps += stride(from: 18.0, through: 40, by: 1).map { read($0, 30.9) }
            steps.append(.note("A second red stint 23 hours after the first W1: held by the 24-hour cooldown"))
            steps.append(read(40.5, 60))
            steps += stride(from: 41.0, through: 89, by: 1).map { read($0, 60) }
            steps.append(.note("A third red stint: the cycle's two W1s are spent"))
            steps += stride(from: 90.0, through: 92, by: 1).map { read($0, 95) }
            return Script(provider: .codex, intervalMinutes: 60, steps: steps)
        case .lateExhaustion:
            var steps = stride(from: 0.0, through: 154, by: 1).map { hours -> Step in
                .read(at: hours * hour, account: "work", windows: [Window(kind: .weekly, value: .used(hours / 168 * 100), deadline: week)])
            }
            steps.append(.note("100% at e = 0.92: too late to be early"))
            steps += [155.0, 156].map {
                .read(at: $0 * hour, account: "work", windows: [Window(kind: .weekly, value: .used(100), deadline: week)])
            }
            return Script(provider: .codex, intervalMinutes: 60, steps: steps)
        case .yellowOnlyDip:
            let steps = stride(from: 0.0, through: 96, by: 1).map { hours -> Step in
                let even = hours / 168 * 100
                let used = hours < 24 ? even : (hours < 48 ? even + 14 : max(even, 48.0 / 168 * 100 + 14))
                return .read(at: hours * hour, account: "work", windows: [Window(kind: .weekly, value: .used(used), deadline: week)])
            }
            return Script(provider: .codex, intervalMinutes: 60, steps: steps)
        case .sideFlip:
            var steps = stride(from: 0.0, through: 40, by: 1).map { hours -> Step in
                .read(at: hours * hour, account: "work", windows: [Window(kind: .weekly, value: .used(hours / 24 * 30), deadline: week)])
            }
            steps.append(.note("Unread for 60 hours; it comes back green on the slow side (+4.5)"))
            steps += [(100.0, 55.0), (101, 55.6)].map { hours, used in
                .read(at: hours * hour, account: "work", windows: [Window(kind: .weekly, value: .used(used), deadline: week)])
            }
            return Script(provider: .codex, intervalMinutes: 60, steps: steps)
        case .weekTwoRefill:
            var steps = stride(from: 0.0, through: 167, by: 1).map { hours -> Step in
                .read(at: hours * hour, account: "work", windows: [Window(kind: .weekly, value: .used(hours / 168 * 100 - 1), deadline: week)])
            }
            steps.append(.note("The week refills: deadline +1 week, value drops"))
            steps += stride(from: 168.5, through: 171.5, by: 1).map { hours in
                .read(at: hours * hour, account: "work",
                      windows: [Window(kind: .weekly, value: .used(max(0, (hours - 168) / 168 * 100)), deadline: 2 * week)])
            }
            return Script(provider: .codex, intervalMinutes: 60, steps: steps)
        case .nonMonotoneMidCycle:
            let read = { (hours: Double, used: Double) -> Step in
                .read(at: hours * hour, account: "work", windows: [Window(kind: .weekly, value: .used(used), deadline: week)])
            }
            return Script(provider: .codex, intervalMinutes: 60, steps: [
                read(48, 30), read(49, 31), read(50, 32),
                .note("The provider corrects its count down by 5 points; the deadline is unchanged"),
                read(51, 27), read(52, 28),
            ])
        }
    }

    // MARK: Runner

    final class ReplayClock: @unchecked Sendable { // guarded by `lock`
        private let lock = NSLock()
        private var date: Date
        init(_ date: Date) { self.date = date }
        func now() -> Date { lock.withLock { date } }
        func set(_ date: Date) { lock.withLock { self.date = date } }
    }

    final class ReplayProvider: UsageProvider, @unchecked Sendable { // guarded by `lock`
        let id: ProviderID
        let displayName: String
        /// Like the real providers: OpenCode and Antigravity cannot name a login.
        var reportsAccountIdentity: Bool { id != .opencode && id != .antigravity }
        private let lock = NSLock()
        private var snapshot: UsageSnapshot
        init(id: ProviderID) {
            self.id = id
            displayName = id.displayName
            snapshot = .pending(for: id)
        }
        func set(_ snapshot: UsageSnapshot) { lock.withLock { self.snapshot = snapshot } }
        func fetchSnapshot() async -> UsageSnapshot { lock.withLock { snapshot } }
    }

    struct Recorded {
        let ref: HistorySeriesRef
        let observation: HistoryObservation
        let outcome: HistoryRecordOutcome
    }

    struct Evaluated {
        let ref: PaceLimitRef
        let reading: PaceCoachReading
        let decisions: [PaceCoachDecision]
    }

    /// The replay's poster: accepts every banner and keeps it, so the timeline can print it.
    final class ReplayPoster: NotificationPosting, @unchecked Sendable { // guarded by `lock`
        private let lock = NSLock()
        private var contents: [NotificationContent] = []
        var posted: [NotificationContent] { lock.withLock { contents } }
        func post(_ content: NotificationContent) async -> Bool {
            lock.withLock { contents.append(content) }
            return true
        }
    }

    /// Runs a coalescing flush when the replay clock reaches it.
    final class ReplayScheduler: PaceCoachScheduling, @unchecked Sendable { // main actor only
        let clock: ReplayClock
        private var work: [(due: Date, run: @MainActor () -> Void)] = []
        init(clock: ReplayClock) { self.clock = clock }
        @MainActor func schedule(after delay: TimeInterval, _ work: @escaping @MainActor () -> Void) {
            self.work.append((clock.now().addingTimeInterval(delay), work))
        }
        @MainActor func runDue() {
            let now = clock.now()
            let due = work.filter { !($0.due > now) }
            work.removeAll { !($0.due > now) }
            for item in due { item.run() }
        }
    }

    /// A banner as the timeline and tests see it.
    public struct Banner: Sendable, Equatable {
        public let offset: TimeInterval
        public let content: NotificationContent
    }

    @MainActor
    final class Runner {
        let scenario: PaceReplayScenario
        let script: Script
        let clock = ReplayClock(PaceReplay.start)
        let provider: ReplayProvider
        let store: UsageStore
        var tolerance: PaceTolerance
        var buffer: [Recorded] = []
        var states: [HistorySeriesKey: PaceTierState] = [:]
        var aliases: [HistoryOwner: String] = [:]
        var keyAliases: [HistoryOwner: String] = [:]
        var lines: [String] = []
        var entries: [PaceReplayTimeline.Entry] = []
        var quiet = 0
        var lastOwner: [AccountKey: HistoryOwner] = [:]

        init(scenario: PaceReplayScenario, script: Script) {
            self.scenario = scenario
            self.script = script
            tolerance = script.tolerance
            provider = ReplayProvider(id: script.provider)
            // A2: one memory suite for everything the replay stores, never the caller's defaults.
            let defaults = DemoMemoryDefaults()
            let preferences = Preferences(defaults: defaults)
            preferences.pollIntervalMinutes = script.intervalMinutes
            // OpenCode's surface is off by default; a replay always reads its provider.
            if let surface = UsageSurface.subscription(for: script.provider) {
                preferences.setSurfaceEnabled(true, for: surface)
            }
            let clock = self.clock
            preferences.paceSettings.tolerance = script.tolerance
            preferences.paceSettings.sameOnBothSides = script.tolerance.below == script.tolerance.above
            preferences.reminderScope = Set(ReminderScope.allCases)
            // Keep the replay timeline focused on pace banners.
            preferences.useItUpRemindersEnabled = false
            preferences.bankedResetNotificationsEnabled = false
            let history = UsageHistoryStore(persistence: InMemoryUsageHistoryPersistence(), now: { clock.now() })
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(identifier: "UTC") ?? .gmt
            utc.locale = Locale(identifier: "en_US_POSIX")
            scheduler = ReplayScheduler(clock: clock)
            let coach = PaceCoachCoordinator(poster: poster, scheduler: scheduler, calendar: utc, now: { clock.now() })
            coordinator = NotificationCoordinator(
                poster: poster, useItUpLedger: UseItUpLedger(defaults: defaults),
                bankedResetBaseline: BankedResetNotificationBaseline(defaults: defaults), paceCoach: coach
            )
            store = UsageStore(
                providers: [provider],
                preferences: preferences,
                defaultLoginRecords: DemoDefaultLoginRecordStore(),
                notificationCoordinator: coordinator,
                usageHistory: history,
                now: { clock.now() }
            )
            historyStore = history
        }

        private var historyStore: UsageHistoryStore!
        let poster = ReplayPoster()
        let scheduler: ReplayScheduler
        let coordinator: NotificationCoordinator
        var evaluated: [Evaluated] = []
        var banners: [Banner] = []

        func run() async -> PaceReplayTimeline {
            historyStore.didRecord = { [weak self] ref, observation, outcome in
                self?.buffer.append(Recorded(ref: ref, observation: observation, outcome: outcome))
            }
            coordinator.paceCoach.didEvaluate = { [weak self] ref, reading, decisions in
                self?.evaluated.append(Evaluated(ref: ref, reading: reading, decisions: decisions))
            }
            lines.append("pace replay: \(scenario.rawValue)")
            lines.append(scenario.summary)
            lines.append("provider \(script.provider.raw) · poll every \(script.intervalMinutes) min · tolerance \(describe(tolerance))")
            lines.append("time        series                 used     e      d       decisions")
            for step in script.steps {
                switch step {
                case .read(let offset, let account, let windows):
                    clock.set(PaceReplay.start.addingTimeInterval(offset))
                    scheduler.runDue()
                    provider.set(snapshot(at: offset, account: account, windows: windows))
                    await store.refreshAll()
                    await coordinator.waitForPendingPosts()
                    if buffer.isEmpty {
                        endQuiet()
                        lines.append("\(time(offset))  -- live reading with no live window: nothing recorded")
                    }
                    flushBuffer(at: offset)
                    printBanners(at: offset)
                case .fail(let offset):
                    clock.set(PaceReplay.start.addingTimeInterval(offset))
                    provider.set(.stale(for: script.provider, reason: .transient("Replay failed poll")))
                    await store.refreshAll()
                    let recorded = buffer.count
                    flushBuffer(at: offset)
                    endQuiet()
                    lines.append("\(time(offset))  -- failed poll: \(recorded) observations recorded")
                case .wake(let offset):
                    clock.set(PaceReplay.start.addingTimeInterval(offset))
                    store.systemDidWake()
                    endQuiet()
                    lines.append("\(time(offset))  -- system wake: every series' next reading is after a gap")
                case .tolerance(let next):
                    endQuiet()
                    lines.append("            -- tolerance \(describe(tolerance)) → \(describe(next))")
                    tolerance = next
                    var settings = store.paceSettings
                    settings.tolerance = next
                    settings.sameOnBothSides = next.below == next.above
                    store.setPaceSettings(settings)
                case .note(let text):
                    endQuiet()
                    lines.append("            -- \(text)")
                }
            }
            endQuiet()
            lines.append("history at the end:")
            for series in historyStore.state.series.values.sorted(by: { (alias($0.owner), $0.windowID) < (alias($1.owner), $1.windowID) }) {
                lines.append(describe(series))
            }
            lines.append("banners posted: \(banners.count)")
            return PaceReplayTimeline(scenario: scenario, lines: lines, decisions: entries, banners: banners)
        }

        private func snapshot(at offset: TimeInterval, account: String?, windows: [Window]) -> UsageSnapshot {
            let now = PaceReplay.start.addingTimeInterval(offset)
            let usageWindows = windows.map { window -> UsageWindow in
                let deadline = PaceReplay.start.addingTimeInterval(window.deadline)
                let used: Double
                switch window.value {
                case .used(let value):
                    used = value
                case .deviation(let deviation):
                    let duration = MenuBarPace.duration(for: window.kind) ?? 1
                    let elapsed = 1 - min(duration, max(0, deadline.timeIntervalSince(now))) / duration
                    used = min(100, max(0, elapsed * 100 - deviation))
                }
                let freshness: UsageWindowFreshness = window.staleSince
                    .map { .stale(observedAt: PaceReplay.start.addingTimeInterval($0)) } ?? .live
                return UsageWindow(kind: window.kind, utilization: used,
                                   resetSchedule: window.noDeadline ? .unresolved(.absent) : .scheduled(deadline),
                                   freshness: freshness, isLimited: window.limited, behavior: window.behavior,
                                   resetPrecision: window.precision,
                                   utilizationQuantumTenths: window.quantum ?? quantum(for: used))
            }
            return UsageSnapshot(
                providerID: script.provider, windows: usageWindows, planLabel: nil, capturedAt: now, freshness: .live,
                identity: account.map { .known(identity($0)) }
            )
        }

        /// P7: the resolution each provider's boundary sets (Claude whole percent; Antigravity
        /// and Copilot fractional; others as delivered).
        private func quantum(for used: Double) -> UInt8 {
            switch script.provider {
            case .claude: UtilizationQuantum.wholePercent
            case .antigravity, .copilot: UtilizationQuantum.fractional
            default: UtilizationQuantum.asDelivered(used)
            }
        }

        private func identity(_ account: String) -> AccountIdentity {
            switch script.provider {
            case .claude:
                // A fixed, invented UUID per account name, so every run prints the same output.
                let hex = account.utf8.prefix(6).map { String(format: "%02x", $0) }.joined()
                let suffix = hex + String(repeating: "0", count: 12 - hex.count)
                return AccountIdentity.claude(accountUUID: "00000000-0000-4000-8000-\(suffix)", organizationUUID: nil)!
            case .copilot:
                return AccountIdentity.copilot(login: "replay-\(account)")!
            case .cursor:
                return AccountIdentity.cursor(email: "replay-\(account).invalid")!
            case .grok:
                return AccountIdentity.grok(email: "replay-\(account).invalid")!
            default:
                return AccountIdentity.codex(accountID: "replay-\(account)")!
            }
        }

        private func flushBuffer(at offset: TimeInterval) {
            let recorded = buffer
            buffer = []
            var evaluations = evaluated
            evaluated = []
            for item in recorded {
                let seriesName = "\(alias(item.ref)) \(item.observation.windowID)"
                let reading = PaceCoachReading(observation: item.observation, outcome: item.outcome)
                // The coach's own decisions for this observation; none for a window it does not
                // evaluate (hidden from the display, or a merged-away row).
                let match = evaluations.firstIndex {
                    $0.ref.owner == item.ref.owner && $0.ref.windowID == item.observation.windowID
                        && $0.reading.observedAt == reading.observedAt
                }
                let decisions = match.map { evaluations.remove(at: $0).decisions } ?? []
                for decision in decisions {
                    entries.append(PaceReplayTimeline.Entry(offset: offset, series: seriesName, decision: decision))
                }
                var tags = historyTags(item.outcome)
                if let previous = lastOwner[item.ref.slot], previous != item.ref.owner {
                    tags.append("[history: \(item.ref.slot.description) now writes as \(alias(item.ref))]")
                }
                lastOwner[item.ref.slot] = item.ref.owner
                let interesting = decisions.filter { decision in
                    if case .ineligible = decision { return false }
                    return true
                }
                guard !interesting.isEmpty || !tags.isEmpty else {
                    quiet += 1
                    continue
                }
                endQuiet()
                let deviation = reading.pace(tolerance)?.deviationTenths
                let ineligible = decisions.contains(.ineligible)
                let text = (tags + interesting.map(describe) + (ineligible ? ["not pace-eligible"] : []))
                    .joined(separator: "; ")
                lines.append("\(time(offset))  \(pad(seriesName, 21))  \(pad(percent(reading.usedPercent), 7))  "
                    + "\(pad(reading.elapsed.map { String(format: "%.2f", $0) } ?? "–", 5))  "
                    + "\(pad(ineligible ? "–" : deviation.map(signedPoints) ?? "–", 6))  \(text)")
            }
        }

        private func printBanners(at offset: TimeInterval) {
            let posted = poster.posted
            guard posted.count > banners.count else { return }
            for content in posted[banners.count...] {
                endQuiet()
                banners.append(Banner(offset: offset, content: content))
                let level = content.level == .active ? "with sound" : "silent"
                lines.append("\(time(offset))  BANNER (\(level)) \(content.title) — \(content.body)")
            }
        }

        private func endQuiet() {
            guard quiet > 0 else { return }
            lines.append("            (\(quiet) quiet reading\(quiet == 1 ? "" : "s"): recorded, no decision)")
            quiet = 0
        }

        private func historyTags(_ outcome: HistoryRecordOutcome) -> [String] {
            var tags: [String] = []
            switch outcome.cycle {
            case .first: tags.append("[history: new series]")
            case .continuing: break
            case .began(.refill): tags.append("[history: new cycle, refill evidence]")
            case .began(.unknown): tags.append("[history: new cycle, unknown (correction or skip)]")
            case .began(.firstObservation): tags.append("[history: new cycle]")
            }
            if outcome.afterGap { tags.append("[history: after a gap]") }
            if outcome.valueFell { tags.append("[history: value fell, non-monotone]") }
            return tags
        }

        private func describe(_ decision: PaceCoachDecision) -> String {
            switch decision {
            case .baselined(let tier): "baselined \(tier) (silent)"
            case .rebaselined(let tier): "rebaselined \(tier) (silent)"
            case .candidateStarted(let tier): "candidate \(tier) (1/2)"
            case .candidateHeld(let tier, let count): "candidate \(tier) held (\(count)/2, span not reached)"
            case .candidateDropped(let tier, let reason): "candidate \(tier) dropped (\(reason.rawValue))"
            case .confirmed(let from, let to): "CONFIRMED \(from) → \(to)"
            case .heldByHysteresis(let raw, let confirmed): "meter reads \(raw), \(confirmed) holds (recovery needs h past the limit)"
            case .cycleEnded(let start, let last, let exhausted):
                "cycle ended (\(start == .refill ? "refill" : "unknown")), last tier \(last)\(exhausted ? ", ran out" : "")"
            case .gateOpened(let moment, let elapsed):
                PaceCoachMoment.shipped.contains(moment)
                    ? "\(moment.rawValue) gate open at e \(String(format: "%.2f", elapsed))"
                    : "\(moment.rawValue) gate open at e \(String(format: "%.2f", elapsed)) (not shipped yet, nothing posts)"
            case .exhaustionObserved: "exhaustion observed"
            case .ineligible: "not pace-eligible"
            case .stintClosed(let stint):
                "stint closed (\(stint.direction == .fast ? "fast" : "slow"), peak \(signedPoints(stint.direction == .fast ? -stint.peakDeviationTenths : stint.peakDeviationTenths))\(stint.reachedRed ? ", reached red" : ""))"
            }
        }

        private func describe(_ series: HistorySeries) -> String {
            let polls = series.tail.map { "\($0.livePolls)\($0.afterGap ? "g" : "")" }.joined(separator: ",")
            let cycle = series.cycle
            var parts = [
                "  \(alias(series.owner)) \(series.windowID)",
                "\(series.tail.count) plateaus",
                "\(series.bins.filter(\.isObserved).count) coarse bins",
                "polls per sub-span [\(polls)]",
                "cycle start \(name(cycle.start))",
                cycle.behavior == .rolling ? "rolling" : "scheduled",
            ]
            if cycle.nonMonotone { parts.append("non-monotone") }
            if cycle.sawExhaustion { parts.append("saw exhaustion") }
            if cycle.maxGapSeconds > 0 { parts.append("longest gap \(duration(Int(cycle.maxGapSeconds)))") }
            parts.append("resolution \(cycle.quantumTenths == 10 ? "whole %" : "0.\(cycle.quantumTenths)%")")
            if cycle.precision != .exact { parts.append("deadline precision \(cycle.precision == .day ? "day" : "minute")") }
            if let rise = series.pollsAfterLastRise() { parts.append("\(rise.polls) polls after the last rise") }
            if let previous = series.previous {
                parts.append("previous cycle \(previous.isAdjacentToNext ? "adjacent" : "not adjacent"), last \(percent(Double(previous.lastTenths) / 10))")
            }
            return parts.joined(separator: " · ")
        }

        private func duration(_ seconds: Int) -> String {
            seconds < 3_600 ? "\(seconds / 60)m" : "\(seconds / 3_600)h \(seconds % 3_600 / 60)m"
        }

        private func name(_ start: HistoryCycleStart) -> String {
            switch start {
            case .firstObservation: "first observation"
            case .refill: "refill"
            case .unknown: "unknown"
            }
        }

        private func alias(_ ref: HistorySeriesRef) -> String {
            if ref.owner == .accountKey(ref.slot) { keyAliases[ref.owner] = "key(\(ref.slot.description))" }
            return alias(ref.owner)
        }

        private func alias(_ owner: HistoryOwner) -> String {
            if let alias = keyAliases[owner] { return alias }
            if let alias = aliases[owner] { return alias }
            let alias = "owner#\(aliases.count + 1)"
            aliases[owner] = alias
            return alias
        }

        private func describe(_ tolerance: PaceTolerance) -> String {
            func describeLimits(_ limits: PaceTolerance.Limits) -> String {
                "green \(limits.greenLimit) / yellow \(limits.yellowLimit)"
            }
            if tolerance.below == tolerance.above { return describeLimits(tolerance.below) }
            return "below: \(describeLimits(tolerance.below)), above: \(describeLimits(tolerance.above))"
        }

        private func time(_ offset: TimeInterval) -> String {
            let minutes = Int(offset / 60)
            return String(format: "+%dd %02d:%02d", minutes / 1440, minutes % 1440 / 60, minutes % 60)
        }

        private func percent(_ value: Double) -> String { String(format: "%.1f%%", value) }

        private func signedPoints(_ tenths: Int) -> String {
            String(format: "%@%.1f", tenths < 0 ? "-" : "+", Double(abs(tenths)) / 10)
        }

        private func pad(_ text: String, _ width: Int) -> String {
            text.count < width ? text + String(repeating: " ", count: width - text.count) : text
        }
    }
}
