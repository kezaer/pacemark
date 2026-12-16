import Foundation

/// Persisted catalog of configured subscription accounts (multi-account, Jul 2026).
/// UserDefaults-backed like `Preferences` — account metadata is non-secret (labels and
/// IDs only; credentials stay in each CLI's own config home, KTD4).
///
/// Invariants the registry maintains:
/// - Every provider has its built-in `.primary` account — unless the user stopped
///   tracking it while extras exist (persisted tombstone, Aug 2026). The user's
///   persisted primary choice is listed first when it is visible. A provider
///   never ends up with zero rows: the tombstone only takes effect alongside at least
///   one extra, and removing the last extra clears it.
/// - At most `capacity` accounts per provider — the caller's provider capacity, defaulting
///   to `testedEnvelope` (2026-09-19 polling plan, KTD10). A hidden built-in keeps its slot
///   so resuming can never overflow the cap.
/// - Built-in accounts can be renamed and stop-tracked but never deleted — their config
///   home is the user's own CLI login, which Pacemark must never touch.
public struct AccountRegistry: @unchecked Sendable { // UserDefaults is thread-safe
    /// R15: the account count every surface, fixture, and test is proven at. A bound the
    /// product does not advertise as a limit; raise it only with the envelope demo and the
    /// suites re-run at the new value. Cursor passes 1 because it has no config-home isolation.
    public static let testedEnvelope = 20

    private let defaults: UserDefaults
    private static let storageKey = "providerAccounts.v1"
    private static let stoppedCLISourcesKey = "stoppedCLISources.v1"
    private static let hiddenBuiltInsKey = "hiddenBuiltInAccounts.v1"
    private static let primaryAccountsKey = "primaryAccounts.v1"
    private static let trackedCodexExtrasKey = "trackedCodexExtras.v1"

    let codexDefaultHome: URL?
    private let canonicalCodexDefaultPath: String?

    public init(defaults: UserDefaults = .standard, codexDefaultHome: URL? = nil) {
        self.defaults = defaults
        self.codexDefaultHome = codexDefaultHome
        canonicalCodexDefaultPath = codexDefaultHome.map(BorrowedHomePaths.referencePath)
    }

    /// Accounts for one provider, with the selected primary first and the remaining
    /// rows in canonical built-in/creation order. The built-in account is synthesized
    /// when nothing is stored yet, so first launch after upgrade needs no migration.
    public func accounts(
        for providerID: ProviderID,
        capacity: Int = AccountRegistry.testedEnvelope
    ) -> [ProviderAccount] {
        applyingPrimarySelection(to: storedOrderAccounts(for: providerID, capacity: capacity), for: providerID)
    }

    public func storedOrderAccounts(
        for providerID: ProviderID,
        capacity: Int = AccountRegistry.testedEnvelope
    ) -> [ProviderAccount] {
        storedOrderAccounts(for: providerID, capacity: capacity, discovered: nil)
    }

