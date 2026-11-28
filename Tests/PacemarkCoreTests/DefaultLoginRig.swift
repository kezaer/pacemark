import Foundation
@testable import PacemarkCore

/// Provider double for the default-login suites: returns whatever snapshot the test set.
final class ScriptedAccountProvider: UsageProvider, @unchecked Sendable {
    let id: ProviderID
    let accountID: AccountID
    let displayName: String
    private let lock = NSLock()
    private var snapshot: UsageSnapshot

    init(id: ProviderID, accountID: AccountID = .primary) {
        self.id = id
        self.accountID = accountID
        self.displayName = id.displayName
        self.snapshot = .pending(for: id)
    }

    func set(_ snapshot: UsageSnapshot) { lock.withLock { self.snapshot = snapshot } }
    func fetchSnapshot() async -> UsageSnapshot { lock.withLock { snapshot } }
}

private struct RigAccountStorage: AccountStorageManaging {
    func ensureDirectories(for account: PacemarkOwnedHome) -> Result<Void, AccountStorageFailure> { .success(()) }
    func removeDirectories(for account: PacemarkOwnedHome) async -> Result<Void, AccountStorageFailure> { .success(()) }
}

/// One Codex (or, with `provider: .claude`, one Claude) install across launches: a real registry, continuity cache, reminder stores
/// and record store over one throwaway defaults suite. `launch()` builds a new store on
/// the same suite, which is a relaunch; `launch(records: false)` is an older build.
@MainActor
final class DefaultLoginRig {
    static let start = Date(timeIntervalSince1970: 1_790_355_600)

    let defaults: UserDefaults
    let clock = MutableDateSource(DefaultLoginRig.start)
    let poster = RecordingNotificationPoster()
    let providerID: ProviderID
    let primary: ScriptedAccountProvider
    let extras: [ScriptedAccountProvider]
    let registry: AccountRegistry
    let ledger: UseItUpLedger
    let baseline: BankedResetNotificationBaseline
    let acknowledgements: BankedResetAcknowledgements
    let continuity: UsageContinuityCache
    let records: DefaultLoginRecordStore
    /// P3/P4 R1: every default-login suite also runs the usage history, in memory, so the
    /// ownership rules are exercised by each existing transition test.
    let historyPersistence = InMemoryUsageHistoryPersistence()
    private(set) var history: UsageHistoryStore!
    private(set) var store: UsageStore!
    private(set) var coordinator: NotificationCoordinator!

    let key: AccountKey

    init(
        provider: ProviderID = .codex,
        extraLabels: [String] = [],
        banked: Bool = false,
        borrowedExtras: Bool = false
    ) {
        providerID = provider
        primary = ScriptedAccountProvider(id: provider)
        key = AccountKey(providerID: provider, accountID: .primary)
        let defaults = DemoMemoryDefaults()

        self.defaults = defaults
        registry = AccountRegistry(defaults: defaults)
        ledger = UseItUpLedger(defaults: defaults)
        baseline = BankedResetNotificationBaseline(defaults: defaults)
        acknowledgements = BankedResetAcknowledgements(defaults: defaults)
        continuity = UsageContinuityCache(defaults: defaults)
        records = DefaultLoginRecordStore(defaults: defaults)
        let extraAccounts = extraLabels.map { label in
            borrowedExtras
                ? ProviderAccount(borrowing: BorrowedHome(path: CanonicalHomePath(trustedCanonical: "/fixtures/\(label)")!,
                                                          source: .manual),
                                  providerID: provider, label: label)
                : ProviderAccount(id: AccountID(label.lowercased()), providerID: provider, label: label)
        }
        if !extraAccounts.isEmpty { registry.seed([.builtIn(for: provider)] + extraAccounts) }
        extras = extraAccounts.map { ScriptedAccountProvider(id: provider, accountID: $0.id) }
        let preferences = Preferences(defaults: defaults)
        preferences.useItUpRemindersEnabled = true
        preferences.bankedResetNotificationsEnabled = banked
        launch()
    }

    /// `recordStore` swaps in another record store (a counting double) for this launch.
    func launch(records usesRecords: Bool = true, recordStore: (any DefaultLoginRecordStoring)? = nil) {
        coordinator = NotificationCoordinator(poster: poster, useItUpLedger: ledger, bankedResetBaseline: baseline)
        // A history that never flushes on its own; `relaunch()` writes it first.
        history = UsageHistoryStore(persistence: historyPersistence, now: clock.now,
                                    sleep: { _ in try? await Task.sleep(for: .seconds(3_600)) })
        store = UsageStore(
            providers: [primary] + extras,
            preferences: Preferences(defaults: defaults),
            accountRegistry: registry,
            accountStorage: RigAccountStorage(),
            providerFactory: { [primary] _ in primary },
            continuityCache: continuity,
            defaultLoginRecords: usesRecords ? (recordStore ?? records) : nil,
            bankedResetAcknowledgements: acknowledgements,
            notificationCoordinator: coordinator,
            usageHistory: history,
            now: clock.now
        )
    }

