import Foundation

/// A synthetic home tree with the T3 settings fields that Pacemark reads.
public struct RealShapeFixture {
    public static let enabledInstance = "fixture-codex-on"
    public static let disabledInstance = "fixture-codex-off"
    public static let ownedLabel = "Fixture Owned"
    public static let shadowLabel = "Fixture Shadow"
    public static let disabledLabel = "Fixture Shadow Off"
    public static let folderLabel = "Fixture Folder"

    public let installation: T3Installation
    public let folder: URL

    public init(home: URL) throws {
        let settings = home.appendingPathComponent(".t3/userdata/settings.json")
        let shadowRoot = home.appendingPathComponent(".codex-t3")
        let enabled = shadowRoot.appendingPathComponent("fixture-on")
        let disabled = shadowRoot.appendingPathComponent("fixture-off")
        folder = home.appendingPathComponent("attached-codex")
        installation = T3Installation(userHome: home, accountsBase: home.appendingPathComponent("owned"))
        for directory in [settings.deletingLastPathComponent(), enabled, disabled, folder] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        for directory in [enabled, disabled] {
            try Data().write(to: directory.appendingPathComponent("auth.json"))
        }
        let instances: [String: [String: Any]] = [
            Self.enabledInstance: [
                "driver": "codex", "displayName": Self.shadowLabel, "enabled": true,
                "config": ["homePath": enabled.path, "shadowHomePath": enabled.path],
            ],
            Self.disabledInstance: [
                "driver": "codex", "displayName": Self.disabledLabel, "enabled": false,
                "config": ["homePath": disabled.path, "shadowHomePath": disabled.path],
            ],
            "fixture-claude": [
                "driver": "claudeAgent", "displayName": "Fixture Claude", "enabled": true,
                "config": ["homePath": "~/.claude"],
            ],
            "fixture-antigravity": ["driver": "antigravity", "enabled": true, "config": [:]],
        ]
        let data = try JSONSerialization.data(withJSONObject: ["providerInstances": instances], options: .sortedKeys)
        try data.write(to: settings, options: .atomic)
    }

    @MainActor
    public func store(preferences: Preferences, now: Date = Date()) throws -> UsageStore {
        let environment = BorrowedHomeEnvironment.live(t3: installation)
        let defaults = DemoMemoryDefaults()
        let registry = AccountRegistry(defaults: defaults)
        let owned = ProviderAccount(id: AccountID("fixture-owned"), providerID: .codex, label: Self.ownedLabel)
        registry.seed([owned])
        T3DiscoveryCache(defaults: defaults).record(environment.scanT3())
        let path = try environment.canonicalize(folder).get()
        _ = try registry.addBorrowedHome(path, label: Self.folderLabel, for: .codex,
                                        capacity: AccountRegistry.testedEnvelope).get()
        let roster = registry.accounts(for: .codex)
        let makeProvider: @Sendable (ProviderAccount) -> DemoUsageProvider = { account in
            let snapshot = UsageSnapshot(
                providerID: .codex,
                windows: [
                    .init(kind: .fiveHour, utilization: 88, resetsAt: now.addingTimeInterval(7_200)),
                    .init(kind: .weekly, utilization: 40, resetsAt: now.addingTimeInterval(172_800)),
                ],
                planLabel: "Pro", bankedResets: 3,
                bankedCreditDetails: .init(credits: [
                    .init(expiresAt: now.addingTimeInterval(86_400), grantedAt: nil),
                ], observedAt: now),
                capturedAt: now, freshness: .live
            )
            return DemoUsageProvider(id: .codex, displayName: "Codex", snapshot: snapshot, accountID: account.id)
        }
        let providers = roster.map(makeProvider)
        preferences.accountLayout = .ledger
        preferences.menuBarMeterSelection = .init(items: [.init(account: owned.key)])
        preferences.setSurfaceEnabled(true, for: .codexSubscription)
        return UsageStore(
            providers: providers, preferences: preferences, accounts: roster,
            accountRegistry: registry, accountStorage: DemoAccountStorage(), borrowedHomes: environment,
            providerFactory: { makeProvider($0) },
            defaultLoginRecords: DemoDefaultLoginRecordStore(),
            expiringResets: ExpiringResetAutomation(),
            consumeManualReset: { _, _ in .success(.nothingToReset) },
            now: { now }
        )
    }
}