    private func storedOrderAccounts(
        for providerID: ProviderID, capacity: Int, discovered: [T3Home]?
    ) -> [ProviderAccount] {
        let stored = load().filter { $0.providerID == providerID }
        // Treat persisted metadata as untrusted input: older builds, manual defaults
        // edits, or a torn write must not create duplicate rows or multiple built-ins.
        // Rebuild the provider slice in its canonical order while preserving the
        // stored creation order of valid extras.
        let persistedBuiltIn = stored.first { $0.isBuiltIn || $0.id == .primary }
        let builtIn = persistedBuiltIn.map {
            ProviderAccount(id: .primary, providerID: providerID, label: $0.builtInDisplayName, isBuiltIn: true)
        } ?? .builtIn(for: providerID)
        var seen: Set<AccountID> = [.primary]
        let owned = stored.compactMap { account -> ProviderAccount? in
            guard !account.isBuiltIn, account.id != .primary,
                  seen.insert(account.id).inserted
            else { return nil }
            return account.account
        }
        let decisions = providerID == .codex ? borrowedDecisions() : nil
        let roster = providerID == .claude ? borrowedRoster(for: .claude, discovered: discovered)
            : decisions.map { borrowedRoster(decisions: $0, discovered: discovered) }
        let extras = owned + (roster?.visible.filter { seen.insert($0.id).inserted } ?? [])
        let extraCapacity = max(0, capacity - 1)
        let stopped = stoppedCLISources.contains(providerID)
        let hidden = hiddenBuiltIns()
        let selectedExtras: [ProviderAccount]
        if let decisions, extras.count > extraCapacity {
            selectedExtras = selectCodexExtras(
                extras, capacity: extraCapacity, decisions: decisions,
                hadCLITombstone: stopped || hidden.contains(providerID)
            )
        } else {
            selectedExtras = Array(extras.prefix(extraCapacity))
        }
        if stopped {
            return selectedExtras
        }
        if hidden.contains(providerID) {
            if extras.isEmpty {
                // Orphaned tombstone (e.g. a crash between removeAccount's catalog
                // and tombstone writes): self-heal by clearing it now, so a future
                // addAccount can't silently re-hide a built-in the user never
                // stopped tracking. Persisting the subtraction happens only in this
                // torn state — the ordinary read path stays write-free.
                saveHiddenBuiltIns(hidden.subtracting([providerID]))
            } else {
                return selectedExtras
            }
        }
        if let decisions, let roster, let codexDefaultHome,
           !codexDefaultIsTracked(in: codexDefaultHome, decisions: decisions, roster: roster,
                                  hasPersistedDefault: persistedBuiltIn != nil) {
            return selectedExtras
        }
        return capacity > 0 ? [builtIn] + selectedExtras : []
    }

    public func canAddAccount(for providerID: ProviderID, capacity: Int = AccountRegistry.testedEnvelope) -> Bool {
        countIncludingHidden(accounts(for: providerID, capacity: capacity)) < capacity
    }

    /// Create a new account. Unnamed accounts get a numbered display fallback.
    /// Returns nil once the provider is at the cap.
    @discardableResult
    public func addAccount(
        for providerID: ProviderID,
        capacity: Int = AccountRegistry.testedEnvelope,
        label: String? = nil
    ) -> ProviderAccount? {
        addAccount(for: providerID, capacity: capacity, label: label, unnamedOrdinal: nil)
    }

    func addAccount(
        for providerID: ProviderID, capacity: Int, label: String?, unnamedOrdinal: Int?
    ) -> ProviderAccount? {
        let visible = accounts(for: providerID, capacity: capacity)
        guard countIncludingHidden(visible) < capacity else { return nil }
        let name = normalizedLabel(label)
        let ordinal = name == nil
            ? Self.nextUnnamedOrdinal(startingAt: unnamedOrdinal ?? visible.count + 1, avoiding: Set(visible.map(\.label)))
            : nil
        let account = PersistedAccount(id: AccountID(UUID().uuidString.lowercased()), providerID: providerID,
                                       label: name ?? "", isBuiltIn: false, unnamedOrdinal: ordinal)
        // A separate Codex login does not establish that the CLI source was ever tracked.
        save(load() + [account])
        return account.account
    }

    // MARK: - Built-in tracking (stop/resume)

    /// True while the provider's built-in row is tombstoned (hidden from `accounts(for:)`).
    public func isBuiltInHidden(for providerID: ProviderID) -> Bool {
        stoppedCLISources.contains(providerID) || hiddenBuiltIns().contains(providerID)
    }

    var stoppedCLISources: Set<ProviderID> {
        loadJSON(Set<ProviderID>.self, key: Self.stoppedCLISourcesKey) ?? []
    }

    /// An explicit source choice can leave the provider without any tracked login.
    @discardableResult
    func stopTrackingCLISource(for providerID: ProviderID) -> Bool {
        guard accounts(for: providerID).contains(where: \.isBuiltIn) else { return false }
        saveJSON(stoppedCLISources.union([providerID]), key: Self.stoppedCLISourcesKey)
        return true
    }

    /// Stop-tracking needs a surviving row: refused while the built-in is the only account.
    public func canStopTrackingBuiltIn(for providerID: ProviderID) -> Bool {
        let rows = accounts(for: providerID)
        return rows.contains(where: \.isBuiltIn) && rows.contains { !$0.isBuiltIn }
    }

