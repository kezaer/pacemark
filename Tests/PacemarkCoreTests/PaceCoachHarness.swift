import Foundation
@testable import PacemarkCore

/// Runs a coalescing flush only when the test says so (R2: injected scheduler).
@MainActor
final class ManualPaceScheduler: PaceCoachScheduling, @unchecked Sendable { // main actor only
    private(set) var delays: [TimeInterval] = []
    private var work: [@MainActor () -> Void] = []

    func schedule(after delay: TimeInterval, _ work: @escaping @MainActor () -> Void) {
        delays.append(delay)
        self.work.append(work)
    }

    var hasWork: Bool { !work.isEmpty }

    func runAll() {
        let due = work
        work = []
        for item in due { item() }
    }
}

/// A store with the real history recorder and the real pace coach over in-memory storage,
/// scripted Codex accounts and a UTC calendar. Weekly windows reset a week after `start`.
@MainActor
final class PaceCoachHarness {
    /// Sunday 2027-01-03 00:00 UTC (the replay's start).
    static let start = Date(timeIntervalSince1970: 1_798_934_400)
    static let week: TimeInterval = 7 * 86_400

    let defaults = DemoMemoryDefaults()
    let clock = MutableDateSource(PaceCoachHarness.start)
    let poster: RecordingNotificationPoster
    let scheduler = ManualPaceScheduler()
    let ledgerStorage: InMemoryPaceCoachLedgerStorage
    let providers: [HarnessProvider]
    let providerID: ProviderID
    /// A1: compose through the production initializer, ledgers in the harness defaults.
    let production: Bool
    let registry: AccountRegistry
    private(set) var store: UsageStore!
    private(set) var coordinator: NotificationCoordinator!
    private(set) var history: UsageHistoryStore!
    var coach: PaceCoachCoordinator { coordinator.paceCoach }

    var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    init(extraLabels: [String] = [], accepts: Bool = true, ledgerStorage: InMemoryPaceCoachLedgerStorage = .init(),
         providerID: ProviderID = .codex, production: Bool = false, configure: (Preferences) -> Void = { _ in }) {
        poster = RecordingNotificationPoster(accepts: accepts)
        self.ledgerStorage = ledgerStorage
        self.providerID = providerID
        self.production = production
        registry = AccountRegistry(defaults: defaults)
        let extras = extraLabels.map { ProviderAccount(id: AccountID($0.lowercased()), providerID: providerID, label: $0) }
        if !extras.isEmpty { registry.seed([.builtIn(for: providerID)] + extras) }
        let keyOwned = providerID == .opencode || providerID == .antigravity
        providers = [HarnessProvider(id: providerID, reportsIdentity: !keyOwned)]
            + extras.map { HarnessProvider(id: providerID, accountID: $0.id, reportsIdentity: !keyOwned) }
        let preferences = Preferences(defaults: defaults)
        preferences.pollIntervalMinutes = 60
        // Delivery tests script exact times for entering and recovering from each band.
        preferences.paceSettings = PaceSettings(tolerance: .init(greenLimit: 10, yellowLimit: 20))
        if let surface = UsageSurface.subscription(for: providerID) { preferences.setSurfaceEnabled(true, for: surface) }
        configure(preferences)
        launch()
    }

    func launch() {
        if production {
            coordinator = NotificationCoordinator(poster: poster, defaults: defaults, scheduler: scheduler, calendar: utc,
                                                  now: clock.now)
        } else {
            let coach = PaceCoachCoordinator(
                poster: poster, ledger: PaceCoachLedger(storage: ledgerStorage), scheduler: scheduler,
                calendar: utc, now: clock.now
            )
            coordinator = NotificationCoordinator(
                poster: poster, useItUpLedger: UseItUpLedger(defaults: defaults),
                bankedResetBaseline: BankedResetNotificationBaseline(defaults: defaults), paceCoach: coach
            )
        }
        history = UsageHistoryStore(persistence: InMemoryUsageHistoryPersistence(), now: clock.now,
                                    sleep: { _ in try? await Task.sleep(for: .seconds(3_600)) })
        store = UsageStore(
            providers: providers,
            preferences: Preferences(defaults: defaults),
            accountRegistry: registry,
            accountStorage: PaceCoachTestStorage(),
            continuityCache: UsageContinuityCache(defaults: defaults),
            defaultLoginRecords: DefaultLoginRecordStore(defaults: defaults),
            notificationCoordinator: coordinator,
            usageHistory: history,
            now: clock.now
        )
    }

    var keys: [AccountKey] { providers.map(\.accountKey) }

