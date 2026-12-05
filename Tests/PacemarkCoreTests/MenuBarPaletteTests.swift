import Foundation
import Testing
@testable import PacemarkCore

/// L1A: the menu bar label follows the menu bar's own appearance. Both branches are pinned
/// here because the light one cannot be seen in a unit test *or* in a screenshot taken on a
/// dark-wallpaper machine — it is only ever exercised by a light menu bar.
struct MenuBarPaletteTests {
    @Test func darkMenuBarInkIsOpaqueWhite() {
        let palette = MenuBarPalette(isDarkMenuBar: true)
        #expect(palette.ink.color == .white)
        #expect(palette.ink.opacity == 1.0)
    }

    @Test func lightMenuBarInkIsBlackAt85Percent() {
        let palette = MenuBarPalette(isDarkMenuBar: false)
        #expect(palette.ink.color == .black)
        #expect(palette.ink.opacity == 0.85)
    }

    /// Neutral liquid is defined as the ink at 0.62 — not an independent constant — so the
    /// two can never drift apart.
    @Test func neutralLiquidIsInkAt62Percent() {
        for isDark in [true, false] {
            let palette = MenuBarPalette(isDarkMenuBar: isDark)
            #expect(palette.neutralLiquid.color == palette.ink.color)
            #expect(abs(palette.neutralLiquid.opacity - palette.ink.opacity * 0.62) < 0.0001)
        }
        // The values the design doc's strips use: white @ .62 on dark, black @ .53 on light.
        #expect(abs(MenuBarPalette(isDarkMenuBar: true).neutralLiquid.opacity - 0.62) < 0.0001)
        #expect(abs(MenuBarPalette(isDarkMenuBar: false).neutralLiquid.opacity - 0.53) < 0.005)
    }

