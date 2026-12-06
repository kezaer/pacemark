import Foundation

extension Preferences {
    /// The old values remain available to earlier builds, captured demos and the Ledger.
    func migrateLegacyMenuBarSelection(
        projections: [DisplayAccountsProjection], tracked: [AccountKey], enabled: Set<ProviderID>,
        badgeFor: (AccountKey) -> String?
    ) -> MenuBarMeterSelection {
        if let saved = menuBarMeterSelection { return saved }
        let ordered = (menuBarProviderOrder + projections.map(\.providerID)).uniqued()
        let selection = menuBarFillSource.providerIDs
        func item(_ key: AccountKey) -> MenuBarMeterSelection.Item {
            let window = hasChosenMenuBarWindow(for: key.providerID)
                ? MenuBarMeterWindow(legacyChoice: menuBarWindowChoice(for: key.providerID)) : .auto
            return .init(account: key, window: window, label: badgeFor(key) ?? "")
        }
        let shown = ordered.flatMap { id -> [AccountKey] in
            guard selection?.contains(id) ?? enabled.contains(id),
                  let projection = projections.first(where: { $0.providerID == id }) else { return [] }
            if selection == nil || showAllProviderAccountsInMenuBar {
                return projection.rows.filter { !$0.isRemembered }.flatMap { row in
                    [row.key] + tracked.filter { projection.mergeMap[$0] == row.key }
                }
            }
            return projection.primaryKey.map { [$0] } ?? []
        }.uniqued()
        let shownKeys = Set(shown)
        let result = MenuBarMeterSelection(mode: .chosen, items: shown.map(item),
                                           hidden: tracked.filter { enabled.contains($0.providerID) && !shownKeys.contains($0) }.map(item))
        menuBarMeterSelection = result
        return result
    }
}

public enum MenuBarMeterResolver {
    public struct ResolvedMeter: Sendable {
        public let account: DisplayAccount
        public let item: MenuBarMeterSelection.Item
        public let isShown: Bool
        public var key: AccountKey { account.key }
        public var providerGroup: ProviderID { key.providerID.subscriptionCardID }
    }

    /// Move a whole provider past the target provider, keeping the order in both groups.
    public static func movingProvider(_ source: ProviderID, past target: ProviderID, in meterProviders: [ProviderID]) -> [ProviderID] {
        let order = meterProviders.uniqued()
        guard let from = order.firstIndex(of: source), let to = order.firstIndex(of: target) else { return order }
        return SubscriptionProviderOrder.moving(source, by: to - from, in: order)
    }

    public static func resolve(
        _ selection: MenuBarMeterSelection, projections: [DisplayAccountsProjection], enabled: Set<ProviderID>
    ) -> [ResolvedMeter] {
        let projections = projections.filter { enabled.contains($0.providerID) }
        let rows = projections.flatMap(\.rows)
        let accounts = Dictionary(rows.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let merges = projections.reduce(into: [AccountKey: AccountKey]()) {
            $0.merge($1.mergeMap, uniquingKeysWith: { first, _ in first })
        }
        var shown = Set<AccountKey>()
        let visible = selection.items.compactMap { item -> ResolvedMeter? in
            let key = merges[item.account] ?? item.account
            guard let account = accounts[key], !account.isRemembered, shown.insert(key).inserted else { return nil }
            return ResolvedMeter(account: account, item: item, isShown: true)
        }
        let hidden = Dictionary(selection.hidden.map { (merges[$0.account] ?? $0.account, $0) },
                                uniquingKeysWith: { first, _ in first })
        return visible + rows.filter { !shown.contains($0.key) }.map { account in
            ResolvedMeter(account: account, item: hidden[account.key] ?? .init(account: account.key), isShown: false)
        }
    }
}

@MainActor
extension UsageStore {
    var menuBarTrackedAccounts: [AccountKey] {
        registeredSubscriptionSources.flatMap { accounts(for: $0).map(\.key) }
    }

    var menuBarProjections: [DisplayAccountsProjection] {
        registeredProviderOrder.map { displayProjection(for: $0) }
    }

    private var menuBarEnabledProviders: Set<ProviderID> { Set(providerOrder) }

    public var menuBarMeterRows: [MenuBarMeterResolver.ResolvedMeter] {
        let rows = MenuBarMeterResolver.resolve(
            menuBarMeterSelection, projections: menuBarProjections, enabled: menuBarEnabledProviders)
        let shown = Dictionary(grouping: rows.filter(\.isShown), by: \.providerGroup)
        return providerOrder.flatMap { shown[$0] ?? [] } + rows.filter { !$0.isShown }
    }