    /// Hide the built-in account from the tracked list without touching its registry
    /// record, label, or (crucially) anything on disk — the CLI login stays untouched.
    @discardableResult
    public func stopTrackingBuiltIn(for providerID: ProviderID) -> Bool {
        guard canStopTrackingBuiltIn(for: providerID) else { return false }
        saveHiddenBuiltIns(hiddenBuiltIns().union([providerID]))
        return true
    }

    /// Clear the tombstone; the built-in resurfaces with its persisted label while
    /// the provider's retained primary selection continues to determine row order.
    @discardableResult
    public func resumeTrackingBuiltIn(for providerID: ProviderID) -> Bool {
        guard isBuiltInHidden(for: providerID) else { return false }
        saveHiddenBuiltIns(hiddenBuiltIns().subtracting([providerID]))
        saveJSON(stoppedCLISources.subtracting([providerID]), key: Self.stoppedCLISourcesKey)
        return true
    }

    public func renameAccount(_ key: AccountKey, to label: String) {
        guard let normalized = normalizedLabel(label) else { return }
        if [.codex, .claude].contains(key.providerID), borrowedRoster(for: key.providerID).visible.contains(where: { $0.key == key }) {
            var decisions = borrowedDecisions(for: key.providerID)
            decisions.labels[key.accountID] = normalized
            saveBorrowedDecisions(decisions, for: key.providerID)
            return
        }
        writeAccountName(normalized, for: key)
    }

    func writeAccountName(_ label: String, for key: AccountKey) {
        var all = allWithSeeds(for: key.providerID)
        guard let index = all.firstIndex(where: { $0.key == key }) else { return }
        all[index].label = label
        all[index].explicitBuiltInName = key.accountID == .primary && label == ProviderAccount.builtInDefaultLabel ? true : nil
        all[index].unnamedOrdinal = nil
        save(all)
    }

    func savedBuiltInName(for key: AccountKey) -> String {
        load().first { $0.providerID == key.providerID && ($0.isBuiltIn || $0.id == .primary) }?.builtInUserName ?? ""
    }

    func accountNameForEditing(_ key: AccountKey) -> String? {
        if key.accountID == .primary { return savedBuiltInName(for: key) }
        if let saved = load().first(where: { $0.key == key }) { return saved.label }
        if [.codex, .claude].contains(key.providerID), borrowedRoster(for: key.providerID).visible.contains(where: { $0.key == key }) {
            return borrowedDecisions(for: key.providerID).labels[key.accountID] ?? ""
        }
        return nil
    }

    /// Persist the visible account that compact surfaces should follow. The pointer
    /// is deliberately retained when its row is later hidden or removed; reads fall
    /// back without writing and restore the choice if that same row resurfaces.
    @discardableResult
    public func promote(_ key: AccountKey) -> Bool {
        guard accounts(for: key.providerID).contains(where: { $0.key == key }) else { return false }
        var primary = primaryAccounts()
        primary[key.providerID] = key.accountID
        saveJSON(primary, key: Self.primaryAccountsKey)
        return true
    }

    /// Includes suppressed built-ins, accounts over the current capacity and hidden discovered homes.
    var configuredAccountKeys: Set<AccountKey> {
        let roster = borrowedRoster(includingCLIHome: true)
        let claude = borrowedRoster(for: .claude)
        let homes = roster.visible + roster.hidden + claude.visible + claude.hidden
        return Set(load().map(\.key) + homes.map(\.key))
    }

    /// Replace the stored catalog wholesale. Fixture/test seeding only — production
    /// mutations go through `addAccount`/`renameAccount`/`removeAccount`, which keep
    /// the invariants.
    public func seed(_ accounts: [ProviderAccount]) {
        save(accounts.compactMap(PersistedAccount.init))
    }

