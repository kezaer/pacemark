import Foundation
import AppKit
import Testing
import PacemarkCore
@testable import Pacemark

/// The launch-time seams demo captures depend on: which UserDefaults domain a run may touch,
/// and the two diagnostic style overrides.
@MainActor
@Suite(.sharedAppState)
struct DemoLaunchTokenTests {
    @Test func demoAgentAccessDoesNotCreateLiveListenerOrRuntimeFileDependencies() async throws {
        let controller = AppComposition.makeAgentAccess(
            arguments: ["Pacemark", "--demo", "--demo-agents", "on-mixed"], environment: [:]
        ) {
            Issue.record("A demo tried to construct the live agent access controller.")
            return AgentAccessController(demo: .off)
        }

        controller.restoreOnLaunch()
        #expect(controller.isEnabled)
        #expect(controller.serverURL?.absoluteString == "http://127.0.0.1:47231/mcp")
        await controller.refreshApps()
        #expect(controller.apps.map(\.id) == [.claudeCode, .codex, .grokBuild, .antigravity])
        await controller.connect(.codex)
        #expect(controller.apps.first { $0.id == .codex }?.status == .connected(connected: 3, total: 3))
        await controller.installCommand()
        #expect(controller.commandStatus == .installed(path: "/Users/demo/.local/bin/pacemark", onPATH: true))
        controller.setEnabled(false)
        #expect(controller.serverURL == nil)
        controller.setEnabled(true)
        controller.stopForTermination()
        #expect(controller.serverState == .off)
    }

    @Test func liveSmokeRequiresItsBundleAndARealDirectoryInsideTheRunnerTempRoot() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let temporary = root.appendingPathComponent("temp")
        let owned = temporary.appendingPathComponent("pacemark-live-smoke.owned")
        let foreign = root.appendingPathComponent("pacemark-live-smoke.link")
        let symlink = temporary.appendingPathComponent(foreign.lastPathComponent)
        for directory in [owned, foreign] {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try files.createSymbolicLink(at: symlink, withDestinationURL: foreign)
        let file = temporary.appendingPathComponent("pacemark-live-smoke.file")
        try Data().write(to: file)
        let bundle = root.appendingPathComponent("Pacemark Live Smoke.app")
        let arguments = ["Pacemark", "--demo", "menubar", LiveSmoke.flag, owned.path]
        let production = "com.kezaer.pacemark"
        #expect(LiveSmoke.requested(arguments: arguments, bundleIdentifier: production))
        #expect(LiveSmoke.requested(arguments: ["Pacemark"], bundleIdentifier: LiveSmoke.bundleID))
        #expect(!LiveSmoke.requested(arguments: ["Pacemark"], bundleIdentifier: production))

        func directory(_ args: [String], bundleID: String? = LiveSmoke.bundleID, bundleURL: URL? = nil) -> URL? {
            LiveSmoke.directory(arguments: args, bundleIdentifier: bundleID, bundleURL: bundleURL ?? bundle,
                                temporaryDirectory: temporary)
        }
        #expect(directory(arguments)?.path == owned.resolvingSymlinksInPath().path)
        #expect(directory(arguments, bundleID: production) == nil)
        #expect(directory(arguments, bundleURL: bundle.deletingPathExtension()) == nil)
        #expect(directory(["Pacemark"]) == nil)
        #expect(directory(arguments + ["--qa-display"]) == nil)
        for invalid in [foreign.path, symlink.path, file.path, "pacemark-live-smoke.relative",
                        temporary.appendingPathComponent("pacemark-live-smoke.missing").path] {
            #expect(directory(Array(arguments.dropLast()) + [invalid]) == nil)
        }
    }