    /// A clean quit and relaunch: the history is written first, as the app does on quit.
    func relaunch(records usesRecords: Bool = true) async {
        await history.flushAndWait()
        launch(records: usesRecords)
    }

    /// The series `key`'s row writes to right now.
    func series(_ key: AccountKey? = nil, window: String = "weekly") -> HistorySeries? {
        guard let owner = store.historyOwner(for: key ?? self.key) else { return nil }
        return history.series(owner: owner, windowID: window)
    }

    /// One poll: `snapshot` is what the built-in row's provider returns.
    func read(_ snapshot: UsageSnapshot) async {
        primary.set(snapshot)
        await store.refreshAll()
        await coordinator.waitForPendingPosts()
    }

    /// One poll whose accounts merge in `order`, one after the other, instead of racing in
    /// `refreshAll()`. For tests whose outcome depends on which merge lands first.
    func read(_ snapshot: UsageSnapshot, inOrder order: [AccountKey]) async {
        primary.set(snapshot)
        for key in order { await store.refreshAccount(key, origin: .fullRefresh) }
        await coordinator.waitForPendingPosts()
    }

    func advance(_ seconds: TimeInterval) { clock.set(clock.now().addingTimeInterval(seconds)) }

    var label: String { store.accounts(for: providerID).first { $0.key == key }?.label ?? "" }
    var snapshot: UsageSnapshot { store.snapshot(for: key) }
    var state: DefaultLoginRecordsState { store.defaultLoginState ?? DefaultLoginRecordsState() }
    var slot: SlotRecord? { state.slot(for: key) }
    /// Remembered accounts that have a row.
    var rows: [RememberedAccount] { state.remembered.filter(\.hasRow) }

    // MARK: Fixtures

    static func identity(_ account: String) -> AccountIdentity {
        AccountIdentity.codex(accountID: account)!
    }

    /// This rig's provider's identity for `account`. Claude needs UUID-syntactic ids, so a
    /// plain name is mapped to a fixed UUID derived from it.
    func identity(_ account: String) -> AccountIdentity {
        guard providerID == .claude else { return Self.identity(account) }
        return AccountIdentity.claude(accountUUID: Self.claudeUUID(account), organizationUUID: nil)!
    }

    static func claudeUUID(_ account: String) -> String {
        if UUID(uuidString: account) != nil { return account }
        var bytes = Array(account.utf8.prefix(16))
        bytes += Array(repeating: 0, count: 16 - bytes.count)
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
            .uuidString
    }

    /// A live Codex reading for `account` (nil: the file names no account). Its weekly
    /// reset is days away, so no use-it-up reminder is due.
    func reading(
        _ account: String?,
        weeklyUsed: Double = 10,
        banked: Int? = nil,
        email: String?? = nil,
        identity: AccountIdentityOutcome?? = nil,
        weeklyResetIn: TimeInterval = 5 * 24 * 3_600
    ) -> UsageSnapshot {
        let now = clock.now()
        let outcome: AccountIdentityOutcome? = identity ?? (account.map { .known(self.identity($0)) } ?? .absent)
        return UsageSnapshot(
            providerID: providerID,
            windows: [
                UsageWindow(kind: .fiveHour, utilization: 99, resetsAt: Self.start.addingTimeInterval(4 * 3_600)),
                UsageWindow(kind: .weekly, utilization: weeklyUsed, resetsAt: Self.start.addingTimeInterval(weeklyResetIn)),
            ],
            planLabel: "plus",
            accountEmail: email ?? account.map { "\($0)@example.com" },
            bankedResets: banked,
            capturedAt: now,
            freshness: .live,
            identity: outcome
        )
    }

    /// Weekly at 27% left with 5 hours to its reset: the default 6 hour / 25% rule fires.
    func dueReading(_ account: String?) -> UsageSnapshot {
        reading(account, weeklyUsed: 73, weeklyResetIn: 5 * 3_600)
    }

    /// What a build from before identities wrote: no identity on the reading.
    func legacyReading(email: String?, weeklyUsed: Double = 10) -> UsageSnapshot {
        reading(nil, weeklyUsed: weeklyUsed, email: .some(email), identity: .some(nil))
    }

    var signedOut: UsageSnapshot {
        .stale(for: providerID, reason: .providerSetup(providerID == .claude ? .claudeLoginRequired : .codexAuthAbsent))
    }
    var blip: UsageSnapshot { .stale(for: providerID, reason: .transient("blip")) }
}