    /// Remove a non-built-in account's registry entry. The caller owns removing its
    /// on-disk config home (`AccountStorage`) and any in-memory provider/snapshot.
    public func removeAccount(_ key: AccountKey, keepingCLISourceStopped: Bool = false) {
        if [.codex, .claude].contains(key.providerID),
           let home = borrowedRoster(for: key.providerID).visible.first(where: { $0.key == key })?.borrowedHome {
            var decisions = borrowedDecisions(for: key.providerID)
            if home.source.isT3 {
                if keepingCLISourceStopped, !accounts(for: key.providerID).contains(where: \.isBuiltIn) {
                    saveJSON(stoppedCLISources.union([key.providerID]), key: Self.stoppedCLISourcesKey)
                }
                decisions.hidden.insert(key.accountID)
                decisions.explicitlyTracked?.remove(key.accountID)
            } else {
                decisions.manualHomes.removeAll { $0.path == home.path }
                decisions.labels.removeValue(forKey: key.accountID)
                decisions.menuBarBadges.removeValue(forKey: key.accountID)
                // Removing a manual attachment must not revive its unlisted T3 record.
                if t3DiscoveryCache.load().contains(where: { $0.path == home.path }) {
                    decisions.hidden.insert(key.accountID)
                }
            }
            saveBorrowedDecisions(decisions, for: key.providerID)
            _ = accounts(for: key.providerID) // Heal a tombstone if this was the last extra.
            return
        }
        let all = load()
        guard let target = all.first(where: { $0.key == key }), !target.isBuiltIn else { return }
        save(all.filter { $0.key != key })
        // Removing the last extra makes a tombstoned built-in the only possible row
        // again. Clear the tombstone so it resurfaces now — and so a future extra
        // doesn't silently re-hide it.
        if !accounts(for: key.providerID).contains(where: { !$0.isBuiltIn }) {
            saveHiddenBuiltIns(hiddenBuiltIns().subtracting([key.providerID]))
        }
    }

    // MARK: - Storage

    private func load() -> [PersistedAccount] {
        loadJSON([PersistedAccount].self, key: Self.storageKey) ?? []
    }

    private func save(_ accounts: [PersistedAccount]) {
        if let canonicalCodexDefaultPath,
           accounts.contains(where: { $0.providerID == .codex && $0.isUnnamedBuiltIn }) {
            var decisions = borrowedDecisions()
            // Preserve the old catalog's evidence that the CLI home was tracked.
            // An anonymous built-in needs no name row in either version of the registry.
            if legacyCatalogTracksCodexDefault(decisions: decisions, roster: borrowedRoster(decisions: decisions),
                                               hasPersistedDefault: true) {
                decisions.observedDefaultHome = canonicalCodexDefaultPath
                saveBorrowedDecisions(decisions)
            }
        }
        saveJSON(accounts.filter { !$0.isUnnamedBuiltIn }, key: Self.storageKey)
    }

    func migrateBuiltInFallbackNames() {
        let existing = load()
        if existing.contains(where: \.isUnnamedBuiltIn) { save(existing) }
    }

    private func hiddenBuiltIns() -> Set<ProviderID> {
        loadJSON(Set<ProviderID>.self, key: Self.hiddenBuiltInsKey) ?? []
    }

    private func saveHiddenBuiltIns(_ ids: Set<ProviderID>) {
        saveJSON(ids, key: Self.hiddenBuiltInsKey)
    }

    private func primaryAccounts() -> [ProviderID: AccountID] {
        loadJSON([ProviderID: AccountID].self, key: Self.primaryAccountsKey) ?? [:]
    }

    private func applyingPrimarySelection(
        to accounts: [ProviderAccount],
        for providerID: ProviderID
    ) -> [ProviderAccount] {
        guard let selectedID = primaryAccounts()[providerID],
              let selectedIndex = accounts.firstIndex(where: { $0.id == selectedID }),
              selectedIndex != accounts.startIndex
        else { return accounts }
        var reordered = accounts
        reordered.insert(reordered.remove(at: selectedIndex), at: 0)
        return reordered
    }

