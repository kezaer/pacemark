import Testing
import Foundation
import PacemarkTestSupport
@testable import PacemarkCore

/// U8 test scenarios: renewal-date round-trip and poll-interval persistence/default.
struct PreferencesTests {
    private func freshDefaults() -> UserDefaults {
        DemoMemoryDefaults()
    }

    @Test func legacyLimitsAndColorsLoadUnchangedOnBothSides() {
        let defaults = freshDefaults()
        let preferences = Preferences(defaults: defaults)
        #expect(preferences.paceSettings == PaceSettings())
        defaults.set(3, forKey: "paceGreenLimit")
        defaults.set(8, forKey: "paceYellowLimit")
        defaults.set("#087FCE", forKey: "paceColors.onPace")
        defaults.set("#67409A", forKey: "paceColors.offPace")
        defaults.set("#FFA4CD", forKey: "paceColors.farOffPace")

        let migrated = preferences.paceSettings
        #expect(migrated.linked)
        #expect(migrated.tolerance == PaceTolerance(greenLimit: 3, yellowLimit: 8))
        #expect(migrated.colors == DemoFixture.customPaceColors)

        defaults.removeObject(forKey: "paceYellowLimit")
        #expect(preferences.paceSettings.tolerance == PaceTolerance(greenLimit: 3, yellowLimit: 15))
        defaults.set(50, forKey: "paceYellowLimit")
        defaults.removeObject(forKey: "paceGreenLimit")
        #expect(preferences.paceSettings.tolerance == PaceTolerance(greenLimit: 7, yellowLimit: 50))
        defaults.set(40, forKey: "paceGreenLimit")
        defaults.set(0, forKey: "paceYellowLimit")
        #expect(preferences.paceSettings.tolerance == PaceTolerance(greenLimit: 30, yellowLimit: 31))
    }

    @Test func readingPaceDefaultsLeavesPreferencesUnsetAndSavedChoicesIntact() {
        let defaults = freshDefaults()
        let preferences = Preferences(defaults: defaults)
        #expect(preferences.paceSettings.tolerance == .init(greenLimit: 7, yellowLimit: 15))
        #expect(defaults.object(forKey: "paceSettings.v1") == nil)
        #expect(defaults.object(forKey: "paceGreenLimit") == nil)
        #expect(defaults.object(forKey: "paceYellowLimit") == nil)

        var saved = PaceSettings(tolerance: .init(greenLimit: 10, yellowLimit: 20))
        saved.setSwatch(PaceColors.Swatch(hex: "#29A84D"), for: .onPaceBelow)
        preferences.paceSettings = saved
        #expect(Preferences(defaults: defaults).paceSettings == saved)
    }