    func at(hours: Double) { clock.set(Self.start.addingTimeInterval(hours * 3_600)) }

    /// A live Codex reading of one weekly window (and optionally a 5-hour one).
    func reading(
        _ account: String = "a", weeklyUsed: Double, limited: Bool = false, deadline: TimeInterval = PaceCoachHarness.week,
        fiveHourUsed: Double? = nil, precision: ResetPrecision = .exact, identity: AccountIdentityOutcome?? = nil,
        behavior: WindowBehavior = .scheduled
    ) -> UsageSnapshot {
        let now = clock.now()
        var windows = [UsageWindow(kind: .weekly, utilization: weeklyUsed,
                                   resetSchedule: .scheduled(Self.start.addingTimeInterval(deadline)),
                                   isLimited: limited, behavior: behavior, resetPrecision: precision)]
        if let fiveHourUsed {
            // The first five hours of the week.
            windows.insert(UsageWindow(kind: .fiveHour, utilization: fiveHourUsed, resetSchedule: .scheduled(Self.start.addingTimeInterval(5 * 3_600)),
                                       isLimited: limited), at: 0)
        }
        let known: AccountIdentityOutcome? = providerID == .codex ? .known(AccountIdentity.codex(accountID: account)!) : nil
        return UsageSnapshot(
            providerID: providerID, windows: windows, planLabel: "plus", capturedAt: now, freshness: .live,
            identity: identity ?? known
        )
    }

    /// One poll of `index`'s row at `hours`, then settle every post.
    func read(_ index: Int = 0, at hours: Double, _ snapshot: (PaceCoachHarness) -> UsageSnapshot) async {
        at(hours: hours)
        providers[index].set(snapshot(self))
        await store.refreshAccount(providers[index].accountKey, origin: .fullRefresh)
        await coordinator.waitForPendingPosts()
    }

    /// One poll that does not wait for posts, for a test that holds one open.
    func readWithoutSettling(_ index: Int = 0, at hours: Double, _ snapshot: (PaceCoachHarness) -> UsageSnapshot) async {
        at(hours: hours)
        providers[index].set(snapshot(self))
        await store.refreshAccount(providers[index].accountKey, origin: .fullRefresh)
    }

    /// Hourly weekly readings at `usedPerDay` from `from` to `to` hours (inclusive).
    func readSteadily(_ index: Int = 0, account: String = "a", usedPerDay: Double, from: Double, to: Double,
                      offset: Double = 0) async {
        for hours in stride(from: from, through: to, by: 1) {
            await read(index, at: hours) { $0.reading(account, weeklyUsed: min(100, offset + hours / 24 * usedPerDay)) }
        }
    }

    var posted: [NotificationContent] { poster.posted }
    var paceBanners: [NotificationContent] { poster.posted.filter { $0.threadIdentifier == PaceCoachContent.threadIdentifier } }

    func owner(_ index: Int = 0) -> HistoryOwner? { store.historyOwner(for: providers[index].accountKey) }

    func record(_ index: Int = 0, window: String = "weekly") -> PaceCoachLimitRecord? {
        owner(index).flatMap { coach.ledger.record(for: HistorySeriesKey(owner: $0, windowID: window)) }
    }
}

/// No-op storage so these tests never touch the real Application Support tree.
struct PaceCoachTestStorage: AccountStorageManaging {
    func ensureDirectories(for account: PacemarkOwnedHome) -> Result<Void, AccountStorageFailure> { .success(()) }
    func removeDirectories(for account: PacemarkOwnedHome) async -> Result<Void, AccountStorageFailure> { .success(()) }
}

/// A scripted provider that can say it cannot report identity (OpenCode, Antigravity).
final class HarnessProvider: UsageProvider, @unchecked Sendable { // guarded by `lock`
    let id: ProviderID
    let accountID: AccountID
    let displayName: String
    let reportsAccountIdentity: Bool
    private let lock = NSLock()
    private var snapshot: UsageSnapshot

    init(id: ProviderID, accountID: AccountID = .primary, reportsIdentity: Bool = true) {
        self.id = id
        self.accountID = accountID
        displayName = id.displayName
        reportsAccountIdentity = reportsIdentity
        snapshot = .pending(for: id)
    }

    func set(_ snapshot: UsageSnapshot) { lock.withLock { self.snapshot = snapshot } }
    func fetchSnapshot() async -> UsageSnapshot { lock.withLock { snapshot } }
}

extension String {
    /// Copy with its non-breaking and narrow no-break spaces as plain spaces, for comparisons.
    var spaced: String {
        replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
    }
}
