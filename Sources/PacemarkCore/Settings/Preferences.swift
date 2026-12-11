import CoreFoundation
import Foundation

public enum AntigravitySourcePreference: String, Sendable, CaseIterable, Identifiable, Codable {
    case autoPreferT3
    case systemCLI
    case t3Managed
    public var id: String { rawValue }

    var signInTarget: AntigravitySignInTarget? {
        switch self {
        case .autoPreferT3: nil
        case .systemCLI: .system
        case .t3Managed: .t3Managed
        }
    }
}

/// UserDefaults-backed preferences (U8). Renewal dates and poll interval are
/// non-secret, so they live here, not the Keychain (KTD4). The `Preferences` type
/// lands early (with U2) because U6 reads the interval and U7 reads renewal dates.
public struct Preferences: @unchecked Sendable { // UserDefaults is thread-safe
    let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private enum Key {
        static let agentAccessEnabled = "agentAccess.enabled"
        static let agentAccessPort = "agentAccess.port"
        static let interval = "pollIntervalMinutes"
        static let appearancePreference = "appearancePreference"
        static let showMenuBarPercentage = "showMenuBarPercentage"
        static let usagePercentageMode = "usagePercentageMode"
        static let accountTitleInk = "accountTitleInk"
        static let accountLayout = "accountLayout"
        static let popoverHiddenWindows = "t3.popover.hiddenWindows"
        static let popoverPaceColorChoices = "popover.paceColorChoices.v1"
        static let subscriptionProviderOrder = "subscriptionProviderOrder.v1"
        static let subscriptionAccountOrder = "subscriptionAccountOrder.v1"
        static let grokBuildPrimaryAccount = "grokBuildPrimaryAccount.v1"
        static let expandAccountsHorizontally = "expandAccountsHorizontally"
        static let useEmailAsAccountName = "useEmailAsAccountName"
        static let meterFormat = "meterFormat"
        static let meterShape = "meterShape"
        static let meterFill = "meterFill"
        static let paceGreenLimit = "paceGreenLimit"
        static let paceYellowLimit = "paceYellowLimit"
        static let paceSettings = "paceSettings.v1"
        static let menuBarFillSource = "menuBarFillSource"
        static let menuBarFillProviders = "menuBarFillProviders"
        static let menuBarProviderOrder = "menuBarProviderOrder"
        /// Kept as a read-through migration source for installs that saved one shared
        /// menu-bar window before providers became independently configurable.
        static let legacyMenuBarWindowSource = "menuBarWindowSource"
        static let showCodexSparkCountersInApp = "showCodexSparkCountersInApp"
        static let grokUsagePanelEnabled = "grokUsagePanelEnabled"
        static let showsAntigravityOtherModels = "t3.showsAntigravityOtherModels"
        static let showsAntigravityFiveHourWindows = "showsAntigravityFiveHourWindows"
        static let antigravityStoppedClient = "antigravityStoppedClient"
        static let antigravitySignedOut = "antigravitySignedOut"
        static let antigravitySourcePreference = "antigravitySourcePreference"
        static let antigravityPreviouslyLiveHomes = "antigravityPreviouslyLiveHomes"
        static let antigravitySignedOutHomes = "antigravitySignedOutHomes.v1"
        static let menuBarIconStyle = "menuBarIconStyle"
        static let showAllProviderAccountsInMenuBar = "showAllProviderAccountsInMenuBar"
        static let menuBarAccountBadges = "menuBarAccountBadges.v1"
        static let apiSpendPeriod = "apiSpendPeriod"
        static let legacySettingsPane = "settingsPane"
        static let useItUpRemindersEnabled = "useItUpRemindersEnabled"
        static let notificationsEnabled = "notificationsEnabled"
        static let signOutNotificationsEnabled = "signOutNotificationsEnabled"
        static let bankedResetNotificationsEnabled = "bankedResetNotificationsEnabled"
        static let reminderRules = "reminderRules.v1"
        static let reminderScope = "reminderScope.v1"
        static let paceWarningsEnabled = "paceWarningsEnabled"
        static let paceUnderPaceEnabled = "paceUnderPaceEnabled"
        static let pacePraiseEnabled = "pacePraiseEnabled"
        static let paceExcludedAccounts = "paceExcludedAccounts.v2"
        static let legacyPaceExcludedAccounts = "paceExcludedAccounts.v1"
        static let paceCoachMigration = "paceCoachMigration.v1"
        static func menuBarWindowSource(_ id: ProviderID) -> String { "menuBarWindowSource.\(id.raw)" }
        static func renewal(_ id: ProviderID) -> String { "renewalDate.\(id.raw)" }
        static func surfaceEnabled(_ surface: UsageSurface) -> String { "surfaceEnabled.\(surface.rawValue)" }
    }