    @Test func liveSmokeRosterMatchesEveryShippedCalloutExample() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let roster = try JSONDecoder().decode(
            [String].self, from: Data(contentsOf: repo.appendingPathComponent("Scripts/qa/live-smoke-examples.json"))
        )
        #expect(roster == MenuBarCalloutExample.all.map { $0.content.identifier })
    }

    @Test func nativeCalloutsRequireABundledExplicitBuiltInDemo() {
        let flag = DemoCallouts.flag
        let arguments = ["Pacemark", "--demo", "menubar", flag]
        #expect(DemoCallouts.request(arguments: arguments, bundleID: DemoCallouts.bundleID, isAppBundle: true) == .enabled)
        #expect(DemoCallouts.request(arguments: arguments, bundleID: "com.kezaer.pacemark", isAppBundle: true) == .enabled)
        #expect(DemoCallouts.request(arguments: arguments, bundleID: nil, isAppBundle: false) == .refused)
        for rejected in [
            ["Pacemark", flag], ["Pacemark", "--demo", "captured", flag],
            ["Pacemark", "--demo", "unknown", flag], arguments + ["--qa-display", "1"],
        ] {
            #expect(DemoCallouts.request(arguments: rejected, bundleID: DemoCallouts.bundleID, isAppBundle: true) == .refused)
        }
        #expect(DemoCallouts.request(arguments: ["Pacemark"], bundleID: DemoCallouts.bundleID, isAppBundle: true) == .refused)
        #expect(DemoCallouts.request(arguments: ["Pacemark"], bundleID: "com.kezaer.pacemark", isAppBundle: true) == .none)
    }

    @Test func nativeDemoUsesIsolatedDefaultsAndServices() {
        let arguments = ["Pacemark", "--demo", "menubar", DemoCallouts.flag]
        let defaults = AppComposition.resolveLaunchDefaults(arguments: arguments, environment: [:]) {
            Issue.record("The demo requested the standard defaults domain")
            return DemoMemoryDefaults()
        }
        #expect(defaults is DemoMemoryDefaults)
        #expect(AppComposition.usesIsolatedServices(arguments: arguments, environment: [:]))
        #expect(AppComposition.makeUsageHistoryStore(arguments: arguments, environment: [:]) {
            Issue.record("The demo requested the real usage history store")
            return nil
        } == nil)
    }

    @Test func generatedGrokAccountsHaveDistinctEmails() async {
        let accounts = DemoFixture.generatedAccounts(provider: .grok, count: 20)
        for (index, entry) in accounts.enumerated() {
            let snapshot = await entry.provider.fetchSnapshot()
            #expect(snapshot.accountEmail == (index == 0 ? "personal@example.com" : "account\(index + 1)@example.com"))
        }
    }

    // MARK: Isolated demo defaults

    /// A `--demo` run must not read or write the user's settings. `PacemarkApp.init` used to
    /// build `Preferences()` on `.standard` while the store took the demo suite, so demo runs
    /// wrote `appearancePreference` / `settingsPane` / `showMenuBarPercentage` /
    /// `menuBarFillSource` into the real domain — and read their theme back out of it.
    @Test func everyDemoLaunchWritesOutsideTheStandardDomain() {
        for arguments in [
            ["Pacemark", "--demo"],
            ["Pacemark", "--demo", "multi-2"],
            ["Pacemark", "--demo", "multi-4", "--meter-style", "full.chip.ghost"],
        ] {
            let key = "pacemark-launch-domain-probe-\(UUID().uuidString)"
            let defaults = AppComposition.resolveLaunchDefaults(arguments: arguments)
            #expect(defaults !== UserDefaults.standard)
            defaults.set(true, forKey: key)
            defer { defaults.removeObject(forKey: key) }
            #expect(UserDefaults.standard.object(forKey: key) == nil)
        }
    }

    @Test func aNormalLaunchRemovesTheLegacyPaneFromItsDefaultsDomain() {
        let defaults = DemoMemoryDefaults()
        defaults.set("accounts", forKey: "settingsPane")
        defaults.set(120, forKey: "t3.menuBar.iconSize")
        let launchDefaults = AppComposition.resolveLaunchDefaults(
            arguments: ["Pacemark"], environment: [:], standardDefaults: { defaults }
        )
        #expect(launchDefaults === defaults)
        #expect(defaults.object(forKey: "settingsPane") == nil)
        #expect(defaults.integer(forKey: "t3.menuBar.iconSize") == 120)
    }

    // P2, P10: upgrading an opted-in 1.5.0 install keeps the saved combined strip configuration.
    @Test func upgradeRemovesRetiredMenuBarModeAndUsesOneMenuBarScene() {
        let defaults = DemoMemoryDefaults()
        let retiredKey = "menuBarMeters.separateItems"
        defaults.set(true, forKey: retiredKey)
        let preferences = Preferences(defaults: defaults)
        let selection = MenuBarMeterSelection(mode: .chosen, items: [
            .init(account: .init(providerID: .codex, accountID: .primary), window: .auto, label: "Work"),
            .init(account: .init(providerID: .claude, accountID: .primary), window: .auto)
        ])
        preferences.menuBarMeterSelection = selection

        for _ in 0..<2 {
            let launchDefaults = AppComposition.resolveLaunchDefaults(
                arguments: ["Pacemark"], environment: [:], standardDefaults: { defaults }
            )
            #expect(launchDefaults.object(forKey: retiredKey) == nil)
            #expect(Preferences(defaults: launchDefaults).menuBarMeterSelection == selection)
        }

        // Inspect the production scene without creating a native item on the user's menu bar.
        let scene = String(reflecting: PacemarkApp.Body.self)
        #expect(scene.components(separatedBy: "SwiftUI.MenuBarExtra<").count - 1 == 1)
    }

    @Test func renderLaunchDoesNotLoadStandardDefaults() {
        let defaults = DemoMemoryDefaults()
        #expect(AppComposition.resolveLaunchDefaults(
            arguments: ["Pacemark", "--render-popover", "shots"], environment: [:], standardDefaults: { defaults }
        ) !== defaults)
    }

    @Test func hostedLaunchWithoutDemoArgumentUsesIsolatedDefaults() {
        #expect(AppComposition.resolveLaunchDefaults(
            arguments: ["Pacemark"],
            environment: ["XCTestConfigurationFilePath": "/tmp/fixture.xctestconfiguration"]
        ) !== UserDefaults.standard)
    }

    @Test func hostedUnitSuiteUsesIsolatedLaunchDefaults() {
        #expect(DemoFixture.isEnabled)
        #expect(AppComposition.launchDefaults !== UserDefaults.standard)
        let key = "pacemark-hosted-suite-domain-probe-\(UUID().uuidString)"
        AppComposition.launchDefaults.set(true, forKey: key)
        defer { AppComposition.launchDefaults.removeObject(forKey: key) }
        #expect(AppComposition.launchDefaults.bool(forKey: key))
        #expect(UserDefaults.standard.object(forKey: key) == nil)
    }

    @Test func sessionReliabilityCollectionIsAbsentFromEveryInertLaunch() {
        let defaults = DemoMemoryDefaults()
        for flag in ["--demo", "--render-popover", "--render-loading-preview", "--bench-ui"] {
            #expect(AppComposition.makeSessionReliabilityRecord(
                arguments: ["Pacemark", flag], environment: [:], defaults: defaults
            ) == nil)
        }
        #expect(AppComposition.makeSessionReliabilityRecord(
            arguments: ["Pacemark"],
            environment: ["XCTestConfigurationFilePath": "/tmp/fixture.xctestconfiguration"],
            defaults: defaults
        ) == nil)
        #expect(AppComposition.makeSessionReliabilityRecord(
            arguments: ["Pacemark"], environment: [:], defaults: defaults
        ) != nil)
        #expect(defaults.dictionaryRepresentation()["sessionReliability.v1"] == nil)
    }

    // MARK: --account-title-ink

    /// The review seam `AccountTitleInk.brand` had no path to: the demo prefs suite cannot be
    /// preset by hand and the popover is not an accessibility window (round-3 residual).
    @Test func accountTitleInkTokenParsesLikeMeterStyle() {
        #expect(AppComposition.demoAccountTitleInk(
            arguments: ["Pacemark", "--demo", "--account-title-ink", "brand"]
        ) == .brand)
        #expect(AppComposition.demoAccountTitleInk(
            arguments: ["Pacemark", "--demo", "--account-title-ink", "neutral"]
        ) == .neutral)
    }

    /// An absent or malformed token reseeds the landed default, exactly like `demoMeterStyle`,
    /// so a previous run cannot leak into a later capture. Entry rejects the malformed ones
    /// before the menu bar launches.
    @Test func absentOrMalformedAccountTitleInkFallsBackToTheDefault() {
        #expect(AppComposition.demoAccountTitleInk(arguments: ["Pacemark", "--demo"]) == .neutral)
        #expect(AppComposition.demoAccountTitleInk(
            arguments: ["Pacemark", "--demo", "--account-title-ink"]
        ) == .neutral)
        #expect(AppComposition.demoAccountTitleInk(
            arguments: ["Pacemark", "--demo", "--account-title-ink", "Brand"]
        ) == .neutral)
        #expect(AppComposition.demoAccountTitleInk(
            arguments: ["Pacemark", "--demo", "--account-title-ink", "rainbow"]
        ) == .neutral)
    }

    // MARK: --account-layout

    @Test func accountLayoutTokenSeedsTheDemoLayout() {
        #expect(AppComposition.demoAccountLayout(
            arguments: ["Pacemark", "--demo", "multi-7", "--account-layout", "compact"]
        ) == .compact)
        #expect(AppComposition.demoAccountLayout(
            arguments: ["Pacemark", "--demo", "--account-layout", "standard"]
        ) == .standard)
    }

    /// Like `--account-title-ink`, an absent or malformed token reseeds the default so one
    /// capture cannot leak into the next; entry rejects the malformed ones under `--demo`.
    @Test func absentOrMalformedAccountLayoutFallsBackToLedger() {
        #expect(AppComposition.demoAccountLayout(arguments: ["Pacemark", "--demo"]) == .ledger)
        #expect(AppComposition.demoAccountLayout(
            arguments: ["Pacemark", "--demo", "--account-layout"]
        ) == .ledger)
        #expect(AppComposition.demoAccountLayout(
            arguments: ["Pacemark", "--demo", "--account-layout", "Compact"]
        ) == .ledger)
        #expect(AppComposition.demoAccountLayout(
            arguments: ["Pacemark", "--demo", "--account-layout", "columns"]
        ) == .ledger)
    }

    // MARK: Claude identity reader (default-login plan U2)

    /// Only a real launch reads `.claude.json`. Demo scenarios (`remembered`, `merged`,
    /// `multi-3` and the rest), the render and bench harnesses and this XCTest host get no
    /// reader, so their Claude providers read no file. The decision is asserted without
    /// reading: building a reader opens nothing until a fetch runs.
    @Test func onlyARealLaunchWiresTheClaudeIdentityReaderAndEachRowGetsItsOwnFile() throws {
        for arguments in [
            ["Pacemark", "--demo", "remembered"],
            ["Pacemark", "--demo", "merged"],
            ["Pacemark", "--demo", "multi-3"],
            ["Pacemark", "--render-popover", "/tmp/x"],
            ["Pacemark", "--bench-ui", "popover"],
        ] {
            #expect(AppComposition.claudeIdentityReader(configDirectory: nil, arguments: arguments, environment: [:]) == nil,
                    "\(arguments)")
        }
        #expect(AppComposition.claudeIdentityReader(configDirectory: nil) == nil)

        let builtIn = try #require(AppComposition.claudeIdentityReader(
            configDirectory: nil, arguments: ["Pacemark"], environment: [:]
        ) as? ClaudeAccountEmailFileReader)
        #expect(builtIn.accountFile.path
            == FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json").path)
        let extraHome = URL(fileURLWithPath: "/tmp/pacemark-tests/claude/work/config", isDirectory: true)
        let extra = try #require(AppComposition.claudeIdentityReader(
            configDirectory: extraHome, arguments: ["Pacemark"], environment: [:]
        ) as? ClaudeAccountEmailFileReader)
        #expect(extra.accountFile.path == "/tmp/pacemark-tests/claude/work/config/.claude.json")
    }



    @Test func meterStyleAndAccountTitleInkTokensCoexist() {
        let arguments = [
            "Pacemark", "--demo", "multi-2",
            "--meter-style", "full.segmented.ghost",
            "--account-title-ink", "brand",
        ]
        #expect(AppComposition.demoMeterStyle(arguments: arguments) == MeterStyle(
            format: .full,
            shape: .segmented,
            fill: .ghost
        ))
        #expect(AppComposition.demoAccountTitleInk(arguments: arguments) == .brand)
    }
}