    public func setMenuBarMode(_ mode: MenuBarMeterSelection.Mode) {
        menuBarMeterSelection.mode = mode
    }

    public func setMenuBarWindow(_ window: MenuBarMeterWindow, for row: MenuBarMeterResolver.ResolvedMeter) {
        guard let current = menuBarMeterRows.first(where: { $0.key == row.key }), !current.account.isRemembered else { return }
        let keys = displayGroupKeys(for: current.key)
        var selection = menuBarMeterSelection
        let shown = selection.items.indices.filter { keys.contains(selection.items[$0].account) }
        let hidden = selection.hidden.indices.filter { keys.contains(selection.hidden[$0].account) }
        for index in shown { selection.items[index].window = window }
        for index in hidden { selection.hidden[index].window = window }
        if shown.isEmpty, hidden.isEmpty {
            selection.hidden.append(.init(account: current.key, window: window))
        }
        menuBarMeterSelection = selection
    }

    public func setMeterLabel(_ label: String, for row: MenuBarMeterResolver.ResolvedMeter) {
        guard let row = menuBarMeterRows.first(where: { $0.key == row.key }), !row.account.isRemembered else { return }
        let keys = displayGroupKeys(for: row.key)
        var selection = menuBarMeterSelection
        let value = MenuBarMeterSelection.Item.trimmedLabel(label)
        if !(selection.items + selection.hidden).contains(where: { keys.contains($0.account) }) {
            selection.hidden.append(.init(account: row.key, label: value))
        }
        for i in selection.items.indices where keys.contains(selection.items[i].account) { selection.items[i].label = value }
        for i in selection.hidden.indices where keys.contains(selection.hidden[i].account) { selection.hidden[i].label = value }
        menuBarMeterSelection = selection
    }

    public func setMenuBarShown(_ shown: Bool, for row: MenuBarMeterResolver.ResolvedMeter) {
        guard let row = menuBarMeterRows.first(where: { $0.key == row.key }),
              !row.account.isRemembered, shown != row.isShown else { return }
        var selection = menuBarMeterSelection
        let keys = displayGroupKeys(for: row.key)
        let group = (selection.items + selection.hidden).filter { keys.contains($0.account) }
        var seen = Set<AccountKey>()
        let items = ([row.item] + group).filter { seen.insert($0.account).inserted }
        selection.items.removeAll { keys.contains($0.account) }
        selection.hidden.removeAll { keys.contains($0.account) }
        if shown {
            selection.items.append(contentsOf: items)
        } else {
            selection.hidden.append(contentsOf: items)
        }
        menuBarMeterSelection = selection
    }

    func removeDisplayPreferences(for key: AccountKey) {
        menuBarMeterSelection.removeAccount(key)
        writePopoverWindowIDs([], for: [key])
    }

    public func menuBarLabelOverride(for key: AccountKey) -> String? {
        menuBarBadgeOverrides[key]
    }

    public func addMainMenuBarAccounts() {
        let mains = Set(providerOrder.compactMap { displayPrimaryKey(for: $0) })
        for row in menuBarMeterRows where mains.contains(row.key) && !row.isShown {
            setMenuBarShown(true, for: row)
        }
    }

    /// Restore the default order of shown providers and the display order of their accounts.
    public func resetMenuBarOrder() {
        let shownProviders = menuBarMeterRows.filter(\.isShown).map(\.providerGroup).uniqued()
        reorderProviderCards(builtInProviderOrder(shownProviders), from: shownProviders)
        let canonical = providerOrder.flatMap { displayAccounts(for: $0).filter { !$0.isRemembered }.map(\.key) }
        let grouped = Dictionary(grouping: menuBarMeterSelection.items) { item in
            displayKey(for: item.account)
        }
        let ordered = canonical.flatMap { grouped[$0] ?? [] }
        let orderedKeys = Set(ordered.map(\.account))
        menuBarMeterSelection.items = ordered + menuBarMeterSelection.items.filter { !orderedKeys.contains($0.account) }
    }