    private func loadJSON<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func saveJSON<T: Encodable>(_ value: T, key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    /// Row count with a hidden built-in still occupying its slot — the cap gate, so
    /// resuming a tombstoned built-in can never push a provider past its capacity.
    private func countIncludingHidden(_ visible: [ProviderAccount]) -> Int {
        visible.count + (visible.contains(where: \.isBuiltIn) ? 0 : 1)
    }

    /// Include a transient built-in row so a rename can give it its first saved name.
    private func allWithSeeds(for providerID: ProviderID) -> [PersistedAccount] {
        var all = load()
        if !all.contains(where: { $0.providerID == providerID && $0.isBuiltIn }) {
            all.append(PersistedAccount(id: .primary, providerID: providerID,
                                        label: "", isBuiltIn: true))
        }
        return all
    }

    private func normalizedLabel(_ label: String?) -> String? { Self.normalizedLabel(label) }

    /// Shared with remembered-account renames, so both kinds of row take the same names.
    static func normalizedLabel(_ label: String?) -> String? {
        guard let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(40))
    }

    static func nextUnnamedOrdinal(startingAt first: Int, avoiding used: Set<String>) -> Int {
        var ordinal = first
        while used.contains(ProviderAccount.extraDefaultLabel(ordinal: ordinal)) { ordinal += 1 }
        return ordinal
    }
}

/// A providerAccounts.v1 entry. The optional ordinal keeps an unnamed row stable
/// without saving the generated caption as a name.
struct PersistedAccount: Codable, Equatable {
    let id: AccountID
    let providerID: ProviderID
    var label: String
    let isBuiltIn: Bool
    var unnamedOrdinal: Int?
    /// Older registries saved Main implicitly. Only a rename can make that exact text a name.
    var explicitBuiltInName: Bool?

    init(id: AccountID, providerID: ProviderID, label: String, isBuiltIn: Bool, unnamedOrdinal: Int? = nil) {
        self.id = id
        self.providerID = providerID
        self.label = label
        self.isBuiltIn = isBuiltIn
        self.unnamedOrdinal = unnamedOrdinal
    }

    init?(_ account: ProviderAccount) {
        guard account.borrowedHome == nil else { return nil }
        let label = account.isBuiltIn && account.label == ProviderAccount.builtInDefaultLabel ? "" : account.label
        self.init(id: account.id, providerID: account.providerID, label: label, isBuiltIn: account.isBuiltIn)
    }

    var key: AccountKey { AccountKey(providerID: providerID, accountID: id) }

    var builtInUserName: String {
        label == ProviderAccount.builtInDefaultLabel && explicitBuiltInName != true ? "" : label
    }

    var builtInDisplayName: String {
        let name = builtInUserName
        return name.isEmpty ? ProviderAccount.builtInDefaultLabel : name
    }

    var isUnnamedBuiltIn: Bool { (isBuiltIn || id == .primary) && builtInUserName.isEmpty }

    var account: ProviderAccount {
        let displayName = isBuiltIn ? builtInDisplayName : (unnamedOrdinal.map(ProviderAccount.extraDefaultLabel(ordinal:)) ?? label)
        return ProviderAccount(id: id, providerID: providerID, label: displayName, isBuiltIn: isBuiltIn)
    }
}

extension AccountRegistry {
    private func borrowedDecisions(for provider: ProviderID = .codex) -> BorrowedHomeDecisions {
        if provider == .claude {
            return loadJSON(BorrowedHomeDecisions.self, key: BorrowedHomeDecisions.claudeStorageKey) ?? .init()
        }
        return loadJSON(BorrowedHomeDecisions.self, key: BorrowedHomeDecisions.storageKey) ?? .init()
    }

    private func saveBorrowedDecisions(_ decisions: BorrowedHomeDecisions, for provider: ProviderID = .codex) {
        if provider == .claude {
            saveJSON(decisions, key: BorrowedHomeDecisions.claudeStorageKey)
        } else {
            saveJSON(decisions, key: BorrowedHomeDecisions.storageKey)
        }
    }

    private var claudeDiscoveryCache: T3DiscoveryCache { T3DiscoveryCache(defaults: defaults, provider: .claude) }

