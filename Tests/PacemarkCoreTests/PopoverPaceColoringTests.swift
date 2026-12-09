import Foundation
import Testing
@testable import PacemarkCore

struct PopoverPaceColoringTests {
    private let fable = WindowKind.other("Weekly (Fable)")
    private let period = WindowKind.unspecifiedBillingPeriod

    @Test func onlyWeeklyLimitsColorByDefault() {
        let claude: [WindowKind] = [.fiveHour, .weekly, fable]
        #expect(PopoverPaceColoring.colorsByDefault(.weekly, among: claude))
        #expect(!PopoverPaceColoring.colorsByDefault(.fiveHour, among: claude))
        #expect(!PopoverPaceColoring.colorsByDefault(fable, among: claude))
    }

    @Test func antigravityPoolWeeklyRowsCountAsWeekly() {
        let weekly = WindowKind.other("Gemini weekly")
        let fiveHour = WindowKind.other("Gemini 5h")
        #expect(AntigravityRowLabels.parse(weekly)?.window == .weekly, "fixture labels must parse as pool rows")
        let kinds = [fiveHour, weekly]
        #expect(PopoverPaceColoring.colorsByDefault(weekly, among: kinds))
        #expect(!PopoverPaceColoring.colorsByDefault(fiveHour, among: kinds))
    }

    @Test func anAccountWithoutAWeeklyLimitColorsItsLongerLimits() {
        #expect(PopoverPaceColoring.colorsByDefault(period, among: [period]))
        #expect(PopoverPaceColoring.colorsByDefault(period, among: [.fiveHour, period]))
        #expect(!PopoverPaceColoring.colorsByDefault(.fiveHour, among: [.fiveHour, period]))
    }

    @Test @MainActor func aSavedChoiceOverridesTheDefaultAndPersists() {
        let defaults = DemoMemoryDefaults()
        let account = ProviderAccount.builtIn(for: .claude)
        let kinds: [WindowKind] = [.fiveHour, .weekly, fable]
        func store() -> UsageStore {
            UsageStore(providers: [DemoUsageProvider(id: .claude, displayName: "Claude",
                                                     snapshot: .pending(for: .claude), accountID: account.id)],
                       preferences: Preferences(defaults: defaults), accountRegistry: AccountRegistry(defaults: defaults),
                       accountStorage: DemoAccountStorage(), providerFactory: { row in
                           DemoUsageProvider(id: row.providerID, displayName: "Claude",
                                             snapshot: .pending(for: row.providerID), accountID: row.id)
                       })
        }
        let first = store()
        #expect(!first.colorsPopoverWindowByPace(for: account.key, kind: .fiveHour, among: kinds))
        first.setPopoverWindowColorsByPace(true, for: account.key, kind: .fiveHour, among: kinds)
        first.setPopoverWindowColorsByPace(false, for: account.key, kind: .weekly, among: kinds)

        let reopened = store()
        #expect(reopened.colorsPopoverWindowByPace(for: account.key, kind: .fiveHour, among: kinds))
        #expect(!reopened.colorsPopoverWindowByPace(for: account.key, kind: .weekly, among: kinds))
        #expect(!reopened.colorsPopoverWindowByPace(for: account.key, kind: fable, among: kinds))

        // Returning to the default removes the saved entry instead of pinning it.
        reopened.setPopoverWindowColorsByPace(false, for: account.key, kind: .fiveHour, among: kinds)
        reopened.setPopoverWindowColorsByPace(true, for: account.key, kind: .weekly, among: kinds)
        #expect(Preferences(defaults: defaults).popoverPaceColorChoices.isEmpty)
    }
}