@MainActor
@Suite(.sharedAppState)
struct SettingsNavigationTests {
    // P12
    @Test func freshOpenStartsOnGeneralAfterVisitingAnotherPane() {
        let navigation = SettingsNavigation()
        #expect(navigation.pane == .general)
        navigation.select(.accounts, instantly: false)
        _ = navigation.open(pane: nil, windowIsOpen: false)
        #expect(navigation.pane == .general)
        #expect(navigation.paneSwitchIsInstant)
    }

    // P1
    // P3
    @Test func freshMacPreferencesMatchTheProductFixture() throws {
        let defaults = MenuBarMeterTuning.defaults
        let actual: [String: Any] = [
            "settingsStartPane": SettingsNavigation().pane.rawValue,
            "openAtLogin": DemoLaunchAtLogin().isEnabled,
            "importNoticeOpenAtLogin": ImportLoginChoice().enabled,
            "menuBarShowNumber": defaults.showNumber,
            "menuBarShowPaceTick": defaults.showPaceTick,
            "menuBarLabelWeight": defaults.labelWeight.rawValue,
            "menuBarRingLineWidth": defaults.ringLineWidth,
            "menuBarMarkScale": defaults.markScale,
            "menuBarIconSize": defaults.iconSize.rawValue,
            "menuBarTextSize": defaults.textSize.rawValue,
        ]
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/product-defaults.json")
        let snapshot = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let expected = try #require(snapshot["mac"] as? [String: Any])
        #expect(NSDictionary(dictionary: actual) == NSDictionary(dictionary: expected))
        #expect(MenuBarMeterLabelField.placeholder == "Add label")
    }