    @discardableResult
    public func recordT3ClaudeScan(_ scan: T3HomeScan) -> Bool {
        let tracked = Set(accounts(for: .claude).map(\.id))
        return claudeDiscoveryCache.record(scan, preservingLegacyTracking: { [] }, keepingDeferredHomes: tracked,
                                           deferringAtCapacity: { homes in
            let admitted = storedOrderAccounts(for: .claude, capacity: Self.testedEnvelope, discovered: homes)
            let ids = Set(admitted.map(\.id))
            return Set(borrowedRoster(for: .claude, discovered: homes).visible.compactMap {
                ids.contains($0.id) ? nil : $0.borrowedHome?.path
            })
        })
    }

    var t3DiscoveryCache: T3DiscoveryCache { T3DiscoveryCache(defaults: defaults) }

    @discardableResult
    public func recordT3CodexScan(_ scan: T3CodexScan) -> Bool {
        recordCodexTrackingBeforeScan()
        recordCodexDefaultIfSignedIn()
        let changed = t3DiscoveryCache.record(scan, preservingLegacyTracking: {
            // Keep older homes with a user choice or a retained usage reading.
            let decisions = borrowedDecisions()
            var tracked = codexLoginEvidence()
            tracked.formUnion(decisions.labels.keys)
            tracked.formUnion(decisions.menuBarBadges.keys)
            if let main = primaryAccounts()[.codex] { tracked.insert(main) }
            return tracked
        }, keepingDeferredHomes: trackedCodexExtras ?? [], deferringAtCapacity: { homes in
            let admitted = Set(storedOrderAccounts(for: .codex, capacity: Self.testedEnvelope, discovered: homes).map(\.id))
            return Set(borrowedRoster(discovered: homes).visible.compactMap { account in
                guard !admitted.contains(account.id), let home = account.borrowedHome, home.source.isT3 else { return nil }
                return home.path
            })
        })
        recordSignedInFolders()
        return changed
    }

    private func selectCodexExtras(
        _ extras: [ProviderAccount], capacity: Int, decisions: BorrowedHomeDecisions, hadCLITombstone: Bool
    ) -> [ProviderAccount] {
        if let tracked = trackedCodexExtras {
            // Admit existing accounts first, then keep canonical order for display.
            let preferred = extras.filter { tracked.contains($0.id) }
            let remaining = extras.filter { !tracked.contains($0.id) }
            let admitted = Set((preferred + remaining).prefix(capacity).map(\.id))
            return extras.filter { admitted.contains($0.id) }
        }
        let prefix = extras.prefix(capacity)
        // 1.3.1 reserved a T3 slot only when T3 suppressed the CLI default.
        if capacity > 0, !hadCLITombstone, !decisions.legacyDefaultWasTracked,
           !prefix.contains(where: { $0.borrowedHome?.source.isT3 == true }),
           let t3 = extras.first(where: { $0.borrowedHome?.source.isT3 == true }) {
            return Array(prefix.dropLast()) + [t3]
        }
        return Array(prefix)
    }

    /// Nil until the first scan records the pre-discovery roster.
    private var trackedCodexExtras: Set<AccountID>? {
        loadJSON(Set<AccountID>.self, key: Self.trackedCodexExtrasKey)
    }

    private func recordCodexTrackingBeforeScan() {
        var decisions = borrowedDecisions()
        let tracked = storedOrderAccounts(for: .codex)
        let extras = Set(tracked.filter { !$0.isBuiltIn }.map(\.id))
        guard trackedCodexExtras != extras else { return }
        if let canonicalCodexDefaultPath, tracked.contains(where: \.isBuiltIn),
           legacyCatalogTracksCodexDefault(
               decisions: decisions, roster: borrowedRoster(decisions: decisions),
               hasPersistedDefault: load().contains { $0.providerID == .codex && ($0.isBuiltIn || $0.id == .primary) }
           ) {
            decisions.observedDefaultHome = canonicalCodexDefaultPath
            saveBorrowedDecisions(decisions)
        }
        saveJSON(extras, key: Self.trackedCodexExtrasKey)
    }