    public static let defaultIntervalMinutes = 1
    public static let minimumIntervalMinutes = 1
    public static let maximumIntervalMinutes = 60

    public var agentAccessEnabled: Bool {
        get { defaults.bool(forKey: Key.agentAccessEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Key.agentAccessEnabled) }
    }

    var agentAccessPort: UInt16? {
        get {
            let port = defaults.integer(forKey: Key.agentAccessPort)
            guard port > 0 else { return nil }
            return UInt16(exactly: port)
        }
        nonmutating set {
            if let newValue { defaults.set(Int(newValue), forKey: Key.agentAccessPort) }
            else { defaults.removeObject(forKey: Key.agentAccessPort) }
        }
    }

    public var pollIntervalMinutes: Int {
        get {
            let v = defaults.integer(forKey: Key.interval)
            return v > 0 ? min(Self.maximumIntervalMinutes, max(Self.minimumIntervalMinutes, v)) : Self.defaultIntervalMinutes
        }
        nonmutating set {
            defaults.set(min(Self.maximumIntervalMinutes, max(Self.minimumIntervalMinutes, newValue)), forKey: Key.interval)
        }
    }

    public var appearancePreference: AppearancePreference {
        get {
            guard let raw = defaults.string(forKey: Key.appearancePreference),
                  let preference = AppearancePreference(rawValue: raw)
            else { return .system }
            return preference
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.appearancePreference) }
    }

    public var showMenuBarPercentage: Bool {
        get { defaults.bool(forKey: Key.showMenuBarPercentage) }
        nonmutating set { defaults.set(newValue, forKey: Key.showMenuBarPercentage) }
    }

    public var usagePercentageMode: UsagePercentageMode {
        get {
            guard let raw = defaults.string(forKey: Key.usagePercentageMode),
                  let mode = UsagePercentageMode(rawValue: raw)
            else { return .remaining }
            return mode
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.usagePercentageMode) }
    }

    public var accountTitleInk: AccountTitleInk {
        get {
            guard let raw = defaults.string(forKey: Key.accountTitleInk),
                  let ink = AccountTitleInk(rawValue: raw)
            else { return .neutral }
            return ink
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.accountTitleInk) }
    }

    public var effectiveAccountLayout: AccountLayout { .ledger }

    var subscriptionProviderOrder: [ProviderID] {
        get { (defaults.stringArray(forKey: Key.subscriptionProviderOrder) ?? []).map(ProviderID.init) }
        nonmutating set { defaults.set(newValue.map(\.raw), forKey: Key.subscriptionProviderOrder) }
    }

    var subscriptionAccountOrder: [String: [AccountKey]]? {
        get {
            defaults.data(forKey: Key.subscriptionAccountOrder)
                .flatMap { try? JSONDecoder().decode([String: [AccountKey]].self, from: $0) }
        }
        nonmutating set {
            defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Key.subscriptionAccountOrder)
        }
    }

    public var accountLayout: AccountLayout {
        get {
            guard let raw = defaults.string(forKey: Key.accountLayout),
                  let layout = AccountLayout(rawValue: raw)
            else { return .standard }
            return layout
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.accountLayout) }
    }

    public var popoverSummarySlot1: PopoverSummarySlot {
        get { defaults.string(forKey: PopoverSummarySlot.firstKey).flatMap(PopoverSummarySlot.init(rawValue:)) ?? .off }
        nonmutating set { defaults.set(newValue.rawValue, forKey: PopoverSummarySlot.firstKey) }
    }

    var popoverHiddenWindows: [AccountKey: [String]] {
        get {
            guard let data = defaults.data(forKey: Key.popoverHiddenWindows) else { return [:] }
            return (try? JSONDecoder().decode([AccountKey: [String]].self, from: data)) ?? [:]
        }
        nonmutating set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: Key.popoverHiddenWindows)
        }
    }

    /// Per account, the limits whose pace color departs from the default (true = colour by pace).
    var popoverPaceColorChoices: [AccountKey: [String: Bool]] {
        get {
            guard let data = defaults.data(forKey: Key.popoverPaceColorChoices) else { return [:] }
            return (try? JSONDecoder().decode([AccountKey: [String: Bool]].self, from: data)) ?? [:]
        }
        nonmutating set {
            if newValue.isEmpty {
                defaults.removeObject(forKey: Key.popoverPaceColorChoices)
            } else {
                defaults.set(try? JSONEncoder().encode(newValue), forKey: Key.popoverPaceColorChoices)
            }
        }
    }

    var legacyPopoverHiddenWindows: [String: [String]]? {
        defaults.dictionary(forKey: Key.popoverHiddenWindows) as? [String: [String]]
    }

    func removeLegacyPopoverExpansion() {
        defaults.removeObject(forKey: "t3.popover.expandedAccounts")
    }

    public var popoverSummarySlot2: PopoverSummarySlot {
        get { defaults.string(forKey: PopoverSummarySlot.secondKey).flatMap(PopoverSummarySlot.init(rawValue:)) ?? .off }
        nonmutating set { defaults.set(newValue.rawValue, forKey: PopoverSummarySlot.secondKey) }
    }

    public var useEmailAsAccountName: Bool {
        get { defaults.bool(forKey: Key.useEmailAsAccountName) }
        nonmutating set { defaults.set(newValue, forKey: Key.useEmailAsAccountName) }
    }

    /// Mac popover only: keep existing installs' automatic second column unless opted out.
    public var expandAccountsHorizontally: Bool {
        get {
            guard defaults.object(forKey: Key.expandAccountsHorizontally) != nil else { return true }
            return defaults.bool(forKey: Key.expandAccountsHorizontally)
        }
        nonmutating set { defaults.set(newValue, forKey: Key.expandAccountsHorizontally) }
    }

    public var meterFormat: GaugeFormat {
        get {
            guard let raw = defaults.string(forKey: Key.meterFormat),
                  let format = GaugeFormat(rawValue: raw)
            else { return MeterStyle.default.format }
            return format
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.meterFormat) }
    }

    public var meterShape: GaugeShape {
        get {
            guard let raw = defaults.string(forKey: Key.meterShape),
                  let shape = GaugeShape(rawValue: raw)
            else { return MeterStyle.default.shape }
            return shape
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.meterShape) }
    }

    public var meterFill: GaugeFill {
        get {
            guard let raw = defaults.string(forKey: Key.meterFill),
                  let fill = GaugeFill(rawValue: raw)
            else { return MeterStyle.default.fill }
            return fill
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.meterFill) }
    }

    public var meterStyle: MeterStyle {
        get {
            MeterStyle(format: meterFormat, shape: meterShape, fill: meterFill)
        }
        nonmutating set {
            if meterFormat != newValue.format { meterFormat = newValue.format }
            if meterShape != newValue.shape { meterShape = newValue.shape }
            if meterFill != newValue.fill { meterFill = newValue.fill }
        }
    }

    public var paceSettings: PaceSettings {
        get {
            if let data = defaults.data(forKey: Key.paceSettings),
               let settings = try? JSONDecoder().decode(PaceSettings.self, from: data) {
                return settings
            }
            func limit(forKey key: String, fallback: Int) -> Int {
                // NSNumber's Swift bridge also accepts CFBoolean and whole-valued floating-point numbers.
                guard let number = defaults.object(forKey: key) as? NSNumber,
                      CFGetTypeID(number) == CFNumberGetTypeID() else { return fallback }
                switch String(cString: number.objCType) {
                case "f", "d": return fallback
                default: return number as? Int ?? fallback
                }
            }
            let limits = PaceTolerance.Limits.legacy(
                greenLimit: limit(forKey: Key.paceGreenLimit, fallback: PaceTolerance.Limits.default.greenLimit),
                yellowLimit: limit(forKey: Key.paceYellowLimit, fallback: PaceTolerance.Limits.default.yellowLimit)
            )
            let legacySwatches = ["onPace", "offPace", "farOffPace"].compactMap { name in
                (defaults.object(forKey: "paceColors.\(name)") as? String).map { (name, $0) }
            }
            return PaceSettings(tolerance: PaceTolerance(mirroring: limits),
                                colors: PaceColors(legacySwatches: Dictionary(uniqueKeysWithValues: legacySwatches)))
        }
        nonmutating set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: Key.paceSettings)
        }
    }

    public var menuBarFillSource: MenuBarFillSource {
        get {
            switch defaults.string(forKey: Key.menuBarFillSource) {
            case "providers":
                let ids = Set((defaults.stringArray(forKey: Key.menuBarFillProviders) ?? []).map(ProviderID.init))
                return ids.isEmpty ? .auto : .providers(ids)
            case "claude":
                return .claude
            case "codex":
                return .codex
            case "both":
                return .both
            default:
                // Legacy `none` was the shipped automatic tightest-window summary,
                // despite its label suggesting an empty selection (KTD4).
                return .auto
            }
        }
        nonmutating set {
            switch newValue {
            case .auto:
                defaults.set("auto", forKey: Key.menuBarFillSource)
                defaults.removeObject(forKey: Key.menuBarFillProviders)
            case .providers(let ids):
                guard !ids.isEmpty else {
                    defaults.set("auto", forKey: Key.menuBarFillSource)
                    defaults.removeObject(forKey: Key.menuBarFillProviders)
                    return
                }
                defaults.set("providers", forKey: Key.menuBarFillSource)
                defaults.set(ids.map(\.raw).sorted(), forKey: Key.menuBarFillProviders)
            }
        }
    }

    /// Independent from the app's provider order. Unknown IDs survive temporarily
    /// missing providers; the store filters them when resolving the visible order.
    public var menuBarProviderOrder: [ProviderID] {
        get { (defaults.stringArray(forKey: Key.menuBarProviderOrder) ?? []).map(ProviderID.init) }
        nonmutating set { defaults.set(newValue.map(\.raw), forKey: Key.menuBarProviderOrder) }
    }

    /// Nil means this install still inherits its legacy menu-bar priority selection.

    /// The chosen menu-bar limit for one provider. A provider-specific value wins;
    /// otherwise the pre-1.1 shared value is inherited so upgrading does not change the
    /// existing menu-bar presentation. Fresh installs default every provider to weekly.
    /// Stored values from before per-limit IDs ("weekly", "fiveHour") are already valid IDs.
    public func menuBarWindowChoice(for id: ProviderID) -> MenuBarWindowChoice {
        if let raw = defaults.string(forKey: Key.menuBarWindowSource(id)),
           let choice = MenuBarWindowChoice(rawValue: raw) {
            return choice
        }
        if let raw = defaults.string(forKey: Key.legacyMenuBarWindowSource),
           let choice = MenuBarWindowChoice(rawValue: raw) {
            return choice
        }
        return .weekly
    }

    /// True once the user has picked this provider's limit. Only such a choice is worth
    /// listing when the provider stops reporting it: the weekly default names a limit
    /// Cursor and Grok never had.
    public func hasChosenMenuBarWindow(for id: ProviderID) -> Bool {
        defaults.string(forKey: Key.menuBarWindowSource(id)).flatMap(MenuBarWindowChoice.init(rawValue:)) != nil
    }

    public func setMenuBarWindowChoice(_ choice: MenuBarWindowChoice, for id: ProviderID) {
        defaults.set(choice.rawValue, forKey: Key.menuBarWindowSource(id))
    }

    func setInheritedMenuBarWindow(_ rawValue: String?) {
        defaults.set(rawValue, forKey: Key.legacyMenuBarWindowSource)
    }


    public var showCodexSparkCountersInApp: Bool {
        get { defaults.bool(forKey: Key.showCodexSparkCountersInApp) }
        nonmutating set { defaults.set(newValue, forKey: Key.showCodexSparkCountersInApp) }
    }


    public var grokUsagePanelEnabled: Bool {
        get { defaults.object(forKey: Key.grokUsagePanelEnabled) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Key.grokUsagePanelEnabled) }
    }

    public var showsAntigravityOtherModels: Bool {
        get { defaults.object(forKey: Key.showsAntigravityOtherModels) as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: Key.showsAntigravityOtherModels) }
    }

    /// Retained for older captures and downgrades.
    public var showsAntigravityFiveHourWindows: Bool {
        get {
            guard defaults.object(forKey: Key.showsAntigravityFiveHourWindows) != nil else { return true }
            return defaults.bool(forKey: Key.showsAntigravityFiveHourWindows)
        }
        nonmutating set { defaults.set(newValue, forKey: Key.showsAntigravityFiveHourWindows) }
    }

    public var antigravityStoppedClientData: Data? {
        get { defaults.data(forKey: Key.antigravityStoppedClient) }
        nonmutating set {
            if let newValue { defaults.set(newValue, forKey: Key.antigravityStoppedClient) }
            else { defaults.removeObject(forKey: Key.antigravityStoppedClient) }
        }
    }

    /// Antigravity's signed-out mark (`AntigravityCaptureFailure.signedOut`), kept so a
    /// relaunch doesn't open another browser sign-in.
    public var antigravitySignedOut: Bool {
        get { defaults.bool(forKey: Key.antigravitySignedOut) }
        nonmutating set {
            if newValue { defaults.set(true, forKey: Key.antigravitySignedOut) }
            else { defaults.removeObject(forKey: Key.antigravitySignedOut) }
        }
    }

    public var tracksT3Claude: Bool {
        get { defaults.bool(forKey: "tracksT3Claude.v1") }
        nonmutating set { defaults.set(newValue, forKey: "tracksT3Claude.v1") }
    }

    public var antigravitySourcePreference: AntigravitySourcePreference {
        get {
            defaults.string(forKey: Key.antigravitySourcePreference)
                .flatMap(AntigravitySourcePreference.init(rawValue:)) ?? .autoPreferT3
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.antigravitySourcePreference) }
    }

    var antigravityPreviouslyLiveHomes: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.antigravityPreviouslyLiveHomes) ?? []) }
        nonmutating set { defaults.set(newValue.sorted(), forKey: Key.antigravityPreviouslyLiveHomes) }
    }

    public var antigravitySignedOutHomes: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.antigravitySignedOutHomes) ?? []) }
        nonmutating set { defaults.set(newValue.sorted(), forKey: Key.antigravitySignedOutHomes) }
    }

    public var menuBarIconStyle: MenuBarIconStyle {
        get {
            defaults.string(forKey: Key.menuBarIconStyle)
                .flatMap(MenuBarIconStyle.init(rawValue:)) ?? .providerIcons
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.menuBarIconStyle) }
    }

    public var showAllProviderAccountsInMenuBar: Bool {
        get { (defaults.object(forKey: Key.showAllProviderAccountsInMenuBar) as? Bool) ?? true }
        nonmutating set { defaults.set(newValue, forKey: Key.showAllProviderAccountsInMenuBar) }
    }

    public var menuBarAccountBadges: [AccountKey: String] {
        get {
            guard let data = defaults.data(forKey: Key.menuBarAccountBadges) else { return [:] }
            return (try? JSONDecoder().decode([AccountKey: String].self, from: data)) ?? [:]
        }
        nonmutating set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: Key.menuBarAccountBadges)
        }
    }


    public var apiSpendPeriod: APISpendPeriod {
        get {
            guard let raw = defaults.string(forKey: Key.apiSpendPeriod),
                  let period = APISpendPeriod(rawValue: raw)
            else { return .currentMonth }
            return period
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.apiSpendPeriod) }
    }

    /// Settings navigation now lives in memory for the lifetime of the window.
    public func removeLegacySettingsPane() {
        if defaults.object(forKey: Key.legacySettingsPane) != nil {
            defaults.removeObject(forKey: Key.legacySettingsPane)
        }
    }

    public var useItUpRemindersEnabled: Bool {
        get { defaults.object(forKey: Key.useItUpRemindersEnabled) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Key.useItUpRemindersEnabled) }
    }

    public var notificationsEnabled: Bool {
        get { defaults.object(forKey: Key.notificationsEnabled) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Key.notificationsEnabled) }
    }

    public var signOutNotificationsEnabled: Bool {
        get { defaults.object(forKey: Key.signOutNotificationsEnabled) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Key.signOutNotificationsEnabled) }
    }

    public var bankedResetNotificationsEnabled: Bool {
        get { defaults.object(forKey: Key.bankedResetNotificationsEnabled) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Key.bankedResetNotificationsEnabled) }
    }

    /// KTD14: a missing key yields the defaults; a corrupt one yields the defaults without
    /// overwriting, so a newer build's data survives a downgrade. Stored values clamp on
    /// read so the evaluator never sees an out-of-range rule.
    public var reminderRules: [ReminderRule] {
        get {
            guard let data = defaults.data(forKey: Key.reminderRules),
                  let rules = try? JSONDecoder().decode([ReminderRule].self, from: data)
            else { return ReminderRules.defaults }
            return rules.map { $0.clamped() }
        }
        nonmutating set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: Key.reminderRules)
        }
    }

    /// Stored as sorted raw strings; an unknown value from a newer build is dropped
    /// rather than discarding the whole set.
    public var reminderScope: Set<ReminderScope> {
        get {
            guard let data = defaults.data(forKey: Key.reminderScope),
                  let raw = try? JSONDecoder().decode([String].self, from: data)
            else { return ReminderScope.defaults }
            return Set(raw.compactMap(ReminderScope.init(rawValue:)))
        }
        nonmutating set {
            guard let data = try? JSONEncoder().encode(newValue.map(\.rawValue).sorted()) else { return }
            defaults.set(data, forKey: Key.reminderScope)
        }
    }

    // MARK: Pace coach (P3/P4 package 2, §3.7, R9)

    /// "Warn when clearly off pace": on unless the user turned it off (PO: everything on).
    public var paceWarningsEnabled: Bool {
        get { defaults.object(forKey: Key.paceWarningsEnabled) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Key.paceWarningsEnabled) }
    }

    public var paceUnderPaceEnabled: Bool {
        get { defaults.object(forKey: Key.paceUnderPaceEnabled) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Key.paceUnderPaceEnabled) }
    }

    /// "Celebrate good pace": on unless the user turned it off.
    public var pacePraiseEnabled: Bool {
        get { defaults.object(forKey: Key.pacePraiseEnabled) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Key.pacePraiseEnabled) }
    }

    /// Settings › Notifications › Accounts: the accounts the Pace section leaves out, as
    /// identity tokens (fix round 1, N4): a login's identity digest where the provider reports
    /// one, else the row's key, so an exclusion follows the account across default-login
    /// changes and a merged pair. Empty means all accounts.
    /// Fix round 3 (M4): stored as `paceExcludedAccounts.v2`, a string array of tokens.
    public var paceExcludedAccounts: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.paceExcludedAccounts) ?? []) }
        nonmutating set { defaults.set(newValue.sorted(), forKey: Key.paceExcludedAccounts) }
    }

    /// Whether the current exclusions were ever written (the migration has run).
    public var hasPaceExclusionsV2: Bool { defaults.object(forKey: Key.paceExcludedAccounts) != nil }

    /// M4: what an earlier build left under `paceExcludedAccounts.v1`. The first package build
    /// stored JSON-encoded account keys (`needsLoginMigration`: a bound row's key moves to its
    /// login); the next one stored tokens already (kept exactly as they are).
    public var legacyPaceExclusions: (tokens: Set<String>, needsLoginMigration: Bool)? {
        if let tokens = defaults.stringArray(forKey: Key.legacyPaceExcludedAccounts) { return (Set(tokens), false) }
        guard let data = defaults.data(forKey: Key.legacyPaceExcludedAccounts),
              let keys = try? JSONDecoder().decode([AccountKey].self, from: data)
        else { return nil }
        return (Set(keys.map { "key:\($0.description)" }), true)
    }

    public func clearLegacyPaceExclusions() {
        defaults.removeObject(forKey: Key.legacyPaceExcludedAccounts)
    }

    /// R9 activation (`paceCoachMigration.v1`): the first launch of a build with the coach
    /// seeds only the pace switches that were never stored (on), keeps an explicit off and
    /// leaves the existing reminder and banked-reset settings alone. Returns true on that
    /// first launch only. The coach's decision state starts empty, so every limit's first
    /// reading is a silent baseline.
    @discardableResult
    public func activatePaceCoach() -> Bool {
        guard defaults.object(forKey: Key.paceCoachMigration) == nil else { return false }
        if defaults.object(forKey: Key.paceWarningsEnabled) == nil { defaults.set(true, forKey: Key.paceWarningsEnabled) }
        if defaults.object(forKey: Key.paceUnderPaceEnabled) == nil { defaults.set(true, forKey: Key.paceUnderPaceEnabled) }
        if defaults.object(forKey: Key.pacePraiseEnabled) == nil { defaults.set(true, forKey: Key.pacePraiseEnabled) }
        defaults.set(1, forKey: Key.paceCoachMigration)
        return true
    }

    public var isPaceCoachActivated: Bool { defaults.object(forKey: Key.paceCoachMigration) != nil }

    /// Older releases temporarily turned off these switches after a system permission denial.
    /// Restore exactly the saved choices before the store reads the preferences.
    func migrateCalloutPreferences() {
        let suspendedKey = "paceSwitchesSuspendedByDenial.v1"
        let suspended = Set(defaults.stringArray(forKey: suspendedKey) ?? [])
        if suspended.contains("warnings") { paceWarningsEnabled = true }
        if suspended.contains("praise") { pacePraiseEnabled = true }
        if suspended.contains("signOut") { signOutNotificationsEnabled = true }
        if suspended.contains("useItUp") { useItUpRemindersEnabled = true }
        if suspended.contains("bankedResets") { bankedResetNotificationsEnabled = true }
        for key in [suspendedKey, "pacePermissionRow.v1", "alertStyle"] where defaults.object(forKey: key) != nil {
            defaults.removeObject(forKey: key)
        }
    }

    var grokBuildPrimaryAccount: AccountKey? {
        get {
            defaults.data(forKey: Key.grokBuildPrimaryAccount)
                .flatMap { try? JSONDecoder().decode(AccountKey.self, from: $0) }
        }
        nonmutating set {
            defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Key.grokBuildPrimaryAccount)
        }
    }

    /// Collapse card preferences in place. The two source keys still identify their
    /// own accounts, so the stored menu bar, pace and reminder choices need no rekey.
    func migrateGrokBuildCard() {
        let oldSwitch = Key.surfaceEnabled(.cursorSubscription)
        if defaults.object(forKey: oldSwitch) != nil {
            let agentWasEnabled = isSurfaceEnabled(.cursorSubscription)
            let grokWasEnabled = isSurfaceEnabled(.grokSubscription)
            if agentWasEnabled, !grokWasEnabled, grokBuildPrimaryAccount == nil {
                grokBuildPrimaryAccount = .init(providerID: .cursor, accountID: .primary)
            }
            setSurfaceEnabled(grokWasEnabled || agentWasEnabled, for: .grokSubscription)
            defaults.removeObject(forKey: oldSwitch)
        }
        let order = subscriptionProviderOrder
        if order.contains(.cursor) {
            subscriptionProviderOrder = order.map(\.subscriptionCardID).uniqued()
        }
    }

    public func isSurfaceEnabled(_ surface: UsageSurface) -> Bool {
        let key = Key.surfaceEnabled(surface)
        guard defaults.object(forKey: key) != nil else {
            return surface.isEnabledByDefault
        }
        return defaults.bool(forKey: key)
    }

    public func setSurfaceEnabled(_ enabled: Bool, for surface: UsageSurface) {
        defaults.set(enabled, forKey: Key.surfaceEnabled(surface))
    }

    public func renewalDate(for id: ProviderID) -> Date? {
        let t = defaults.double(forKey: Key.renewal(id))
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    public func setRenewalDate(_ date: Date?, for id: ProviderID) {
        if let date {
            defaults.set(date.timeIntervalSince1970, forKey: Key.renewal(id))
        } else {
            defaults.removeObject(forKey: Key.renewal(id))
        }
    }
}

public enum AppearancePreference: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

/// A persisted list is oldest first. Re-showing and hiding a window again adds a new choice.
enum PopoverWindowVisibility {
    static let limit = 32

    static func bounded(_ windows: [String]) -> [String] {
        var seen: Set<String> = []
        var newest: [String] = []
        for window in windows.reversed() where seen.insert(window).inserted {
            newest.append(window)
            if newest.count == limit { break }
        }
        return newest.reversed()
    }
}