    @Test(arguments: SettingsPane.allCases, [false, true])
    func deepLinkSelectsItsPane(pane: SettingsPane, windowIsOpen: Bool) {
        let navigation = SettingsNavigation()
        _ = navigation.open(pane: SettingsPane(rawValue: pane.rawValue), windowIsOpen: windowIsOpen)
        #expect(navigation.pane == pane)
        #expect(navigation.paneSwitchIsInstant == !windowIsOpen)
    }

    @Test func reopeningVisibleSettingsKeepsTheSidebarSelection() {
        let navigation = SettingsNavigation()
        navigation.select(.appearance, instantly: false)
        #expect(navigation.open(pane: nil, windowIsOpen: true) == .focus)
        #expect(navigation.pane == .appearance)
    }

    @Test(arguments: [false, true])
    func closingTheNativeWindowRestoresItForAWindowMenuOpen(interruptsReveal: Bool) async {
        let delegate = AppDelegate()
        let navigation = delegate.settingsNavigation
        let window = TestHostWindow(size: NSSize(width: 100, height: 100), styleMask: [.titled, .closable])
        window.identifier = NSUserInterfaceItemIdentifier("settings")
        window.animationBehavior = .utilityWindow
        let center = NotificationCenter.default
        center.addObserver(delegate, selector: #selector(AppDelegate.settingsClosing(_:)),
                           name: NSWindow.willCloseNotification, object: window)
        defer { center.removeObserver(delegate) }
        window.orderFront(nil)
        if interruptsReveal {
            _ = navigation.open(pane: .accounts, windowIsOpen: false)
            window.alphaValue = 0
            window.animationBehavior = .none
        } else {
            navigation.select(.accounts, instantly: false)
        }

        window.close()
        #expect(navigation.pane == .accounts)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }

        // The Window menu orders in the scene without issuing a navigation request.
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        #expect(window.isVisible)
        #expect(window.alphaValue == 1)
        #expect(window.animationBehavior == .utilityWindow)
        #expect(navigation.pane == .general)
        #expect(navigation.paneSwitchIsInstant)
    }

