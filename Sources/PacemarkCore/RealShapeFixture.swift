import Foundation

/// A synthetic home tree with the T3 settings fields that Pacemark reads.
public struct RealShapeFixture {
    public static let enabledInstance = "fixture-codex-on"
    public static let disabledInstance = "fixture-codex-off"
    public static let ownedLabel = "Fixture Owned"
    public static let shadowLabel = "Fixture Shadow"
    public static let disabledLabel = "Fixture Shadow Off"
    public static let folderLabel = "Fixture Folder"

    public enum Shape { case resetSmoke, codexSources }

    public let installation: T3Installation
    public let folder: URL
    private let shape: Shape
    private let defaultHome: URL

    public init(home: URL, shape: Shape = .resetSmoke) throws {
        self.shape = shape
        defaultHome = home.appendingPathComponent(".codex")
        let settings = home.appendingPathComponent(".t3/userdata/settings.json")
        let shadowRoot = home.appendingPathComponent(".codex-t3")
        let enabled = shadowRoot.appendingPathComponent(shape == .codexSources ? "pro100" : "fixture-on")
        let disabled = shadowRoot.appendingPathComponent(shape == .codexSources ? "pro200" : "fixture-off")
        folder = home.appendingPathComponent(shape == .codexSources ? ".codex-studio" : "attached-codex")
        installation = T3Installation(userHome: home, accountsBase: home.appendingPathComponent("owned"))
        for directory in [settings.deletingLastPathComponent(), enabled, disabled, folder] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        for directory in [enabled, disabled] {
            try Data().write(to: directory.appendingPathComponent("auth.json"))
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
            "fixture-claude": [
                "driver": "claudeAgent", "displayName": "Fixture Claude", "enabled": true,
                "config": ["homePath": "~/.claude"],
            ],
            "fixture-antigravity": ["driver": "antigravity", "enabled": true, "config": [:]],
        ]
        if shape == .codexSources {
            let local = home.appendingPathComponent(".codex-local")
            let extra = home.appendingPathComponent(".codex-extra")
            for directory in [defaultHome, local, extra] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            for directory in [defaultHome, folder] {
                try Data().write(to: directory.appendingPathComponent("auth.json"))
            }
            instances[Self.enabledInstance]?["displayName"] = "100"
            instances[Self.disabledInstance]?["displayName"] = "200"
            instances["fixture-codex-local"] = [
                "driver": "codex", "displayName": "Local", "enabled": true,
                "config": ["homePath": "~/.codex-local"],
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: ["providerInstances": instances], options: .sortedKeys)
        try data.write(to: settings, options: .atomic)
    }

    @MainActor
    public func store(preferences: Preferences, now: Date = Date()) throws -> UsageStore {
        let live = BorrowedHomeEnvironment.live(t3: installation, codexDefaultHome: defaultHome)
        let root = live.userHome ?? installation.userHome
        let allowedFolders = [root.appendingPathComponent(".codex-extra"), root.appendingPathComponent(".codex-studio")]
        let environment = shape == .codexSources
            ? BorrowedHomeEnvironment(scanT3: live.scanT3, canonicalize: { url in
                guard allowedFolders.contains(where: { $0.standardizedFileURL.path == url.standardizedFileURL.path })
                else { return .failure(.notADirectory) }
                return live.canonicalize(url)
            }, userHome: root) : live
        let defaults = DemoMemoryDefaults()
        let registry = AccountRegistry(defaults: defaults, codexDefaultHome: defaultHome)
        let owned = ProviderAccount(id: AccountID("fixture-owned"), providerID: .codex, label: Self.ownedLabel)
        if shape == .resetSmoke { registry.seed([owned]) }
        registry.recordT3CodexScan(environment.scanT3())
        let path = try environment.canonicalize(shape == .codexSources
            ? root.appendingPathComponent(folder.lastPathComponent) : folder).get()
        _ = try registry.addBorrowedHome(path, label: shape == .codexSources ? "Studio" : Self.folderLabel,
                                        for: .codex, capacity: AccountRegistry.testedEnvelope).get()
        let roster = registry.accounts(for: .codex)
        let prototype = shape == .codexSources
        let makeSnapshot: @Sendable (ProviderAccount) -> UsageSnapshot = { account in
            let directory = account.borrowedHome?.path.url
            if prototype, let directory, !CodexCLI.hasFileSignIn(in: directory) {
                return .stale(for: .codex, reason: .providerSetup(.codexSignedOutInFolder))
            }
            let sample = switch account.label {
            case "200": (used: 50.0, weekly: 61.0, hours: 3_600.0, days: 259_200.0, email: "second@example.com")
            case "Studio": (used: 34.0, weekly: 19.0, hours: 14_400.0, days: 345_600.0, email: "studio@example.com")
            case "Local": (used: 12.0, weekly: 27.0, hours: 10_800.0, days: 259_200.0, email: "local@example.com")
            default: (used: 88.0, weekly: 40.0, hours: 7_200.0, days: 172_800.0, email: "first@example.com")
            }
            let sameLogin = account.isBuiltIn || account.label == "100"
            let subject = sameLogin ? "fixture-first" : account.id.raw
            return UsageSnapshot(
                providerID: .codex,
                windows: [
                    .init(kind: .fiveHour, utilization: sample.used, resetsAt: now.addingTimeInterval(sample.hours)),
                    .init(kind: .weekly, utilization: sample.weekly, resetsAt: now.addingTimeInterval(sample.days)),
                ],
                planLabel: "Pro", accountEmail: prototype ? sample.email : nil, bankedResets: 3,
                bankedCreditDetails: .init(credits: [
                    .init(expiresAt: now.addingTimeInterval(86_400), grantedAt: nil),
                ], observedAt: now),
                capturedAt: now, freshness: .live,
                identity: prototype ? AccountIdentity.codex(accountID: subject).map(AccountIdentityOutcome.known) : nil
            )
        }
        let makeProvider: @Sendable (ProviderAccount) -> any UsageProvider = { account in
            if prototype {
                return CodexSourcesFixtureProvider(accountID: account.id, reading: { makeSnapshot(account) })
            }
            return DemoUsageProvider(id: .codex, displayName: "Codex", snapshot: makeSnapshot(account), accountID: account.id)
        }
        let providers = roster.map(makeProvider)
        preferences.accountLayout = .ledger
        preferences.menuBarMeterSelection = .init(items: [.init(account: prototype ? .init(providerID: .codex, accountID: .primary) : owned.key)])
        preferences.setSurfaceEnabled(true, for: .codexSubscription)
        let store = UsageStore(
            providers: providers, preferences: preferences, accounts: roster,
            accountRegistry: registry, accountStorage: DemoAccountStorage(), borrowedHomes: environment,
            providerFactory: { makeProvider($0) },
            defaultLoginRecords: DemoDefaultLoginRecordStore(),
            expiringResets: ExpiringResetAutomation(),
            consumeManualReset: { _, _ in .success(.nothingToReset) },
            now: { now }
        )
        if prototype {
            for account in roster {
                _ = store.schedulerMerge(key: account.key, result: .init(snapshot: makeSnapshot(account)),
                                         attachmentGeneration: 0)
            }
        }
        return store
    }
}

private struct CodexSourcesFixtureProvider: UsageProvider {
    let id = ProviderID.codex
    let displayName = "Codex"
    let accountID: AccountID
    let reading: @Sendable () -> UsageSnapshot

    func fetchSnapshot() async -> UsageSnapshot { reading() }
}
