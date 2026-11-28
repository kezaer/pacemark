import Foundation

/// `--replay-pace <scenario>` (P3/P4 R13.1): synthetic readings run through a real
/// `UsageStore` merge, the real default-login ownership and the real history recorder, then
/// through `PaceTierMachine`. Prints the decision timeline. Nothing posts: the store has no
/// notification coordinator. Scenarios use invented accounts only; the harness never reads the
/// user's history file, so no real data can reach its output (R12).
public enum PaceReplayScenario: String, CaseIterable, Sendable {
    case fastThenRecoverWeek = "fast-then-recover-week"
    case boundaryHover = "boundary-hover"
    case idleAccount = "idle-account"
    case gapOverSleep = "gap-over-sleep"
    case fiveHourWindow = "five-hour-window"
    case openCodeRolling = "opencode-rolling"
    case accountSwitch = "account-switch"
    case correctionVsRefill = "correction-vs-refill"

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
        }
    }
}

/// One timeline of decisions, as printed.
public struct PaceReplayTimeline: Sendable, Equatable {
    public let scenario: PaceReplayScenario
    public let lines: [String]
    /// Every decision, in order, keyed by series (owner alias and window), for tests.
    public let decisions: [Entry]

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
                let used = min(100, minutes * 0.5)
                return .read(at: minutes * 60, account: "work",
                             windows: [Window(kind: .fiveHour, value: .used(used), deadline: 5 * hour)])
            }
            steps.append(.note("The window refills: deadline +5 h and the value drops"))
            steps += stride(from: 300.0, through: 320, by: 5).map { minutes in
                .read(at: minutes * 60, account: "work",
                      windows: [Window(kind: .fiveHour, value: .used((minutes - 300) * 0.1), deadline: 10 * hour)])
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
            let preferences = Preferences(defaults: DemoMemoryDefaults())
            preferences.pollIntervalMinutes = script.intervalMinutes
            // OpenCode's surface is off by default; a replay always reads its provider.
            if let surface = UsageSurface.subscription(for: script.provider) {
                preferences.setSurfaceEnabled(true, for: surface)
            }
            let clock = self.clock
            let history = UsageHistoryStore(persistence: InMemoryUsageHistoryPersistence(), now: { clock.now() })
            store = UsageStore(
                providers: [provider],
                preferences: preferences,
                defaultLoginRecords: DemoDefaultLoginRecordStore(),
                usageHistory: history,
                now: { clock.now() }
            )
            historyStore = history
        }

        private var historyStore: UsageHistoryStore!

        func run() async -> PaceReplayTimeline {
            historyStore.didRecord = { [weak self] ref, observation, outcome in
                self?.buffer.append(Recorded(ref: ref, observation: observation, outcome: outcome))
            }
            lines.append("pace replay: \(scenario.rawValue)")
            lines.append(scenario.summary)
            lines.append("provider \(script.provider.raw) · poll every \(script.intervalMinutes) min · tolerance \(describe(tolerance))")
            lines.append("time        series                 used     e      d       decisions")
            for step in script.steps {
                switch step {
                case .read(let offset, let account, let windows):
                    clock.set(PaceReplay.start.addingTimeInterval(offset))
                    provider.set(snapshot(at: offset, account: account, windows: windows))
                    await store.refreshAll()
                    flushBuffer(at: offset)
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
            return PaceReplayTimeline(scenario: scenario, lines: lines, decisions: entries)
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
                return UsageWindow(kind: window.kind, utilization: used, resetSchedule: .scheduled(deadline),
                                   isLimited: window.limited, behavior: window.behavior)
            }
            return UsageSnapshot(
                providerID: script.provider, windows: usageWindows, planLabel: nil, capturedAt: now, freshness: .live,
                identity: account.map { .known(identity($0)) }
            )
        }

        private func identity(_ account: String) -> AccountIdentity {
            switch script.provider {
            case .claude:
                // A fixed, invented UUID per account name, so every run prints the same output.
                let hex = account.utf8.prefix(6).map { String(format: "%02x", $0) }.joined()
                let suffix = hex + String(repeating: "0", count: 12 - hex.count)
                return AccountIdentity.claude(accountUUID: "00000000-0000-4000-8000-\(suffix)", organizationUUID: nil)!
            default:
                return AccountIdentity.codex(accountID: "replay-\(account)")!
            }
        }

        private func flushBuffer(at offset: TimeInterval) {
            let recorded = buffer
            buffer = []
            for item in recorded {
                let key = HistorySeriesKey(owner: item.ref.owner, windowID: item.observation.windowID)
                let seriesName = "\(alias(item.ref)) \(item.observation.windowID)"
                var state = states[key]
                let reading = PaceCoachReading(observation: item.observation, outcome: item.outcome)
                let decisions = PaceTierMachine.advance(&state, with: reading, tolerance: tolerance)
                states[key] = state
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
                let deviation = MenuBarPace(usedFraction: reading.usedPercent / 100, duration: reading.duration,
                                            reset: reading.deadline, now: reading.observedAt,
                                            paceTolerance: tolerance)?.deviationTenths
                let ineligible = decisions.contains(.ineligible)
                let text = (tags + interesting.map(describe) + (ineligible ? ["not pace-eligible"] : []))
                    .joined(separator: "; ")
                lines.append("\(time(offset))  \(pad(seriesName, 21))  \(pad(percent(reading.usedPercent), 7))  "
                    + "\(pad(reading.elapsed.map { String(format: "%.2f", $0) } ?? "–", 5))  "
                    + "\(pad(ineligible ? "–" : deviation.map(signedPoints) ?? "–", 6))  \(text)")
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
            case .cycleEnded(let start, let last): "cycle ended (\(start == .refill ? "refill" : "unknown")), last tier \(last)"
            case .gateOpened(let moment, let elapsed): "\(moment.rawValue) gate open at e \(String(format: "%.2f", elapsed)) (eligibility only, nothing posts)"
            case .exhaustionObserved: "exhaustion observed"
            case .ineligible: "not pace-eligible"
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
            if let previous = series.previous {
                parts.append("previous cycle \(previous.isAdjacentToNext ? "adjacent" : "not adjacent"), last \(percent(Double(previous.lastTenths) / 10))")
            }
            return parts.joined(separator: " · ")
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
            "green \(tolerance.greenLimit) / yellow \(tolerance.yellowLimit)"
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