    private func codexLoginEvidence() -> Set<AccountID> {
        let readings = UsageContinuityCache(defaults: defaults).load()
        var tracked = Set(readings.keys.filter { $0.providerID == .codex }.map(\.accountID))
        // A lapsed slot can retain login evidence after continuity was removed.
        let records = DefaultLoginRecordStore(defaults: defaults).read().flatMap(DefaultLoginRecordsCodec.decode)
        for slot in records?.slots ?? [] where slot.key.providerID == .codex && slot.phase != .cleared {
            if slot.binding != nil || slot.parked?.snapshot != nil || slot.lastAcceptedCapturedAt != nil {
                tracked.insert(slot.key.accountID)
            }
        }
        return tracked
    }

    private func borrowedRoster(
        for provider: ProviderID = .codex,
        decisions: BorrowedHomeDecisions? = nil, includingCLIHome: Bool = false, discovered: [T3Home]? = nil
    ) -> BorrowedHomeRoster.Resolved {
        let roster = BorrowedHomeRoster.resolve(
            provider: provider, discovered: discovered ?? (provider == .claude ? claudeDiscoveryCache : t3DiscoveryCache).load(),
            decisions: decisions ?? borrowedDecisions(for: provider)
        )
        guard provider == .codex, !includingCLIHome, let canonicalCodexDefaultPath else { return roster }
        // A saved folder or T3 path can become the CLI home when CODEX_HOME changes.
        // Keep its tracking metadata and use one slot for the physical home.
        return .init(
            visible: roster.visible.filter { $0.borrowedHome?.path.rawPath != canonicalCodexDefaultPath },
            hidden: roster.hidden.filter { $0.borrowedHome?.path.rawPath != canonicalCodexDefaultPath }
        )
    }

    private func legacyCatalogTracksCodexDefault(
        decisions: BorrowedHomeDecisions, roster: BorrowedHomeRoster.Resolved, hasPersistedDefault: Bool
    ) -> Bool {
        guard trackedCodexExtras == nil, decisions.observedDefaultHome == nil else { return false }
        // A saved catalog, legacy preference or T3 cache distinguishes an older install.
        guard hasPersistedDefault || decisions.hasLegacyCLIChoice || roster.hidden.contains(where: {
            $0.borrowedHome?.source.isT3 == true
        }) else { return false }
        return !roster.visible.contains { $0.borrowedHome?.source.isT3 == true }
    }

    private func codexDefaultIsTracked(
        in home: URL, decisions: BorrowedHomeDecisions, roster: BorrowedHomeRoster.Resolved, hasPersistedDefault: Bool
    ) -> Bool {
        if decisions.explicitlyTracked?.contains(.primary) == true
            || decisions.legacyDefaultWasTracked
            || decisions.observedDefaultHome == canonicalCodexDefaultPath { return true }
        if legacyCatalogTracksCodexDefault(decisions: decisions, roster: roster, hasPersistedDefault: hasPersistedDefault) {
            return true
        }
        if CodexCLI.hasAuthFile(in: home) { return true }
        return decisions.observedDefaultHome == nil && codexLoginEvidence().contains(.primary)
    }

    /// Preserve a tracked default through a later sign-out in that same home.
    func recordCodexDefaultIfSignedIn() {
        guard let codexDefaultHome, let canonicalCodexDefaultPath,
              CodexCLI.hasAuthFile(in: codexDefaultHome) else { return }
        var decisions = borrowedDecisions()
        guard decisions.observedDefaultHome != canonicalCodexDefaultPath else { return }
        decisions.observedDefaultHome = canonicalCodexDefaultPath
        saveBorrowedDecisions(decisions)
    }

    func addCodexDefault() {
        var decisions = borrowedDecisions()
        if decisions.explicitlyTracked?.contains(.primary) != true {
            decisions.explicitlyTracked = (decisions.explicitlyTracked ?? []).union([.primary])
            saveBorrowedDecisions(decisions)
        }
        resumeTrackingBuiltIn(for: .codex)
    }

    func availableCodexDefault() -> ProviderAccount? {
        guard !accounts(for: .codex).contains(where: \.isBuiltIn) else { return nil }
        let label = load().first { $0.providerID == .codex && $0.isBuiltIn }?.builtInDisplayName
        return label.map { ProviderAccount(id: .primary, providerID: .codex, label: $0, isBuiltIn: true) }
            ?? .builtIn(for: .codex)
    }

