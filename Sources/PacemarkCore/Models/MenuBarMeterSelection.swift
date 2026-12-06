import Foundation

public enum MenuBarMeterWindow: Codable, Hashable, Sendable {
    case auto
    case limit(String)

    private enum Keys: String, CodingKey { case auto, popover, leastLeft, limit }
    private enum Payload: String, CodingKey { case value = "_0" }

    public init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: Keys.self)
        if keys.contains(.auto) || keys.contains(.popover) || keys.contains(.leastLeft) {
            self = .auto
        } else if keys.contains(.limit) {
            self = .limit(try keys.nestedContainer(keyedBy: Payload.self, forKey: .limit).decode(String.self, forKey: .value))
        } else {
            self = .auto
        }
    }

    init(legacyChoice: MenuBarWindowChoice) {
        switch legacyChoice {
        case .closest: self = .auto
        case .window(let id): self = .limit(id)
        }
    }
}

public struct MenuBarMeterSelection: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable {
        case chosen, tightest
    }

    public struct Item: Codable, Equatable, Sendable {
        public static let defaultWindow = MenuBarMeterWindow.limit(WindowKind.weekly.persistentID)

        public let account: AccountKey
        private(set) var savedWindow: MenuBarMeterWindow?

        public var window: MenuBarMeterWindow {
            get { savedWindow ?? Self.defaultWindow }
            set { savedWindow = newValue }
        }

        /// User-entered caption below the gauge. Blank means no caption.
        public var label: String?

        private enum CodingKeys: String, CodingKey {
            case account, label
            case savedWindow = "window"
        }

        public init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            self.init(account: try fields.decode(AccountKey.self, forKey: .account),
                      window: try fields.decodeIfPresent(MenuBarMeterWindow.self, forKey: .savedWindow),
                      label: try fields.decodeIfPresent(String.self, forKey: .label))
        }

        public static func trimmedLabel(_ value: String) -> String {
            String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(8)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        public init(account: AccountKey, window: MenuBarMeterWindow? = nil, label: String? = "") {
            self.account = account
            self.label = label.map(Self.trimmedLabel)
            savedWindow = window
        }
    }

    /// Missing in selections saved before label fields became explicit-only.
    var explicitLabels: Bool?
    /// Missing in selections saved while blank labels on meters sharing a mark showed the account name.
    var materializedAutomaticLabels: Bool?
    /// The card order at the last manual meter move, saved before the orders became independent.
    var legacyProviderOrderOverride: [ProviderID]?
    public var seenAccounts: Set<AccountKey>?
    public var mode: Mode
    public var items: [Item]
    public var hidden: [Item]

    private enum CodingKeys: String, CodingKey {
        case explicitLabels, materializedAutomaticLabels, seenAccounts, mode, items, hidden
        case legacyProviderOrderOverride = "providerOrderOverride"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        explicitLabels = try values.decodeIfPresent(Bool.self, forKey: .explicitLabels)
        materializedAutomaticLabels = try values.decodeIfPresent(Bool.self, forKey: .materializedAutomaticLabels)
        legacyProviderOrderOverride = try? values.decode([ProviderID].self, forKey: .legacyProviderOrderOverride)
        seenAccounts = try values.decodeIfPresent(Set<AccountKey>.self, forKey: .seenAccounts)
        mode = try values.decode(Mode.self, forKey: .mode)
        items = try values.decode([Item].self, forKey: .items)
        hidden = try values.decode([Item].self, forKey: .hidden)
    }

    public init(mode: Mode = .chosen, items: [Item] = [], hidden: [Item] = []) {
        explicitLabels = true
        materializedAutomaticLabels = true
        self.mode = mode
        self.items = items
        self.hidden = hidden
    }

    mutating func removeAccount(_ key: AccountKey) {
        items.removeAll { $0.account == key }
        hidden.removeAll { $0.account == key }
        seenAccounts?.remove(key)
    }

    /// Remember both shown and hidden accounts. Temporarily absent accounts keep their
    /// settings, and new ones join at the end even if their provider is currently off.
    public mutating func appendNewAccounts(_ accounts: [AccountKey]) {
        var known = seenAccounts ?? []
        known.formUnion(items.map(\.account) + hidden.map(\.account))
        items.append(contentsOf: accounts.filter { known.insert($0).inserted }.map { Item(account: $0) })
        seenAccounts = known
    }

    /// Before the orders became independent, changing the cards after a manual meter move
    /// made the strip follow the cards again. Save the order that strip was showing.
    mutating func preserveLegacyMeterOrder(savedCardOrder: [ProviderID], cardOrder: [ProviderID]) {
        guard let override = legacyProviderOrderOverride else { return }
        legacyProviderOrderOverride = nil
        guard !savedCardOrder.isEmpty, override != savedCardOrder else { return }
        let groups = Dictionary(grouping: items, by: \.account.providerID)
        let known = Set(cardOrder)
        items = cardOrder.flatMap { groups[$0] ?? [] } + items.filter { !known.contains($0.account.providerID) }
    }

    /// Carry the caption of the same legacy meter. Replay the old shared-mark rule
    /// only on the shown, pre-upgrade strip and only when captions were enabled.
    mutating func migrateLegacyCaptions(
        shownRows: [MenuBarMeterResolver.ResolvedMeter], labelsWereShown: Bool,
        badgeFor: (AccountKey) -> String?
    ) {
        defer { materializedAutomaticLabels = true }
        guard materializedAutomaticLabels != true else { return }
        let counts = Dictionary(grouping: shownRows, by: \.key.providerID).mapValues(\.count)
        let automatic = Dictionary(uniqueKeysWithValues: shownRows.compactMap { row -> (AccountKey, String)? in
            guard labelsWereShown, mode == .chosen, counts[row.key.providerID, default: 0] > 1,
                  row.key == row.item.account, (row.item.label ?? "").isEmpty else { return nil }
            return (row.key, row.account.account.compactAccountName)
        })
        func migrate(_ item: Item, automaticCaption: String?) -> Item {
            guard (item.label ?? "").isEmpty,
                  let caption = badgeFor(item.account) ?? automaticCaption else { return item }
            var result = item
            result.label = Item.trimmedLabel(caption)
            return result
        }
        items = items.map { migrate($0, automaticCaption: automatic[$0.account]) }
        hidden = hidden.map { migrate($0, automaticCaption: nil) }
    }
}