    public func moveMenuBarMeter(_ key: AccountKey, by offset: Int) {
        let visible = menuBarMeterRows.filter(\.isShown)
        guard let origin = visible.firstIndex(where: { $0.key == key }), offset != 0,
              offset >= -origin, offset < visible.count - origin else { return }
        let source = visible[origin]
        let target = visible[origin + offset]
        if source.providerGroup != target.providerGroup {
            let groups = visible.map(\.providerGroup).uniqued()
            let order = MenuBarMeterResolver.movingProvider(source.providerGroup, past: target.providerGroup, in: groups)
            reorderProviderCards(order, from: groups)
            return
        }
        let keys = displayGroupKeys(for: source.key)
        var items = menuBarMeterSelection.items
        let moved = items.filter { keys.contains($0.account) }
        items.removeAll { keys.contains($0.account) }
        guard let destination = items.firstIndex(where: { $0.account == target.item.account }) else { return }
        items.insert(contentsOf: moved, at: offset > 0 ? destination + 1 : destination)
        menuBarMeterSelection.items = items
    }

    /// The saved provider default is used for legacy menu-bar selections.
    public func menuBarWindowChoice(for id: ProviderID) -> MenuBarWindowChoice {
        preferences.menuBarWindowChoice(for: id)
    }

    public func menuBarReading(for row: MenuBarMeterResolver.ResolvedMeter, at date: Date) -> MenuBarWindowResolver {
        menuBarReading(for: row.account, choice: row.item.window, at: date)
    }

    private func menuBarReading(
        for account: DisplayAccount, choice: MenuBarMeterWindow, at date: Date,
        snapshot: UsageSnapshot? = nil
    ) -> MenuBarWindowResolver {
        let snapshot = snapshot ?? appDisplaySnapshot(for: account.key)
        return MenuBarWindowResolver(
            snapshot: snapshot, choice: choice, ledgerChoice: menuBarWindowChoice(for: account.key.providerID),
            percentageMode: usagePercentageMode, now: date,
            showsCodexSparkCounters: false, showsAntigravityFiveHourWindows: true, paceTolerance: paceTolerance,
            isRemembered: account.isRemembered, lastReadAt: account.lastReadAt
        )
    }

    public func summaryCandidates(at date: Date) -> [PopoverSummaryRecipe.Candidate] {
        providerOrder.flatMap { id in
            displayAccounts(for: id).flatMap { row -> [PopoverSummaryRecipe.Candidate] in
                let reading = menuBarReading(for: row, choice: .auto, at: date)
                guard reading.ledger.readingHealth.isLive else { return [] }
                return PopoverSummaryRecipe.Candidate.readings(
                    key: row.key, title: desktopAccountName(for: row.account), row: reading.ledger)
            }
        }
    }

    public func popoverSummaryCandidates(at date: Date) -> [PopoverSummaryRecipe.Candidate] {
        summaryCandidates(at: date).filter {
            !hiddenPopoverWindowIDs(for: $0.key).contains($0.window.kind.persistentID)
        }
    }

    public var menuBarMeters: [MenuBarMeter] { menuBarMeters(at: nil) }

    public func menuBarMeters(at date: Date?) -> [MenuBarMeter] {
        let date = date ?? now()
        let rows = menuBarMeterRows
        if menuBarMeterSelection.mode == .tightest {
            return tightestMenuBarMeter(in: rows, at: date, showsLabel: showMenuBarLabels).map { [$0] } ?? []
        }

        return rows.filter(\.isShown).map { row in
            menuBarMeter(for: row, reading: menuBarReading(for: row, at: date))
        }
    }

    public func compactMenuBarMeters(at date: Date? = nil) -> [MenuBarMeter] {
        tightestMenuBarMeter(in: menuBarMeterRows, at: date ?? now(), showsLabel: false).map { [$0] } ?? []
    }

    private func tightestMenuBarMeter(
        in rows: [MenuBarMeterResolver.ResolvedMeter], at date: Date, showsLabel: Bool
    ) -> MenuBarMeter? {
        if let reading = PopoverSummaryRecipe.tightest(
            candidates: summaryCandidates(at: date), now: date, paceTolerance: paceTolerance
        ), let row = rows.first(where: { $0.key == reading.candidate.key }) {
            let resolved = menuBarReading(for: row.account, choice: .limit(reading.candidate.window.kind.persistentID), at: date)
            return makeMenuBarMeter(for: row, cell: resolved.selected, readingHealth: resolved.ledger.readingHealth, showsLabel: showsLabel)
        }
        return tightestFallback(in: rows, at: date, showsLabel: showsLabel)
    }

    public func popoverMeter(
        for account: DisplayAccount, at date: Date, snapshot: UsageSnapshot? = nil
    ) -> MenuBarMeter {
        let item = MenuBarMeterSelection.Item(account: account.key)
        let row = MenuBarMeterResolver.ResolvedMeter(account: account, item: item, isShown: false)
        let reading = menuBarReading(for: account, choice: .auto, at: date, snapshot: snapshot)
        return makeMenuBarMeter(for: row, cell: reading.ledger.primary,
                                readingHealth: reading.ledger.readingHealth, showsLabel: showMenuBarLabels)
    }