    private func recordSignedInFolders() {
        var decisions = borrowedDecisions()
        var remaining = Self.testedEnvelope - countIncludingHidden(accounts(for: .codex))
        guard remaining > 0 else { return }
        let updated = decisions.manualHomes.map { home in
            guard remaining > 0, home.awaitsSignIn == true, home.path.rawPath != canonicalCodexDefaultPath,
                  !decisions.hidden.contains(.borrowedHome(home.path)),
                  CodexCLI.codexSignInFileStatus(in: home.path.url) == true else { return home }
            remaining -= 1
            return BorrowedHomeDecisions.ManualHome(path: home.path, addedAt: home.addedAt)
        }
        guard updated != decisions.manualHomes else { return }
        decisions.manualHomes = updated
        saveBorrowedDecisions(decisions)
    }

    public func addBorrowedHome(
        _ path: CanonicalHomePath, label: String?, for providerID: ProviderID, capacity: Int,
        awaitsSignIn: Bool = false
    ) -> Result<ProviderAccount, BorrowedHomeRejection> {
        guard providerID == .codex else { return .failure(.unsupportedProvider) }
        guard path.rawPath != canonicalCodexDefaultPath else { return .failure(.isCLIDefault) }
        let key = AccountKey(providerID: providerID, accountID: .borrowedHome(path))
        let roster = borrowedRoster()
        guard !(roster.visible + roster.hidden).contains(where: { $0.key == key })
        else { return .failure(.alreadyTracked(key)) }
        guard canAddAccount(for: providerID, capacity: capacity) else { return .failure(.atCapacity) }
        var decisions = borrowedDecisions()
        decisions.hidden.remove(key.accountID)
        decisions.manualHomes.removeAll { $0.path == path }
        decisions.manualHomes.append(.init(path: path, addedAt: Date(), awaitsSignIn: awaitsSignIn ? true : nil))
        decisions.labels[key.accountID] = normalizedLabel(label)
        let updated = borrowedRoster(decisions: decisions)
        guard let row = (updated.visible + updated.hidden).first(where: { $0.key == key })
        else { return .failure(.alreadyTracked(key)) }
        saveBorrowedDecisions(decisions)
        return .success(row)
    }

    func discoveredT3CodexAccounts() -> [ProviderAccount] {
        let roster = borrowedRoster()
        return (roster.visible + roster.hidden).filter { $0.borrowedHome?.source.isT3 == true }
    }

    public func hiddenBorrowedAccounts(for providerID: ProviderID) -> [ProviderAccount] {
        [.claude, .codex].contains(providerID) ? borrowedRoster(for: providerID).hidden : []
    }

    @discardableResult
    public func restoreBorrowedAccount(_ key: AccountKey, capacity: Int = testedEnvelope) -> Bool {
        guard hiddenBorrowedAccounts(for: key.providerID).contains(where: { $0.key == key }),
              canAddAccount(for: key.providerID, capacity: capacity)
        else { return false }
        var decisions = borrowedDecisions(for: key.providerID)
        decisions.hidden.remove(key.accountID)
        if let index = decisions.manualHomes.firstIndex(where: { AccountID.borrowedHome($0.path) == key.accountID }) {
            decisions.manualHomes[index].awaitsSignIn = nil
        }
        decisions.explicitlyTracked = (decisions.explicitlyTracked ?? []).union([key.accountID])
        saveBorrowedDecisions(decisions, for: key.providerID)
        return true
    }

    public func borrowedMenuBarBadge(for id: AccountID, provider: ProviderID = .codex) -> String? {
        borrowedDecisions(for: provider).menuBarBadges[id]
    }

    public func setBorrowedMenuBarBadge(_ badge: String?, for id: AccountID, provider: ProviderID = .codex) {
        var decisions = borrowedDecisions(for: provider)
        guard decisions.menuBarBadges[id] != badge else { return }
        decisions.menuBarBadges[id] = badge
        saveBorrowedDecisions(decisions, for: provider)
    }
}
