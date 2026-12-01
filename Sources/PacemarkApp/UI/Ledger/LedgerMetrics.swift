#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import PacemarkCore

enum LedgerLayoutVariant: String, Sendable {
    case inline = "A", repeated = "B", polished = "C", tiles = "D"
    case indentedLimits = "C1", flushLimits = "C2"
    case verticalLimitRule = "C1v-a", joinedLimitRule = "C1v-b"
    case centeredLimitRule = "C1v-c", thickCenteredLimitRule = "C1v-d"
    case steadyLimitRule = "C1v-e", steadyLimitRuleNoDivider = "C1v-f"

    /// C1v-e/f: one rule x for every account and a span that overhangs the first and last
    /// limit labels equally.
    var steadyRule: Bool { self == .steadyLimitRule || self == .steadyLimitRuleNoDivider }
    var drawsAccountDividers: Bool { self != .steadyLimitRuleNoDivider }

    var alignsNamesWithMark: Bool { drawsNameRule || drawsVerticalRule }
    var drawsNameRule: Bool { self == .indentedLimits || self == .flushLimits || self == .joinedLimitRule }
    var drawsVerticalRule: Bool { self == .verticalLimitRule || self == .joinedLimitRule || centeredRuleWidth != nil }
    var centeredRuleWidth: CGFloat? {
        switch self {
        case .centeredLimitRule: 1.5
        case .thickCenteredLimitRule: 2
        case .steadyLimitRule, .steadyLimitRuleNoDivider: 1.5
        default: nil
        }
    }

    static let demo: Self? = {
        switch DemoFixture.scenarioRequest() {
        case .singleAccount, .multiAccount: break
        default: return nil
        }
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--ledger-variant"), args.indices.contains(index + 1) else { return nil }
        return Self(rawValue: args[index + 1])
    }()

    // Each tile fits a limit, its percentage, a short bar and the compact reset clock.
    static let tileWidth: CGFloat = 100
    static let tileBandHeight: CGFloat = 34
    static let tilesPerBand = 3

    // B needs space for the repeated account name, limit, plan and banked-reset chip.
    static let repeatedPaceWidth: CGFloat = 44
    static let repeatedPercentageWidth: CGFloat = 34
}

enum LedgerMetrics {
    static let margin: CGFloat = PDS.Space.m
    static let corner: CGFloat = 16
    static let permissionRowHeight: CGFloat = 38
    static let summaryHeight: CGFloat = 2 * PDS.Space.m + 13 + 21 + PDS.Space.s + 13 + 3 * PDS.Space.xs
    static let sectionHeaderHeight = PDS.Metrics.sectionHeader
    static let sectionTop: CGFloat = PDS.Space.xs
    static let sectionBottom: CGFloat = PDS.Space.xs
    static let rowHeight: CGFloat = PDS.Metrics.row
    static let accountContentHeight = rowHeight - PDS.Space.s
    static let paddedRowHeight = accountContentHeight + 2 * PDS.Space.s
    static let detailRowHeight: CGFloat = 22
    // Grouping rules sit below the full-strength account separator in the visual hierarchy.
    static let accountRuleOpacity = 0.55
    static let steadyRuleOverhang: CGFloat = 6.5
    static let paceWidth: CGFloat = 70
    static let percentageWidth: CGFloat = 42
    static let resetWidth: CGFloat = 52
    static let rowGap: CGFloat = PDS.Space.s
    static let accountNameInset = PDS.Metrics.providerMark + nameGap
    static let nameGap: CGFloat = PDS.Space.xs
    static let statusIdentityWidth: CGFloat = 86
    static let readingWidth = paceWidth + percentageWidth + resetWidth + 2 * rowGap
    static let sectionCorner: CGFloat = PDS.Radius.card
    static let columnGap = PDS.Space.s

    static let columns = AccountColumnsMetrics(
        cardPadding: Double((sectionTop + sectionBottom) / 2), cardGap: Double(PDS.Space.s), accountGap: Double(PDS.Metrics.dividerSlot), columnWidth: 360, horizontalGap: Double(columnGap)
    )

    static func width(for columns: Int) -> CGFloat { columns == 2 ? 750 : 384 }

    static func accountNameInset(for provider: ProviderID, variant: LedgerLayoutVariant?) -> CGFloat {
        guard variant?.alignsNamesWithMark == true else { return accountNameInset }
        let slot = PDS.Metrics.providerMark
        let mark = PacemarkBrandMark.markSize(for: provider.raw, slot: Double(slot))
        // Some marks overhang their slots by less than half a point. Keep text inside the card inset.
        return max(0, (slot - CGFloat(mark.width)) / 2)
    }

    static func readingWidth(for variant: LedgerLayoutVariant?) -> CGFloat {
        paceWidth(for: variant) + percentageWidth(for: variant) + resetWidth + 2 * rowGap
    }

    static func paceWidth(for variant: LedgerLayoutVariant?) -> CGFloat {
        variant == .repeated ? LedgerLayoutVariant.repeatedPaceWidth : paceWidth
    }

    static func percentageWidth(for variant: LedgerLayoutVariant?) -> CGFloat {
        variant == .repeated ? LedgerLayoutVariant.repeatedPercentageWidth : percentageWidth
    }
}

enum PopoverLedgerType {
    static let hero = PDS.Typography.numberLarge
    static let caps = PDS.Typography.caps
    static let column = PDS.Typography.caps
    static let name = PDS.Typography.rowTitle
    static let nameKerning: CGFloat = -0.1
    static var nameFont: NSFont { .systemFont(ofSize: PDS.Typography.rowTitleSize, weight: .semibold) }
    static let sentence = PDS.Typography.secondary
    static let value = PDS.Typography.number
    static let unit = PDS.Typography.secondary
    static let countdown = PDS.Typography.numberSmall
    static let chip = PDS.Typography.caps
}

typealias LedgerChip = PDSChip