    @Test func neutralPaceColorsRoundTripAsTokensAndSurviveLinking() throws {
        let defaults = freshDefaults()
        let preferences = Preferences(defaults: defaults)
        let white = try #require(PaceColors.Swatch(hex: "#FFFFFF"))
        var settings = PaceSettings(linked: false)
        settings.setSwatch(white, for: .onPaceBelow)
        settings.setColorChoice(.neutral, for: .above)
        settings.setLinked(true)
        preferences.paceSettings = settings

        settings = Preferences(defaults: defaults).paceSettings
        settings.setLinked(false)
        #expect(settings.colors.choice(for: .onPaceBelow) == .custom(white))
        #expect(settings.colors.choice(for: .onPaceAbove) == .neutral)
        #expect(settings.colors.choice(for: .above) == .neutral)
        #expect(settings.colors.choice(for: .below) == nil)

        settings.setColorChoice(.neutral, for: .onPaceBelow)
        preferences.paceSettings = settings
        let data = try #require(defaults.data(forKey: "paceSettings.v1"))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["colors"] as? [String: String] == [
            "onPaceBelow": "neutral", "onPaceAbove": "neutral", "above": "neutral"
        ])

        settings.resetColors()
        #expect(settings.linked)
        #expect(settings.colors.choice(for: .onPaceBelow) == .neutral)
        #expect(settings.colors.choice(for: .onPaceAbove) == .neutral)
        #expect(settings.colors.choice(for: .above) == nil)
    }

    @Test func asymmetricSettingsRoundTripAsOneRecordWithHexSwatches() throws {
        let defaults = freshDefaults()
        defaults.set("#FFFFFF", forKey: "paceColors.offPace")
        let preferences = Preferences(defaults: defaults)
        let settings = DemoFixture.asymmetricPaceSettings
        preferences.paceSettings = settings
        #expect(Preferences(defaults: defaults).paceSettings == settings)
        let data = try #require(defaults.data(forKey: "paceSettings.v1"))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["linked"] as? Bool == false)
        let colors = try #require(object["colors"] as? [String: String])
        #expect(colors == ["onPaceBelow": "#087FCE", "onPaceAbove": "#D88725", "below": "#67409A", "farBelow": "#FFA4CD",
                           "above": "#106958", "farAbove": "#73DCC0"])
    }

    @Test(arguments: [false, true])
    func fiveColorRecordUsesItsSharedOnPaceColorForBothSides(linked: Bool) {
        let defaults = freshDefaults()
        let previous = """
            {"linked":\(linked),
             "tolerance":{"below":{"greenLimit":6,"yellowLimit":18},"above":{"greenLimit":12,"yellowLimit":25}},
             "colors":{"onPace":"#087FCE","above":"#106958"},
             "savedAboveColors":{"above":"#106958"}}
            """
        defaults.set(Data(previous.utf8), forKey: "paceSettings.v1")
        let preferences = Preferences(defaults: defaults)
        var settings = preferences.paceSettings
        #expect(settings.linked == linked)
        #expect(settings.colors[.onPaceBelow]?.hex == "#087FCE")
        #expect(settings.colors[.onPaceAbove]?.hex == "#087FCE")
        preferences.paceSettings = settings
        settings = preferences.paceSettings
        settings.setLinked(false)
        #expect(settings.colors[.onPaceAbove]?.hex == "#087FCE")
        #expect(settings.colors[.above]?.hex == "#106958")
    }

    @Test func previousLinkedRecordRestoresTheIndependentAboveChoices() {
        let defaults = freshDefaults()
        let previous = """
            {"sameOnBothSides":true,
             "tolerance":{"below":{"greenLimit":6,"yellowLimit":20},"above":{"greenLimit":10,"yellowLimit":20}},
             "colors":{"above":"#106958"}}
            """
        defaults.set(Data(previous.utf8), forKey: "paceSettings.v1")
        var settings = Preferences(defaults: defaults).paceSettings
        #expect(settings.linked)
        #expect(settings.tolerance.above == .init(greenLimit: 6, yellowLimit: 20))
        #expect(settings.colors[.above] == nil)
        settings.setLinked(false)
        #expect(settings.tolerance.above == .init(greenLimit: 10, yellowLimit: 20))
        #expect(settings.colors[.above]?.hex == "#106958")
    }

    @Test func malformedPaceColorsFallBackIndependently() throws {
        let defaults = freshDefaults()
        let preferences = Preferences(defaults: defaults)
        defaults.set("#087FCE", forKey: "paceColors.onPace")
        defaults.set(0xA968DB, forKey: "paceColors.offPace")
        for invalid in ["OFF", "#ab12", "#01234G", "#+12345", "#FF00FF33", " #012345"] {
            defaults.set(invalid, forKey: "paceColors.farOffPace")
            #expect(preferences.paceSettings.colors[.farBelow] == nil)
        }
        #expect(preferences.paceSettings.colors[.below] == nil)
        let expected = try #require(PaceColors.Swatch(hex: "#087FCE"))
        #expect(preferences.paceSettings.colors[.onPaceBelow] == expected)
        #expect(preferences.paceSettings.colors[.onPaceAbove] == expected)
        for dark in [false, true] {
            for increasedContrast in [false, true] {
                #expect(preferences.paceSettings.colors.fill(for: .farBelow, dark: dark, increasedContrast: increasedContrast)
                        == PacemarkSeverityColorValues.criticalFill(dark: dark, increasedContrast: increasedContrast))
                for band: PaceColors.Band in [.onPaceBelow, .onPaceAbove] {
                    #expect(preferences.paceSettings.colors.fill(for: band, dark: dark, increasedContrast: increasedContrast) == expected.rgb)
                }
            }
        }
    }

    @MainActor @Test func linkingAndUnlinkingRestoresTheIndependentChoices() {
        let defaults = freshDefaults()
        let preferences = Preferences(defaults: defaults)
        let asymmetric = DemoFixture.asymmetricPaceSettings
        preferences.paceSettings = asymmetric
        let store = UsageStore(providers: [], preferences: preferences)
        let originalRevision = store.pacePreferenceRevision

        var settings = store.paceSettings
        settings.setLinked(true)
        store.setPaceSettings(settings)
        #expect(store.paceTolerance.below == store.paceTolerance.above)
        #expect(store.paceColors[.below] == store.paceColors[.above])
        #expect(store.paceColors[.farBelow] == store.paceColors[.farAbove])
        #expect(store.paceColors[.onPaceBelow] == store.paceColors[.onPaceAbove])
        #expect(store.pacePreferenceRevision != originalRevision)
        #expect(preferences.paceSettings == settings)

        settings = preferences.paceSettings
        settings.setLinked(false)
        store.setPaceSettings(settings)
        #expect(store.paceSettings == asymmetric)
        #expect(store.paceColors[.above] != store.paceColors[.below])
        #expect(store.paceColors[.onPaceAbove] != store.paceColors[.onPaceBelow])
        #expect(store.paceTolerance.above != store.paceTolerance.below)
    }

    @Test func linkedOnPaceEditsPreserveAStoredDefaultAboveColor() {
        let preferences = Preferences(defaults: freshDefaults())
        var settings = PaceSettings(linked: false)
        let below = PaceColors.Swatch(hex: "#087FCE")
        let linkedColor = PaceColors.Swatch(hex: "#D88725")
        settings.setSwatch(below, for: .onPaceBelow)
        #expect(settings.colors[.onPaceBelow] == below)
        #expect(settings.colors[.onPaceAbove] == nil)
        settings.setLinked(true)
        settings.setSwatch(linkedColor, for: .onPaceBelow)
        #expect(settings.colors[.onPaceAbove] == linkedColor)
        preferences.paceSettings = settings
        settings = preferences.paceSettings
        settings.setLinked(false)
        #expect(settings.colors[.onPaceBelow] == linkedColor)
        #expect(settings.colors[.onPaceAbove] == nil)
    }

    @Test func linkedEditsApplyToBothSidesAndUnlinkedEditsStayOnOneSide() {
        var settings = PaceSettings()
        let limits = PaceTolerance.Limits(greenLimit: 3, yellowLimit: 8)
        let swatch = DemoFixture.customPaceColors[.below]
        settings.setLimits(limits, for: .fast)
        settings.setSwatch(swatch, for: .below)
        settings.setLinked(false)
        #expect(settings.tolerance.below == limits)
        #expect(settings.tolerance.above == limits)
        #expect(settings.colors[.below] == swatch)
        #expect(settings.colors[.above] == swatch)
        settings.setLimits(.default, for: .slow)
        settings.setSwatch(nil, for: .above)
        #expect(settings.tolerance.below == limits)
        #expect(settings.tolerance.above == .default)
        #expect(settings.colors[.below] == swatch)
        #expect(settings.colors[.above] == nil)
    }

    @Test func draggingTheLinkedSliderThroughTheSavedAboveValueRetainsIt() {
        let defaults = freshDefaults()
        let preferences = Preferences(defaults: defaults)
        let savedAbove = PaceTolerance.Limits(greenLimit: 10, yellowLimit: 20)
        var settings = PaceSettings(linked: false, tolerance: .init(
            below: .init(greenLimit: 6, yellowLimit: 20), above: savedAbove
        ))
        settings.setLinked(true)
        for step in 7...14 {
            let limits = settings.tolerance.below.settingGreenLimit(step)
            settings.setLimits(limits, for: .fast)
            #expect(settings.tolerance.below == limits)
            #expect(settings.tolerance.above == limits)
            preferences.paceSettings = settings
            settings = Preferences(defaults: defaults).paceSettings
            #expect(settings.linked)
        }
        settings.setLinked(false)
        #expect(settings.tolerance.below == .init(greenLimit: 14, yellowLimit: 20))
        #expect(settings.tolerance.above == savedAbove)
    }

    @Test func linkedColorEditsThroughTheSavedAboveColorRetainIt() {
        let defaults = freshDefaults()
        let preferences = Preferences(defaults: defaults)
        var settings = DemoFixture.asymmetricPaceSettings
        let savedAbove = settings.colors[.above]
        settings.setSwatch(nil, for: .farAbove)
        settings.setLinked(true)
        settings.setSwatch(savedAbove, for: .below)
        settings.setSwatch(nil, for: .below)
        settings.setSwatch(nil, for: .farBelow)
        settings.setSwatch(DemoFixture.customPaceColors[.farBelow], for: .farBelow)
        #expect(settings.colors[.above] == settings.colors[.below])
        #expect(settings.colors[.farAbove] == settings.colors[.farBelow])

        preferences.paceSettings = settings
        settings = Preferences(defaults: defaults).paceSettings
        settings.setLinked(false)
        #expect(settings.colors[.below] == nil)
        #expect(settings.colors[.above] == savedAbove)
        #expect(settings.colors[.farBelow] != nil)
        #expect(settings.colors[.farAbove] == nil)
    }

    @MainActor @Test func eachResetLinksBothSidesAndResetsItsOwnSetting() {
        let defaults = freshDefaults()
        let preferences = Preferences(defaults: defaults)
        let asymmetric = DemoFixture.asymmetricPaceSettings
        defaults.set("#FFFFFF", forKey: "paceColors.offPace")
        preferences.paceSettings = asymmetric
        let store = UsageStore(providers: [], preferences: preferences)

        var settings = store.paceSettings
        settings.resetColors()
        store.setPaceSettings(settings)
        #expect(preferences.paceSettings.linked)
        #expect(preferences.paceSettings.colors == .default)
        #expect(store.paceColors == .default)
        #expect(store.paceTolerance.above == asymmetric.tolerance.below)
        settings = preferences.paceSettings
        settings.setLinked(false)
        #expect(settings.tolerance == asymmetric.tolerance)
        #expect(settings.colors == .default)

        settings = asymmetric
        settings.resetTolerance()
        store.setPaceSettings(settings)
        #expect(preferences.paceSettings.linked)
        #expect(preferences.paceSettings.tolerance == .default)
        #expect(store.paceTolerance == .default)
        #expect(store.paceColors[.above] == asymmetric.colors[.below])
        settings = preferences.paceSettings
        settings.setLinked(false)
        #expect(settings.colors == asymmetric.colors)
        #expect(settings.tolerance == .default)
    }

    @Test func paceSwatchClampsAndRoundsSRGBComponents() throws {
        let swatch = try #require(PaceColors.Swatch(rgb: .init(red: -0.1, green: 0.5, blue: 1.1)))
        #expect(swatch.hex == "#0080FF")
        #expect(swatch.rgb == PacemarkRGBColor(red: 0, green: 128.0 / 255, blue: 1))
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity])
    func paceSwatchRejectsNonFiniteComponents(_ value: Double) {
        #expect(PaceColors.Swatch(rgb: .init(red: value, green: 0.5, blue: 0.5)) == nil)
        #expect(PaceColors.Swatch(rgb: .init(red: 0.5, green: value, blue: 0.5)) == nil)
        #expect(PaceColors.Swatch(rgb: .init(red: 0.5, green: 0.5, blue: value)) == nil)
    }

    @Test func renewalDateRoundTrips() {
        let prefs = Preferences(defaults: freshDefaults())
        #expect(prefs.renewalDate(for: .claude) == nil)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        prefs.setRenewalDate(date, for: .claude)
        #expect(prefs.renewalDate(for: .claude)?.timeIntervalSince1970 == date.timeIntervalSince1970)
        // Per-provider isolation: setting Claude doesn't set Codex.
        #expect(prefs.renewalDate(for: .codex) == nil)
        prefs.setRenewalDate(nil, for: .claude)
        #expect(prefs.renewalDate(for: .claude) == nil)
    }

    @Test func malformedStoredPaceLimitsFallBackIndependently() {
        let defaults = freshDefaults()
        let preferences = Preferences(defaults: defaults)

        defaults.set(true, forKey: "paceGreenLimit")
        defaults.set(false, forKey: "paceYellowLimit")
        #expect(preferences.paceSettings.tolerance == .default)

        defaults.set(8, forKey: "paceGreenLimit")
        defaults.set(26.5, forKey: "paceYellowLimit")
        #expect(preferences.paceSettings.tolerance == PaceTolerance(greenLimit: 8, yellowLimit: 15))

        defaults.set("3", forKey: "paceGreenLimit")
        defaults.set(25, forKey: "paceYellowLimit")
        #expect(preferences.paceSettings.tolerance == PaceTolerance(greenLimit: 7, yellowLimit: 25))
    }

    @Test func persistedPaceTolerancePreservesIntegerAndBooleanTypes() throws {
        try PersistentDefaultsFixture.paceTolerance.run { defaults, domain in
            defaults.set(3, forKey: "paceGreenLimit")
            defaults.set(true, forKey: "paceYellowLimit")
            #expect(defaults.synchronize())
            let reopened = try #require(UserDefaults(suiteName: domain))
            #expect(Preferences(defaults: reopened).paceSettings.tolerance == PaceTolerance(greenLimit: 3, yellowLimit: 15))
        }
    }

    @Test func intervalPersistsAndDefaults() {
        let prefs = Preferences(defaults: freshDefaults())
        #expect(prefs.pollIntervalMinutes == 1) // unset default
        prefs.pollIntervalMinutes = 12
        #expect(prefs.pollIntervalMinutes == 12)
        for (input, expected) in [(0, 1), (-3, 1), (61, 60)] {
            prefs.pollIntervalMinutes = input
            #expect(prefs.pollIntervalMinutes == expected)
        }
        prefs.pollIntervalMinutes = 1
        #expect(prefs.pollIntervalMinutes == Preferences.minimumIntervalMinutes)

        // Persisted values from older builds are clamped on read as well as write.
        let defaults = freshDefaults()
        defaults.set(5, forKey: "pollIntervalMinutes")
        #expect(Preferences(defaults: defaults).pollIntervalMinutes == 5)
        defaults.set(61, forKey: "pollIntervalMinutes")
        #expect(Preferences(defaults: defaults).pollIntervalMinutes == Preferences.maximumIntervalMinutes)
    }

    @Test func pollingEngineUsesTheSameOneMinuteFloor() {
        #expect(PollingEngine.clampedIntervalMinutes(1) == Preferences.minimumIntervalMinutes)
        #expect(PollingEngine.clampedIntervalMinutes(5) == 5)
    }

    @Test func appearancePreferenceDefaultsPersistsAndIgnoresUnknownValues() {
        let defaults = freshDefaults()
        let prefs = Preferences(defaults: defaults)
        #expect(prefs.appearancePreference == .system)

        prefs.appearancePreference = .dark
        #expect(prefs.appearancePreference == .dark)

        defaults.set("sepia", forKey: "appearancePreference")
        #expect(prefs.appearancePreference == .system)
    }

    @Test func menuBarPercentageDefaultsOffAndPersists() {
        let prefs = Preferences(defaults: freshDefaults())
        #expect(!prefs.showMenuBarPercentage)
        prefs.showMenuBarPercentage = true
        #expect(prefs.showMenuBarPercentage)
    }

    @Test func usagePercentageModeDefaultsPersistsAndIgnoresUnknownValues() {
        let defaults = freshDefaults()
        let prefs = Preferences(defaults: defaults)
        #expect(prefs.usagePercentageMode == .remaining)

        prefs.usagePercentageMode = .used
        #expect(prefs.usagePercentageMode == .used)

        defaults.set("spent", forKey: "usagePercentageMode")
        #expect(prefs.usagePercentageMode == .remaining)
    }

    @Test func accountTitleInkDefaultsPersistsAndIgnoresUnknownValues() {
        let defaults = freshDefaults()
        let prefs = Preferences(defaults: defaults)
        #expect(prefs.accountTitleInk == .neutral)

        prefs.accountTitleInk = .brand
        #expect(prefs.accountTitleInk == .brand)

        defaults.set("tinted", forKey: "accountTitleInk")
        #expect(prefs.accountTitleInk == .neutral)
    }

    @Test func accountLayoutDefaultsPersistsAndIgnoresUnknownValues() {
        let defaults = freshDefaults()
        let prefs = Preferences(defaults: defaults)
        #expect(prefs.accountLayout == .standard)

        prefs.accountLayout = .compact
        #expect(prefs.accountLayout == .compact)
        #expect(Preferences(defaults: defaults).accountLayout == .compact)

        defaults.set("dense", forKey: "accountLayout")
        #expect(prefs.accountLayout == .standard)
    }

    @Test func emailAccountNamesAreOptInAndPersist() {
        let defaults = freshDefaults()
        let prefs = Preferences(defaults: defaults)
        #expect(!prefs.useEmailAsAccountName)
        prefs.useEmailAsAccountName = true
        #expect(Preferences(defaults: defaults).useEmailAsAccountName)
        prefs.useEmailAsAccountName = false
        #expect(!Preferences(defaults: defaults).useEmailAsAccountName)
    }

    @Test func horizontalExpansionDefaultsOnAndPersistsAnOptOut() {
        let defaults = freshDefaults()
        let prefs = Preferences(defaults: defaults)
        #expect(prefs.expandAccountsHorizontally)
        prefs.expandAccountsHorizontally = false
        #expect(!Preferences(defaults: defaults).expandAccountsHorizontally)
        prefs.expandAccountsHorizontally = true
        #expect(Preferences(defaults: defaults).expandAccountsHorizontally)
    }

    @Test func meterStyleComponentsDefaultPersistAndIgnoreUnknownValuesIndependently() {
        let defaults = freshDefaults()
        let prefs = Preferences(defaults: defaults)

        #expect(prefs.meterFormat == MeterStyle.default.format)
        #expect(prefs.meterShape == MeterStyle.default.shape)
        #expect(prefs.meterFill == MeterStyle.default.fill)

        prefs.meterFormat = .full
        prefs.meterShape = .tube
        prefs.meterFill = .ghost
        #expect(prefs.meterStyle == MeterStyle(format: .full, shape: .tube, fill: .ghost))
        #expect(prefs.meterFormat == .full)
        #expect(prefs.meterShape == .tube)
        #expect(prefs.meterFill == .ghost)

        defaults.set("wide", forKey: "meterFormat")
        #expect(prefs.meterFormat == MeterStyle.default.format)
        #expect(prefs.meterShape == .tube)
        #expect(prefs.meterFill == .ghost)

        defaults.set("blob", forKey: "meterShape")
        #expect(prefs.meterShape == MeterStyle.default.shape)
        #expect(prefs.meterFill == .ghost)

        defaults.set("sparkle", forKey: "meterFill")
        #expect(prefs.meterFill == MeterStyle.default.fill)

        let replacement = MeterStyle(format: .micro, shape: .segmented, fill: .hueRamp)
        prefs.meterStyle = replacement
        #expect(prefs.meterStyle == replacement)
    }

    @Test func menuBarFillSourceMigratesEveryLegacyValue() {
        let defaults = freshDefaults()
        let prefs = Preferences(defaults: defaults)
        #expect(prefs.menuBarFillSource == .auto)

        let migrations: [(String, MenuBarFillSource)] = [
            ("none", .auto),
            ("both", .providers([.claude, .codex])),
            ("claude", .providers([.claude])),
            ("codex", .providers([.codex])),
        ]
        for (raw, expected) in migrations {
            defaults.set(raw, forKey: "menuBarFillSource")
            #expect(prefs.menuBarFillSource == expected)
        }
    }

    @Test func menuBarProviderSetPersistsInDeterministicOrder() {
        let defaults = freshDefaults()
        let prefs = Preferences(defaults: defaults)
        prefs.menuBarFillSource = .providers([.grok, .claude, .codex])

        #expect(defaults.string(forKey: "menuBarFillSource") == "providers")
        #expect(defaults.stringArray(forKey: "menuBarFillProviders") == ["claude", "codex", "grok"])
        #expect(prefs.menuBarFillSource == .providers([.claude, .codex, .grok]))
    }


    @Test func menuBarWindowSourcesDefaultAndPersistIndependently() {
        let prefs = Preferences(defaults: freshDefaults())

        #expect(prefs.menuBarWindowChoice(for: .claude) == .weekly)
        #expect(prefs.menuBarWindowChoice(for: .codex) == .weekly)

        prefs.setMenuBarWindowChoice(.fiveHour, for: .claude)

        #expect(prefs.menuBarWindowChoice(for: .claude) == .fiveHour)
        #expect(prefs.menuBarWindowChoice(for: .codex) == .weekly)
    }

    @Test func providerWindowSourcesInheritLegacySharedPreferenceUntilOverridden() {
        let defaults = freshDefaults()
        defaults.set(MenuBarWindowChoice.fiveHour.rawValue, forKey: "menuBarWindowSource")
        let prefs = Preferences(defaults: defaults)

        #expect(prefs.menuBarWindowChoice(for: .claude) == .fiveHour)
        #expect(prefs.menuBarWindowChoice(for: .codex) == .fiveHour)

        prefs.setMenuBarWindowChoice(.weekly, for: .codex)

        #expect(prefs.menuBarWindowChoice(for: .claude) == .fiveHour)
        #expect(prefs.menuBarWindowChoice(for: .codex) == .weekly)
    }

    @Test func menuBarWindowChoiceReadsPreIDValuesAndTracksExplicitChoices() {
        let defaults = freshDefaults()
        defaults.set("weekly", forKey: "menuBarWindowSource")
        defaults.set("fiveHour", forKey: "menuBarWindowSource.codex")
        let prefs = Preferences(defaults: defaults)

        #expect(prefs.menuBarWindowChoice(for: .codex) == .fiveHour)
        #expect(prefs.hasChosenMenuBarWindow(for: .codex))
        // The shared legacy value is inherited but does not count as a choice for this provider.
        #expect(prefs.menuBarWindowChoice(for: .cursor) == .weekly)
        #expect(!prefs.hasChosenMenuBarWindow(for: .cursor))

        prefs.setMenuBarWindowChoice(.window(id: "billing:Other Models"), for: .cursor)
        #expect(prefs.menuBarWindowChoice(for: .cursor) == .window(id: "billing:Other Models"))
        #expect(defaults.string(forKey: "menuBarWindowSource.cursor") == "billing:Other Models")

        prefs.setMenuBarWindowChoice(.closest, for: .claude)
        #expect(prefs.menuBarWindowChoice(for: .claude) == .closest)
    }


    @Test func codexSparkCountersDefaultOffOnBothSurfacesAndPersist() {
        let prefs = Preferences(defaults: freshDefaults())
        // Both surfaces default off (Jul 2026 density audit); Settings opts back in.
        #expect(!prefs.showCodexSparkCountersInApp)

        prefs.showCodexSparkCountersInApp = true

        #expect(prefs.showCodexSparkCountersInApp)
    }

    @Test func antigravityFiveHourWindowsDefaultOnAndPersist() {
        let defaults = freshDefaults()
        let prefs = Preferences(defaults: defaults)
        // Unset keeps today's behaviour: the 5-hour rows show.
        #expect(prefs.showsAntigravityFiveHourWindows)

        prefs.showsAntigravityFiveHourWindows = false
        #expect(!Preferences(defaults: defaults).showsAntigravityFiveHourWindows)

        prefs.showsAntigravityFiveHourWindows = true
        #expect(Preferences(defaults: defaults).showsAntigravityFiveHourWindows)
    }


    @Test func surfacesDefaultToSubscriptionsOnlyAndPersist() {
        let prefs = Preferences(defaults: freshDefaults())
        #expect(prefs.isSurfaceEnabled(.claudeSubscription))
        #expect(prefs.isSurfaceEnabled(.codexSubscription))
        #expect(!prefs.isSurfaceEnabled(.grokSubscription))
        #expect(!prefs.isSurfaceEnabled(.cursorSubscription))
        #expect(!prefs.isSurfaceEnabled(.copilotSubscription))
        #expect(!prefs.isSurfaceEnabled(.opencodeSubscription))
        #expect(!prefs.isSurfaceEnabled(.antigravitySubscription))
        #expect(!prefs.isSurfaceEnabled(.anthropicAPI))
        #expect(!prefs.isSurfaceEnabled(.openAIAPI))
        #expect(!prefs.isSurfaceEnabled(.xaiAPI))
        #expect(!prefs.isSurfaceEnabled(.cursorAPI))

        prefs.setSurfaceEnabled(false, for: .claudeSubscription)
        prefs.setSurfaceEnabled(true, for: .openAIAPI)
        #expect(!prefs.isSurfaceEnabled(.claudeSubscription))
        #expect(prefs.isSurfaceEnabled(.openAIAPI))
    }

    @Test func usageSurfaceRawValuesRemainStable() {
        #expect(UsageSurface.allCases.map(\.rawValue) == [
            "claudeSubscription",
            "codexSubscription",
            "grokSubscription",
            "copilotSubscription",
            "anthropicAPI",
            "openAIAPI",
            "xaiAPI",
            "cursorAPI",
            // KTD13: appended, never inserted, so every stored key above keeps its meaning.
            "opencodeSubscription",
            "antigravitySubscription",
        ])
        #expect(UsageSurface(rawValue: "cursorSubscription") == .cursorSubscription)
        #expect(UsageSurface.subscription(for: .cursor) == .grokSubscription)
        #expect(UsageSurface.opencodeSubscription.providerID == .opencode)
        #expect(UsageSurface.opencodeSubscription.isSubscription)
        #expect(UsageSurface.subscription(for: .opencode) == .opencodeSubscription)
        #expect(UsageSurface.api(for: .opencode) == nil)
        #expect(UsageSurface.antigravitySubscription.providerID == .antigravity)
        #expect(UsageSurface.antigravitySubscription.isSubscription)
        #expect(UsageSurface.antigravitySubscription.displayName == "Antigravity subscription")
        #expect(UsageSurface.subscription(for: .antigravity) == .antigravitySubscription)
        #expect(UsageSurface.api(for: .antigravity) == nil)
    }

    /// An install that already chose its surfaces has no Antigravity key, and must not start
    /// running `agy` on upgrade.
    @Test func antigravityStaysOffAfterAnUpgrade() {
        let defaults = freshDefaults()
        let before = Preferences(defaults: defaults)
        for surface in UsageSurface.allCases where surface != .antigravitySubscription {
            before.setSurfaceEnabled(true, for: surface)
        }
        #expect(defaults.object(forKey: "surfaceEnabled.antigravitySubscription") == nil)

        let upgraded = Preferences(defaults: defaults)
        #expect(!upgraded.isSurfaceEnabled(.antigravitySubscription))
        #expect(upgraded.isSurfaceEnabled(.opencodeSubscription))
        upgraded.setSurfaceEnabled(true, for: .antigravitySubscription)
        #expect(Preferences(defaults: defaults).isSurfaceEnabled(.antigravitySubscription))
    }

    /// R11: an install that already chose its surfaces has no OpenCode key, and must not
    /// start fetching OpenCode on upgrade.
    @Test func openCodeStaysOffAfterAnUpgrade() {
        let defaults = freshDefaults()
        let before = Preferences(defaults: defaults)
        for surface in UsageSurface.allCases where surface != .opencodeSubscription {
            before.setSurfaceEnabled(true, for: surface)
        }
        #expect(defaults.object(forKey: "surfaceEnabled.opencodeSubscription") == nil)

        let upgraded = Preferences(defaults: defaults)
        #expect(!upgraded.isSurfaceEnabled(.opencodeSubscription))
        #expect(upgraded.isSurfaceEnabled(.copilotSubscription))
        upgraded.setSurfaceEnabled(true, for: .opencodeSubscription)
        #expect(Preferences(defaults: defaults).isSurfaceEnabled(.opencodeSubscription))
    }

    @Test func removesTheLegacySettingsPaneWithoutChangingIconSize() {
        let defaults = freshDefaults()
        defaults.set("about", forKey: "settingsPane")
        defaults.set(120, forKey: "t3.menuBar.iconSize")
        let prefs = Preferences(defaults: defaults)

        prefs.removeLegacySettingsPane()
        prefs.removeLegacySettingsPane()

        #expect(defaults.object(forKey: "settingsPane") == nil)
        #expect(defaults.integer(forKey: "t3.menuBar.iconSize") == 120)
    }

    @Test func settingsPaneOrderAndGroupsMatchTheSidebar() {
        #expect(SettingsPane.allCases == [.general, .appearance, .menuBar, .notifications, .warmUp, .expiringResets, .accounts, .apiSpend, .about])
        #expect(SettingsPane.appearance.rawValue == "appearance")
        #expect(SettingsPane.appearance.label == "Popover")
        #expect(SettingsPane.Group.allCases.map(\.label) == ["App", "Sources", nil])
        #expect(SettingsPane.Group.about.panes == [.about])
        #expect(SettingsPane.Group.allCases.flatMap(\.panes) == SettingsPane.allCases)
    }

    @Test func antigravityOtherPoolDefaultsOffIndependentlyOfTheLegacyKey() {
        let defaults = freshDefaults()
        let prefs = Preferences(defaults: defaults)
        prefs.showsAntigravityFiveHourWindows = false
        #expect(!prefs.showsAntigravityOtherModels)
        prefs.showsAntigravityOtherModels = true
        #expect(Preferences(defaults: defaults).showsAntigravityOtherModels)
        prefs.showsAntigravityOtherModels = false
        #expect(!Preferences(defaults: defaults).showsAntigravityOtherModels)
    }

    @Test func apiSpendPeriodDefaultsAndPersists() {
        let prefs = Preferences(defaults: freshDefaults())
        #expect(prefs.apiSpendPeriod == .currentMonth)
        prefs.apiSpendPeriod = .rolling30Days
        #expect(prefs.apiSpendPeriod == .rolling30Days)
    }
}
