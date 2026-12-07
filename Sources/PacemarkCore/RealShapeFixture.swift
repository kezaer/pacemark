import Foundation

/// A synthetic home tree with the T3 settings fields that Pacemark reads.
public struct RealShapeFixture: Sendable {
    public static let enabledInstance = "fixture-codex-on"
    public static let disabledInstance = "fixture-codex-off"
    public static let ownedLabel = "Fixture Owned"
    public static let shadowLabel = "100"
    public static let disabledLabel = "200"
    public static let localLabel = "Local"
    public static let folderLabel = "Studio"
    public static let longOwnedLabel = "International Research and Development"
    public static let longAvailableLabel = "Shared Infrastructure and Quality"
    public static let longEmail = "international.research.and.development@workspace.accounts.example.com"
    public static let longFolder = "Library/Application Support/Shared Infrastructure/International Research and Development/Codex"
    public static let longGrokPlan = "SuperGrok Enterprise Research Preview"
    public static let longGrokVersion = "0.37.123-rc.20261203 (Grok Build CLI)"

    public enum LayoutMerge: String, Sendable {
        case t3, separate
    }

    public let installation: T3Installation
    public let folder: URL
    private let defaultHome: URL
    private let layoutMerge: LayoutMerge?

    public init(home: URL, layoutMerge: LayoutMerge? = nil, configuredCodexHome: String? = nil) throws {
        self.layoutMerge = layoutMerge
        defaultHome = CodexCLI.defaultHome(userHome: home, configuredHome: configuredCodexHome)
        let settings = home.appendingPathComponent(".t3/userdata/settings.json")
        let shadowRoot = home.appendingPathComponent(".codex-t3")
        let enabled = shadowRoot.appendingPathComponent("pro100")
        let disabled = shadowRoot.appendingPathComponent("pro200")
        folder = home.appendingPathComponent(".codex-studio")
        installation = T3Installation(userHome: home, accountsBase: home.appendingPathComponent("owned"))
        let local = home.appendingPathComponent(".codex-local")
        for directory in [settings.deletingLastPathComponent(), defaultHome, enabled, disabled, folder, local] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        for directory in [defaultHome, enabled, disabled, folder] {
            try Data().write(to: CodexCLI.authFile(in: directory))
        }
        var instances: [String: [String: Any]] = [
            Self.enabledInstance: [
                "driver": "codex", "displayName": Self.shadowLabel, "enabled": true,
                "config": ["homePath": enabled.path, "shadowHomePath": enabled.path],
            ],
            Self.disabledInstance: [
                "driver": "codex", "displayName": Self.disabledLabel, "enabled": false,
                "config": ["homePath": disabled.path, "shadowHomePath": disabled.path],
            ],
            "fixture-codex-local": [
                "driver": "codex", "displayName": Self.localLabel, "enabled": true,
                "config": ["homePath": "~/.codex-local"],
            ],
            "fixture-claude": [
                "driver": "claudeAgent", "displayName": "Fixture Claude", "enabled": true,
                "config": ["homePath": "~/.claude"],
            ],
            "fixture-antigravity": ["driver": "antigravity", "enabled": true, "config": [:]],
        ]
        if layoutMerge != nil {
            let longHome = home.appendingPathComponent(Self.longFolder)
            try FileManager.default.createDirectory(at: longHome, withIntermediateDirectories: true)
            instances["fixture-codex-shared"] = [
                "driver": "codex", "displayName": Self.longAvailableLabel, "enabled": true,
                "config": ["homePath": longHome.path],
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: ["providerInstances": instances], options: .sortedKeys)
        try data.write(to: settings, options: .atomic)
    }

    @MainActor
    public func store(preferences: Preferences, now: Date = Date()) throws -> UsageStore {
        let live = BorrowedHomeEnvironment.live(t3: installation, codexDefaultHome: defaultHome)
        let environment = BorrowedHomeEnvironment(scanT3: live.scanT3, canonicalize: { url in
            // This fixture can only attach its own synthetic folder.
            guard url.standardizedFileURL == folder.standardizedFileURL else { return .failure(.notADirectory) }
            return live.canonicalize(url)
        }, userHome: live.userHome)
        let defaults = DemoMemoryDefaults()
        let registry = AccountRegistry(defaults: defaults, codexDefaultHome: defaultHome)
        let owned = ProviderAccount(id: AccountID("fixture-owned"), providerID: .codex, label: Self.ownedLabel)
        let grokAccounts: [ProviderAccount] = layoutMerge == nil ? [] : [
            .builtIn(for: .grok),
            .init(id: AccountID("fixture-grok-access"), providerID: .grok, label: "Restricted Usage"),
        ]
        var ownedAccounts = [owned]
        if layoutMerge != nil {
            ownedAccounts.append(.init(id: AccountID("fixture-long"), providerID: .codex, label: Self.longOwnedLabel))
        }
        registry.seed(ownedAccounts + grokAccounts.filter { !$0.isBuiltIn })
        registry.recordT3CodexScan(environment.scanT3())
        let path = try environment.canonicalize(folder).get()
        _ = try registry.addBorrowedHome(path, label: Self.folderLabel,
                                        for: .codex, capacity: AccountRegistry.testedEnvelope).get()
        let roster = registry.accounts(for: .codex) + grokAccounts
        let mergedLabel = layoutMerge == .separate ? Self.ownedLabel : Self.shadowLabel
        let makeSnapshot: @Sendable (ProviderAccount) -> UsageSnapshot = { account in
            if account.providerID == .grok {
                if !account.isBuiltIn {
                    return .stale(for: .grok, reason: .scopeDenied("The Grok Build CLI refused access to usage."))
                }
                return UsageSnapshot(
                    providerID: .grok, windows: [.init(kind: .fiveHour, utilization: 20, resetsAt: now.addingTimeInterval(7_200))],
                    planLabel: Self.longGrokPlan, capturedAt: now, freshness: .live
                )
            }
            let directory = account.borrowedHome?.path.url
            if let directory, CodexCLI.codexSignInFileStatus(in: directory) == false {
                return .stale(for: .codex, reason: .providerSetup(.codexSignedOutInFolder))
            }
            let sample = switch account.label {
            case "200": (used: 50.0, weekly: 61.0, hours: 3_600.0, days: 259_200.0, email: "second@example.com")
            case "Studio": (used: 34.0, weekly: 19.0, hours: 14_400.0, days: 345_600.0, email: "studio@example.com")
            case "Local": (used: 12.0, weekly: 27.0, hours: 10_800.0, days: 259_200.0, email: "local@example.com")
            case Self.longOwnedLabel: (used: 12.0, weekly: 27.0, hours: 10_800.0, days: 259_200.0, email: Self.longEmail)
            default: (used: 88.0, weekly: 40.0, hours: 7_200.0, days: 172_800.0, email: "first@example.com")
            }
            let sameLogin = account.isBuiltIn || account.label == mergedLabel
            let subject = sameLogin ? "fixture-first" : account.id.raw
            return UsageSnapshot(
                providerID: .codex,
                windows: [
                    .init(kind: .fiveHour, utilization: sample.used, resetsAt: now.addingTimeInterval(sample.hours)),
                    .init(kind: .weekly, utilization: sample.weekly, resetsAt: now.addingTimeInterval(sample.days)),
                ],
                planLabel: "Pro", accountEmail: sample.email, bankedResets: 3,
                bankedCreditDetails: .init(credits: [
                    .init(expiresAt: now.addingTimeInterval(86_400), grantedAt: nil),
                ], observedAt: now),
                capturedAt: now, freshness: .live,
                identity: AccountIdentity.codex(accountID: subject).map(AccountIdentityOutcome.known)
            )
        }
        let makeProvider: @Sendable (ProviderAccount) -> any UsageProvider = { account in
            RealShapeFixtureProvider(id: account.providerID, accountID: account.id, reading: { makeSnapshot(account) })
        }
        let providers = roster.map(makeProvider)
        preferences.accountLayout = .ledger
        preferences.menuBarMeterSelection = .init(items: [.init(account: .init(providerID: .codex, accountID: .primary))])
        preferences.setSurfaceEnabled(true, for: .codexSubscription)
        if !grokAccounts.isEmpty {
            preferences.setSurfaceEnabled(true, for: .grokSubscription)
        }
        let store = UsageStore(
            providers: providers, preferences: preferences, accounts: roster,
            accountRegistry: registry, accountStorage: DemoAccountStorage(), borrowedHomes: environment,
            providerFactory: { makeProvider($0) },
            defaultLoginRecords: DemoDefaultLoginRecordStore(),
            expiringResets: ExpiringResetAutomation(),
            consumeManualReset: { _, _ in .success(.nothingToReset) },
            now: { now }
        )
        for account in roster {
            let cliVersion = account.providerID == .grok && account.isBuiltIn ? Self.longGrokVersion : nil
            _ = store.schedulerMerge(key: account.key, result: .init(snapshot: makeSnapshot(account), cliVersion: cliVersion),
                                     attachmentGeneration: 0)
        }
        return store
    }
}

private struct RealShapeFixtureProvider: UsageProvider {
    let id: ProviderID
    let accountID: AccountID
    let reading: @Sendable () -> UsageSnapshot
    var displayName: String { id.displayName }

    func fetchSnapshot() async -> UsageSnapshot { reading() }
}