    @Test func unpacedWarningFillsUseTheSeverityTierForEachAppearance() {
        for isDark in [true, false] {
            let palette = MenuBarPalette(isDarkMenuBar: isDark)
            for severity in [UsageSeverity.low, .critical] {
                #expect(
                    palette.liquid(for: severity)
                        == PacemarkSeverityColorValues.fill(for: severity, dark: isDark, increasedContrast: false)
                )
            }
        }
    }

    @Test(arguments: [true, false], [WindowKind.unspecifiedBillingPeriod, .billingPeriod(label: "Billing period", duration: 0)])
    func unpacedGrokUsesTheOnPaceSwatchOrFixedQuotaWarningColors(dark: Bool, kind: WindowKind) throws {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let swatch = try #require(PaceColors.Swatch(hex: dark ? "#FFA4CD" : "#67409A"))
        var colors = PaceColors()
        for band in PaceColors.Band.allCases { colors[band] = swatch }
        colors[.onPaceAbove] = PaceColors.Swatch(hex: "#335599")
        let palette = MenuBarPalette(isDarkMenuBar: dark, paceColors: colors)
        let defaults = MenuBarPalette(isDarkMenuBar: dark)

        for (used, severity) in [(25.0, UsageSeverity.healthy), (50, .low), (85, .critical)] {
            let window = UsageWindow(kind: kind, utilization: used,
                                     resetsAt: now.addingTimeInterval(86_400))
            let snapshot = UsageSnapshot(providerID: .grok, windows: [window], planLabel: nil,
                                         capturedAt: now, freshness: .live)
            let row = LedgerRowRecipe(snapshot: snapshot, percentageMode: .remaining, now: now)
            let cell = try #require(row.primary)
            let reading = UsageMeterReading(window: cell.value.window)
            #expect(reading.severity == severity)
            #expect(cell.pace?.tier == nil)
            #expect(cell.pace?.colorBand == nil)

            let summary = MenuBarSummary(text: "\(100 - Int(used))%", providerID: snapshot.providerID,
                                         detail: "Grok Billing period", isNeutral: false, severity: severity)
            let meter = MenuBarMeter(summary: summary, fill: nil, isLiveReading: true, pace: cell.pace)
            #expect(meter.expectedFill == nil)
            #expect(meter.accessibilityReading == "Grok Billing period, \(100 - Int(used)) percent left")

            let band = meter.pace?.colorBand
            let fill = palette.liquid(for: severity, paceBand: band)
            let ink = palette.severityInk(for: severity, paceBand: band)
            if severity == .healthy {
                #expect(defaults.liquid(for: severity, paceBand: band)
                        == defaults.liquid(for: .healthy, paceBand: .onPaceBelow))
                #expect(defaults.severityInk(for: severity, paceBand: band) == defaults.ink)
                #expect(fill == swatch.rgb)
                #expect(ink == PacemarkTint(color: swatch.rgb, opacity: 1))
            } else {
                #expect(fill == PacemarkSeverityColorValues.fill(for: severity, dark: dark, increasedContrast: false))
                #expect(ink == PacemarkTint(color: PacemarkSeverityColorValues.color(for: severity, dark: dark), opacity: 1))
            }
        }
    }

    @Test func lightIncreaseContrastDarkensHealthyAndLowFills() {
        let standard = MenuBarPalette(isDarkMenuBar: false)
        let increased = MenuBarPalette(isDarkMenuBar: false, increasedContrast: true)
        #expect(increased.liquid(for: .low)
                == PacemarkSeverityColorValues.fill(for: .low, dark: false, increasedContrast: true))
        #expect(standard.liquid(for: .low) != increased.liquid(for: .low))
        #expect(increased.liquid(for: .healthy) == increased.liquid(for: .healthy, paceBand: .onPaceBelow))
        #expect(standard.liquid(for: .healthy) != increased.liquid(for: .healthy))
        #expect(standard.liquid(for: .critical) == increased.liquid(for: .critical))
    }

    @Test func neutralResolvesPerBarAndCustomWhiteStaysWhite() throws {
        let white = try #require(PaceColors.Swatch(hex: "#FFFFFF"))
        var settings = PaceSettings()
        settings.setSwatch(white, for: .onPaceBelow)
        let customLight = MenuBarPalette(isDarkMenuBar: false, paceColors: settings.colors)
        let customDark = MenuBarPalette(isDarkMenuBar: true, paceColors: settings.colors)
        #expect(customLight.liquid(for: .healthy, paceBand: .onPaceBelow) == white.rgb)
        #expect(customDark.liquid(for: .healthy, paceBand: .onPaceBelow) == white.rgb)

        settings.setColorChoice(.neutral, for: .onPaceBelow)
        let light = MenuBarPalette(isDarkMenuBar: false, paceColors: settings.colors)
        let dark = MenuBarPalette(isDarkMenuBar: true, paceColors: settings.colors)
        #expect(light.liquid(for: .healthy, paceBand: .onPaceBelow).red < 0.20)
        #expect(dark.liquid(for: .healthy, paceBand: .onPaceBelow).red > 0.90)
        #expect(light.severityInk(for: .healthy, paceBand: .onPaceBelow) == light.ink)
        #expect(dark.severityInk(for: .healthy, paceBand: .onPaceBelow) == dark.ink)
    }

    @Test func darkIncreaseContrastChangesNeutralAndCriticalFills() {
        let standard = MenuBarPalette(isDarkMenuBar: true)
        let increased = MenuBarPalette(isDarkMenuBar: true, increasedContrast: true)
        #expect(standard.liquid(for: .low) == increased.liquid(for: .low))
        #expect(standard.liquid(for: .healthy) != increased.liquid(for: .healthy))
        #expect(standard.liquid(for: .critical) == PacemarkSeverityColorValues.criticalFill(dark: true, increasedContrast: false))
        #expect(increased.liquid(for: .critical) == PacemarkSeverityColorValues.criticalFill(dark: true, increasedContrast: true))
        #expect(standard.severityInk(for: .critical) == increased.severityInk(for: .critical))
    }

    /// Severity *ink* is the text tier. On a dark menu bar it parts from the fill tier only at
    /// critical (the fill red fails at numeral size); on a light menu bar every fill is the
    /// vivid tier while ink keeps the darker text-safe values, so they part everywhere.
    @Test func severityInkUsesTheTextTierAndPartsFromTheFill() {
        for isDark in [true, false] {
            let palette = MenuBarPalette(isDarkMenuBar: isDark)
            for severity in [UsageSeverity.low, .critical] {
                let expected = PacemarkSeverityColorValues.color(for: severity, dark: isDark)
                #expect(palette.severityInk(for: severity) == PacemarkTint(color: expected, opacity: 1))
            }
            #expect(palette.severityInk(for: .critical).color != palette.liquid(for: .critical))
        }
        let dark = MenuBarPalette(isDarkMenuBar: true)
        #expect(dark.severityInk(for: .low).color == dark.liquid(for: .low))
        let light = MenuBarPalette(isDarkMenuBar: false)
        #expect(light.severityInk(for: .low).color != light.liquid(for: .low))
    }

    @Test(arguments: [true, false])
    func customPaceNumeralsKeepLegibleColorAndUseRegularInkOnTheOppositeBackdrop(dark: Bool) throws {
        let custom = try #require(PaceColors.Swatch(hex: dark ? "#FFA4CD" : "#67409A"))
        var colors = PaceColors()
        colors[.farBelow] = custom
        let palette = MenuBarPalette(isDarkMenuBar: dark, paceColors: colors)
        let opposite = MenuBarPalette(isDarkMenuBar: !dark, paceColors: colors)

        #expect(palette.severityInk(for: .critical, paceBand: .farBelow) == PacemarkTint(color: custom.rgb, opacity: 1))
        #expect(opposite.severityInk(for: .critical, paceBand: .farBelow) == opposite.ink)
        #expect(opposite.liquid(for: .critical, paceBand: .farBelow) == custom.rgb)
        #expect(palette.severityInk(for: .critical) == MenuBarPalette(isDarkMenuBar: dark).severityInk(for: .critical))
    }

    /// Nothing in the light branch may equal the dark branch, or the light menu bar would
    /// still be painting white-on-white.
    @Test func lightAndDarkNeverResolveToTheSameInk() {
        let dark = MenuBarPalette(isDarkMenuBar: true)
        let light = MenuBarPalette(isDarkMenuBar: false)
        #expect(dark.ink != light.ink)
        for severity in [UsageSeverity.healthy, .low, .critical] {
            #expect(dark.liquid(for: severity) != light.liquid(for: severity))
            #expect(dark.severityInk(for: severity) != light.severityInk(for: severity))
        }
    }
}