    private func tightestFallback(
        in rows: [MenuBarMeterResolver.ResolvedMeter], at date: Date, showsLabel: Bool
    ) -> MenuBarMeter? {
        let accounts = rows.filter { !$0.account.isRemembered }.compactMap { row
            -> (row: MenuBarMeterResolver.ResolvedMeter, reading: MenuBarWindowResolver, status: AccountHealth)? in
            let reading = menuBarReading(for: row, at: date)
            let status = accountHealth(for: row.key, reading: reading.ledger.readingHealth)
            guard status != .pending(.setup) else { return nil }
            return (row: row, reading: reading, status: status)
        }
        let stale = accounts.flatMap { row, reading, _ in
            reading.ledger.windows.filter(\.isRetainedReading).map {
                (row: row, cell: $0, readingHealth: reading.ledger.readingHealth)
            }
        }.min { $0.cell.value.window.percentRemaining < $1.cell.value.window.percentRemaining }
        if let stale {
            return makeMenuBarMeter(for: stale.row, cell: stale.cell, readingHealth: stale.readingHealth, showsLabel: showsLabel)
        }
        let fallback = accounts.first { _, reading, status in
            reading.ledger.readingHealth.isPending || status.needsSetupAttention
        }
        guard let account = fallback ?? accounts.first else { return nil }
        return makeMenuBarMeter(for: account.row, cell: fallback?.reading.selected,
                                readingHealth: account.reading.ledger.readingHealth, showsLabel: showsLabel)
    }

    public var menuBarNeedsSignIn: Bool {
        providerOrder.contains { provider in
            displayAccounts(for: provider).contains { row in
                accountHealth(for: row, snapshot: appDisplaySnapshot(for: row.key)).needsSignIn
            }
        }
    }

    public func menuBarMeter(
        for row: MenuBarMeterResolver.ResolvedMeter, reading: MenuBarWindowResolver
    ) -> MenuBarMeter {
        makeMenuBarMeter(for: row, cell: reading.selected, readingHealth: reading.ledger.readingHealth, showsLabel: showMenuBarLabels)
    }

    private func makeMenuBarMeter(
        for row: MenuBarMeterResolver.ResolvedMeter, cell: LedgerRowRecipe.Window?,
        readingHealth: ReadingHealth, showsLabel: Bool
    ) -> MenuBarMeter {
        let key = row.key
        let health = accountHealth(for: key, reading: readingHealth)
        let reading = cell.map { UsageMeterReading(window: $0.value.window) }
        let number = reading?.roundedPercentage(for: usagePercentageMode)
        let windowName = cell.map { " \($0.value.window.kind.menuBarTerm)" } ?? ""
        let account = row.account.account
        let name = account.hasCodexSourceName
            ? "\(displayNames[key.providerID] ?? key.providerID.displayName) \(desktopAccountName(for: account))"
            : refreshReceiptTitle(for: key)
        let customLabel = row.item.label.flatMap { $0.isEmpty ? nil : $0 }
        let badge = showsLabel ? customLabel : nil
        return MenuBarMeter(
            summary: MenuBarSummary(text: number.map { "\($0)%" } ?? "", providerID: key.providerID,
                                    detail: name + windowName, isNeutral: number == nil,
                                    percentageMode: usagePercentageMode, severity: reading?.severity ?? .healthy,
                                    needsAttention: health.needsSetupAttention),
            fill: number == nil ? nil : reading?.fraction(for: usagePercentageMode), awaitingFirstReading: readingHealth.isPending,
            isLiveReading: readingHealth.isLive && cell?.isDimmed == false, health: health, readingHealth: readingHealth,
            sourceAccountKey: key, sourceWindowID: cell?.value.window.kind.persistentID,
            glyph: .providerMark(key.providerID), badge: badge, pace: cell?.pace, reset: cell?.reset
        )
    }

    public func displayTarget(for target: NotificationContent.Target) -> NotificationContent.Target {
        let account = displayKey(for: target.account)
        return .init(account: account, windowID: target.windowID)
    }

    public func calloutAccountName(for target: NotificationContent.Target) -> String? {
        displayProjection(for: target.account.providerID).row(for: target.account).map { accountSettingsName(for: $0.account) }
    }
}