    @Test func aDeepLinkWinsDuringOrderInAndTheEntranceFade() {
        let navigation = SettingsNavigation()
        guard case .start(let opening) = navigation.open(pane: nil, windowIsOpen: false) else {
            Issue.record("Expected a new window to start opening")
            return
        }
        #expect(navigation.open(pane: .accounts, windowIsOpen: false) == .coalesce)
        #expect(navigation.open(pane: nil, windowIsOpen: false) == .coalesce)
        #expect(navigation.pane == .accounts)
        #expect(navigation.paneSwitchIsInstant)

        #expect(navigation.open(pane: .notifications, windowIsOpen: true) == .coalesce)
        #expect(navigation.pane == .notifications)
        #expect(navigation.paneSwitchIsInstant)

        navigation.finishOpening(opening)
        #expect(navigation.open(pane: .menuBar, windowIsOpen: true) == .focus)
        #expect(navigation.pane == .menuBar)
        #expect(!navigation.paneSwitchIsInstant)
    }

    @Test func aDelayedCloseCannotOverrideAnImmediateDeepLink() {
        let navigation = SettingsNavigation(pane: .accounts)
        let closing = navigation.beginClosing()
        _ = navigation.open(pane: .notifications, windowIsOpen: false)

        #expect(!navigation.finishClosing(closing, windowIsVisible: false))

        #expect(navigation.pane == .notifications)
        #expect(navigation.paneSwitchIsInstant)
    }

    @Test func closeDoesNotResetAWindowThatIsStillVisible() {
        let navigation = SettingsNavigation(pane: .accounts)
        let closing = navigation.beginClosing()

        #expect(!navigation.finishClosing(closing, windowIsVisible: true))

        #expect(navigation.pane == .accounts)
    }
}
