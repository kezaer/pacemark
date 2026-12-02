#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import PacemarkCore

enum LedgerMetrics {
    static let margin: CGFloat = PDS.Space.m
    static let summaryToCards = PDS.Space.s
    static let cardToFooter = PDS.Space.s
    static let footerContentHeight = PDS.Space.xl
    static let footerToBottom = PDS.Space.s
    static let corner: CGFloat = 16
    static let summaryValueHeight: CGFloat = 21
    static let summaryCaptionHeight: CGFloat = 13
    // The 13pt header follows the natural section label line. PDSCard adds the outer insets.
    static let summaryContentHeight = 2 * PDS.Space.s + 13 + summaryValueHeight
        + PDS.Space.s + summaryCaptionHeight + 3 * PDS.Space.xs
    static let summaryInset = PDS.Metrics.cardVerticalInset
    static let summaryHeight = summaryContentHeight + 2 * summaryInset
    static let summaryRhythm = PDSCardRhythm(headerHeight: .zero, headerGap: .zero, rowGap: .zero,
                                           topInset: summaryInset, bottomInset: summaryInset)
    static let sectionHeaderHeight = PDS.Metrics.sectionHeader
    static let capabilityHeaderContentHeight = PDS.Metrics.row
    static let capabilityHeaderHeight = capabilityHeaderContentHeight + 2 * PDS.Space.s
    static let headerToFirstAccount: CGFloat = .zero
    // Keep the former row insets and divider slot between accounts.
    static let accountGap = 2 * PDS.Space.s + PDS.Metrics.dividerSlot
    static let detailGap: CGFloat = .zero
    static let sectionBottom = PDS.Space.m
    static let rowHeight: CGFloat = PDS.Metrics.row
    static let accountContentHeight = rowHeight - PDS.Space.s
    // Two lines of the Ledger's 11pt status face need 22pt, even with no quota.
    static let wrappedStatusHeight: CGFloat = 22
    static let detailRowHeight: CGFloat = 22
    // The API spend recovery button needs the same space as an account help row.
    static let spendRowHeight = detailRowHeight
    /// A multi-limit account groups its limit rows with a rounded vertical rule, quieter
    /// than a hairline. It sits under a reference "M" of the name so every account shares
    /// one x, and overhangs the first and last label centres by about half a line box.
    static let limitRuleWidth: CGFloat = 1.5
    static let limitRuleOverhang: CGFloat = 6.5
    static let limitRuleOpacity = 0.55
    static let limitRuleGlyphCenter = OpticalLeading.firstGlyphInkCenter(
        in: "M", font: PopoverLedgerType.nameFont, kerning: PopoverLedgerType.nameKerning
    ) ?? 0
    static let paceWidth: CGFloat = 70
    static let percentageWidth: CGFloat = 42
    static let resetWidth: CGFloat = 52
    static let rowGap: CGFloat = PDS.Space.s
    static let bankedChipPaceGap: CGFloat = PDS.Space.m
    /// Limit labels sit past the provider mark slot, where account names sat before they
    /// moved to the mark's leading edge. Settings' window table shares this indent.
    static let accountNameInset = PDS.Metrics.providerMark + nameGap
    static let limitLabelInset = accountNameInset
    static let nameGap: CGFloat = PDS.Space.xs
    static let statusIdentityWidth: CGFloat = 86
    static let readingWidth = paceWidth + percentageWidth + resetWidth + 2 * rowGap
    static let sectionCorner: CGFloat = PDS.Radius.card
    static let columnGap = PDS.Space.s
    // The count chip used to add 2pt to each header. Keep the visible 1.2 provider spacing.
    static let providerCardGap: CGFloat = 6

    static func cardRhythm(hasCapabilityRecovery: Bool = false) -> PDSCardRhythm {
        PDSCardRhythm(headerHeight: hasCapabilityRecovery ? capabilityHeaderHeight : PDS.Metrics.cardHeader,
                      headerGap: headerToFirstAccount, rowGap: accountGap, bottomInset: sectionBottom)
    }

    static func heightBeforeFirstAccount(hasCapabilityRecovery: Bool = false) -> CGFloat {
        let rhythm = cardRhythm(hasCapabilityRecovery: hasCapabilityRecovery)
        return rhythm.headerHeight + rhythm.headerGap
    }

    static func accountHeight(nameLineHeight: CGFloat, supplementalRows: Int) -> CGFloat {
        nameLineHeight + CGFloat(supplementalRows) * (detailGap + detailRowHeight)
    }

    static let columns = AccountColumnsMetrics(
        cardPadding: Double(sectionBottom / 2), cardGap: Double(providerCardGap),
        accountGap: Double(accountGap), columnWidth: Double(columnWidth(for: 1)),
        horizontalGap: Double(columnGap), spendGap: Double(PDS.Space.s)
    )

    static func width(for columns: Int) -> CGFloat { columns == 2 ? 750 : 384 }

    static func columnWidth(for columns: Int) -> CGFloat {
        (width(for: columns) - 2 * margin - CGFloat(columns - 1) * columnGap) / CGFloat(columns)
    }

    static func columnMetrics(for count: Int) -> AccountColumnsMetrics {
        var metrics = columns
        metrics.columnWidth = Double(columnWidth(for: count))
        return metrics
    }

    /// Account names start at the provider mark's painted leading edge in the card header.
    static func nameInset(for provider: ProviderID) -> CGFloat {
        let slot = PDS.Metrics.providerMark
        let mark = PacemarkBrandMark.markSize(for: provider.raw, slot: Double(slot))
        // Some marks overhang their slots by less than half a point. Keep text inside the card inset.
        return max(0, (slot - CGFloat(mark.width)) / 2)
    }
}

enum PopoverLedgerType {
    static let hero = PDS.Typography.numberLarge
    static let name = PDS.Typography.rowTitle
    static let nameKerning: CGFloat = -0.1
    static var nameFont: NSFont { .systemFont(ofSize: PDS.Typography.rowTitleSize, weight: .semibold) }
    static let sentence = PDS.Typography.secondary
    /// The figures inside secondary lines that update in place: a status clock, tile footnotes.
    static let status = PDS.Typography.numberSmall
    static let value = PDS.Typography.number
    static let unit = PDS.Typography.secondary
    static let countdown = PDS.Typography.numberSmall
}

typealias LedgerChip = PDSChip
