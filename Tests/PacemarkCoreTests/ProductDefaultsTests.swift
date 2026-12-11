import Foundation
import Testing
@testable import PacemarkCore

@MainActor
struct ProductDefaultsTests {
    // P1
    // P2
    @Test func freshInstallMatchesTheApprovedDefaults() throws {
        let defaults = DemoMemoryDefaults()
        let prefs = Preferences(defaults: defaults)
        let store = UsageStore(providers: [], preferences: prefs, accountStorage: DemoAccountStorage())
        let tolerance = store.paceSettings.tolerance
        let warmUp = WarmUpSettings.load(from: defaults)
        let fixture = DemoFixture.multiFixture(for: .sixProviders)
        let composed = UsageStore(providers: fixture.providers, preferences: Preferences(defaults: DemoMemoryDefaults()),
                                  accounts: fixture.accounts, accountStorage: DemoAccountStorage())
        let defaultMeterLimit = if case .limit(let id) = MenuBarMeterSelection.Item.defaultWindow { id } else { "auto" }
        let actual: [String: Any] = [
            "agentAccessEnabled": prefs.agentAccessEnabled,
            "pollIntervalMinutes": prefs.pollIntervalMinutes,
            "appearance": prefs.appearancePreference.rawValue,
            "percentageMode": store.usagePercentageMode.rawValue,
            "accountTitleInk": prefs.accountTitleInk.rawValue,
            "accountLayout": store.accountLayout.rawValue,
            "useEmailAsAccountName": store.useEmailAsAccountName,
            "expandAccountsHorizontally": store.expandAccountsHorizontally,
            "popoverSummarySlots": [store.popoverSummarySlot1.rawValue, store.popoverSummarySlot2.rawValue],
            "popoverHiddenWindows": store.popoverHiddenWindows.count,
            "popoverCardOrderOverride": prefs.subscriptionProviderOrder.map(\.raw),
            "subscriptionCards": composed.accountSettingsProviderOrder.map(\.raw),
            "menuBarMode": store.menuBarMeterSelection.mode.rawValue,
            "menuBarDefaultLimit": defaultMeterLimit,
            "menuBarProviderGroups": composed.menuBarMeterRows.filter(\.isShown).map(\.providerGroup.raw).uniqued(),
            "menuBarShowLabels": store.showMenuBarLabels,
            "menuBarShownMeters": store.menuBarMeterSelection.items.count,
            "menuBarHiddenMeters": store.menuBarMeterSelection.hidden.count,
            "legacyMenuBarBadges": prefs.menuBarAccountBadges.count,
            "legacyMenuBarShowPercentage": prefs.showMenuBarPercentage,
            "legacyMenuBarShowAllAccounts": prefs.showAllProviderAccountsInMenuBar,
            "legacyMenuBarIconStyle": prefs.menuBarIconStyle.rawValue,
            "meterStyle": [prefs.meterFormat.rawValue, prefs.meterShape.rawValue, prefs.meterFill.rawValue],
            "paceSameOnBothSides": store.paceSettings.linked,
            "paceBelowLimits": [tolerance.below.greenLimit, tolerance.below.yellowLimit],
            "paceAboveLimits": [tolerance.above.greenLimit, tolerance.above.yellowLimit],
            "paceColorOverrides": PaceColors.Band.allCases.compactMap { store.paceSettings.colors[$0]?.hex },
            "paceColorChoices": Dictionary(uniqueKeysWithValues: PaceColors.Band.allCases.compactMap { band in
                store.paceSettings.colors.choice(for: band).map { (band.rawValue, $0.storedValue) }
            }),
            "paceFillColors": [false, true].flatMap { dark in
                [false, true].map { contrast in
                    PaceColors.Band.allCases.map { band in
                        let rgb = store.paceSettings.colors.fill(for: band, dark: dark, increasedContrast: contrast)
                        return PaceColors.Swatch(rgb: rgb)?.hex ?? ""
                    }
                }
            },
            "notificationsEnabled": store.notificationsEnabled,
            "signOutNotificationsEnabled": store.signOutNotificationsEnabled,
            "bankedResetNotificationsEnabled": store.bankedResetNotificationsEnabled,
            "remindersEnabled": store.useItUpRemindersEnabled,
            "reminderRules": store.reminderRules.map { [$0.leadMinutes, $0.threshold] },
            "reminderScope": store.reminderScope.map(\.rawValue).sorted(),
            "paceWarningsEnabled": store.paceWarningsEnabled,
            "paceUnderPaceEnabled": store.paceUnderPaceEnabled,
            "pacePraiseEnabled": store.pacePraiseEnabled,
            "paceExcludedAccounts": store.paceExcludedAccounts.sorted(),
            "warmUpEnabled": warmUp.isEnabled,
            "warmUpSelections": warmUp.enabled.count,
            "warmUpAnyTime": warmUp.activeHours == .anyTime,
            "automaticResetsEnabled": store.expiringResets.settings.isEnabled,
            "automaticResetLeadTimeMinutes": store.expiringResets.settings.leadTime.rawValue,
            "enabledSurfaces": store.enabledSurfaces.map(\.rawValue).sorted(),
            "apiSpendPeriod": prefs.apiSpendPeriod.rawValue,
            "renewalDates": UsageSurface.allCases.compactMap { prefs.renewalDate(for: $0.providerID) }.count,
            "antigravitySource": prefs.antigravitySourcePreference.rawValue,
            "antigravityShowOtherModels": store.showsAntigravityOtherModels,
            "grokUsagePanelEnabled": store.grokUsagePanelEnabled,
            "codexShowSparkCounters": prefs.showCodexSparkCountersInApp,
            "tracksT3Claude": store.tracksT3Claude,
        ]
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/product-defaults.json")
        let snapshot = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let expected = try #require(snapshot["core"] as? [String: Any])
        // P1: writing a missing preference uses the same value as displaying its default.
        for (key, fixtureKey) in [
            ("menuBarMeters.showLabels", "menuBarShowLabels"),
            ("paceWarningsEnabled", "paceWarningsEnabled"),
            ("paceUnderPaceEnabled", "paceUnderPaceEnabled"),
            ("pacePraiseEnabled", "pacePraiseEnabled"),
        ] {
            #expect(defaults.object(forKey: key) as? Bool == expected[fixtureKey] as? Bool)
        }
        #expect(actual.keys.sorted() == expected.keys.sorted())
        for key in actual.keys.sorted() {
            let value = try #require(actual[key])
            let baseline = try #require(expected[key])
            #expect(NSDictionary(dictionary: [key: value]) == NSDictionary(dictionary: [key: baseline]),
                    "Fresh-install preference: \(key)")
        }
    }

    // P4
    @Test func quotaSpendingStartsOffAndLeadTimeOffersEveryMinute() {
        let defaults = DemoMemoryDefaults()
        let store = UsageStore(providers: [], preferences: Preferences(defaults: defaults), accountStorage: DemoAccountStorage())
        #expect(!store.warmUp.settings.isEnabled)
        #expect(store.warmUp.settings.enabled.isEmpty)
        #expect(!store.expiringResets.settings.isEnabled)
        #expect(ExpiringResetLeadTime.allCases.map(\.rawValue) == Array(1...10))
        #expect(ExpiringResetLeadTime.allCases.map(\.interval) == (1...10).map { Double($0 * 60) })
    }

    // P2
    @Test(arguments: [false, true])
    func rebuildAndRelaunchRetainEachProviderChoice(enabled: Bool) {
        let defaults = DemoMemoryDefaults()
        let settings = Preferences(defaults: defaults)
        let fixture = DemoFixture.multiFixture(for: .sixProviders)
        func launch() -> UsageStore {
            UsageStore(providers: fixture.providers, preferences: Preferences(defaults: defaults),
                       accounts: fixture.accounts, accountStorage: DemoAccountStorage())
        }
        let initial = launch()
        for surface in UsageSurface.allCases {
            initial.setSurfaceEnabled(enabled, for: surface)
        }
        for _ in 0..<2 {
            let rebuilt = launch()
            for surface in UsageSurface.allCases {
                #expect(settings.isSurfaceEnabled(surface) == enabled, "\(surface.rawValue)")
                #expect(rebuilt.enabledSurfaces.contains(surface) == enabled, "\(surface.rawValue)")
            }
        }
    }
}
