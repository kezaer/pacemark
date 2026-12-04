#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI
import PacemarkCore

enum LedgerMetrics {
    static let margin: CGFloat = PDS.Space.m
    static let summaryToCards = PDS.Space.s
    static let footerContentHeight = PDS.Space.xl
    // The resting 13 pt symbols reach these edges inside their centered 24 pt line.
    // Their 40 pt interaction areas extend beyond the visible footer content.
    private static let footerGlyphTopClearance: CGFloat = 5.5
    private static let footerGlyphBottomClearance: CGFloat = 5
    private static let footerOpticalBottomPadding = margin - min(footerGlyphBottomClearance,
        textBottomClearance(in: footerContentHeight, font: statusFont))
    static let footerToBottom = max(footerOpticalBottomPadding, PopoverFooterActions.hitPadding)
    // Keep the targets inside the popover and shift the ink independently of their bounds.
    static let footerInkOffset = footerToBottom - footerOpticalBottomPadding
    static let cardToFooter = margin - footerInkOffset - min(footerGlyphTopClearance,
        textCapTopClearance(in: footerContentHeight, font: statusFont))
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
    static let rowHeight: CGFloat = PDS.Metrics.row
    static let accountContentHeight = rowHeight - PDS.Space.s
    static var statusFont: NSFont { .systemFont(ofSize: PDS.Typography.secondarySize) }
    static let wrappedStatusHeight = 2 * lineBoxHeight(font: statusFont)
    static let setupChipHeight = lineBoxHeight(font: .systemFont(ofSize: PDS.SetupChip.fontSize, weight: .semibold))
        + 2 * PDS.SetupChip.smallVerticalPadding
    // Detail, help and feedback rows share a baseline rhythm. Help can hold either recovery control.
    static let detailRowHeight = max(setupChipHeight, PDS.Metrics.compactGlyphTarget)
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
    ).map { $0 - PopoverLedgerType.nameBearing("M") } ?? 0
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

    static func cardRhythm(capabilityControlHeight: CGFloat? = nil, lastRowBottomClearance: CGFloat) -> PDSCardRhythm {
        let headingFont = NSFont.systemFont(ofSize: PDS.Typography.secondarySize, weight: .semibold)
        let headerHeight = capabilityControlHeight == nil ? PDS.Metrics.cardHeader : capabilityHeaderHeight
        let capTop = textCapTopClearance(in: headerHeight, font: headingFont)
        let headerTopClearance = capabilityControlHeight.map { (headerHeight - $0) / 2 } ?? capTop
        return PDSCardRhythm(headerHeight: headerHeight, headerTopClearance: headerTopClearance.rounded(),
                             headerGap: headerToFirstAccount, rowGap: accountGap,
                             lastRowBottomClearance: (lastRowBottomClearance * 2).rounded() / 2)
    }

    static func accountHeight(nameLineHeight: CGFloat, supplementalRows: Int) -> CGFloat {
        nameLineHeight + CGFloat(supplementalRows) * (detailGap + detailRowHeight)
    }

    static let columns = AccountColumnsMetrics(
        cardPadding: 0, cardGap: Double(providerCardGap),
        accountGap: Double(accountGap), columnWidth: Double(columnWidth(for: 1)),
        horizontalGap: Double(columnGap), spendGap: Double(PDS.Space.s)
    )

    static func width(for columns: Int) -> CGFloat { columns == 2 ? 750 : 384 }

    static func columnWidth(for columns: Int) -> CGFloat {
        let count = max(columns, 1)
        return (width(for: count) - 2 * margin - CGFloat(count - 1) * columnGap) / CGFloat(count)
    }

    private static func lineBoxHeight(font: NSFont) -> CGFloat {
        // SwiftUI's text box rounds both sides of the baseline to whole points.
        ceil(font.ascender) + ceil(-font.descender) + ceil(font.leading)
    }

    private static func textCapTopClearance(in height: CGFloat, font: NSFont) -> CGFloat {
        (height - lineBoxHeight(font: font)) / 2 + ceil(font.ascender) - font.capHeight
    }

    /// The final baseline stays fixed as the text changes.
    static func textBottomClearance(in height: CGFloat, font: NSFont, lines: CGFloat = 1) -> CGFloat {
        let lineBox = lineBoxHeight(font: font)
        return (height - lines * lineBox) / 2 + lineBox - ceil(font.ascender)
    }

    static func nameBottomClearance(in height: CGFloat) -> CGFloat {
        textBottomClearance(in: height, font: PopoverLedgerType.nameFont) - nameBaselineOffset
    }

    // Align a chip's bottom to the name baseline without moving it above the shortest name row.
    // The baseline stays in place when a badge or plan appears or disappears.
    static let nameBaselineOffset = max(.zero, PDS.Metrics.metadataChipHeight - accountContentHeight
        + textBottomClearance(in: accountContentHeight, font: PopoverLedgerType.nameFont))

    static func nameChipOffset(height: CGFloat) -> CGFloat {
        -nameBottomClearance(in: height)
    }

    static func columnMetrics(for count: Int) -> AccountColumnsMetrics {
        var metrics = columns
        metrics.columnWidth = Double(columnWidth(for: count))
        return metrics
    }
}

enum PopoverLedgerType {
    static let hero = PDS.Typography.numberLarge
    static let name = PDS.Typography.rowTitle
    static let nameKerning: CGFloat = -0.1
    static var nameFont: NSFont { .systemFont(ofSize: PDS.Typography.rowTitleSize, weight: .semibold) }
    static func nameBearing(_ title: String) -> CGFloat {
        OpticalLeading.leadingInkBearing(for: title, size: PDS.Typography.rowTitleSize, weight: .semibold)
    }
    static let sentence = PDS.Typography.secondary
    /// The figures inside secondary lines that update in place: a status clock, tile footnotes.
    static let status = PDS.Typography.numberSmall
    static let value = PDS.Typography.number
    static let unit = PDS.Typography.secondary
    static let countdown = PDS.Typography.numberSmall
}

typealias LedgerChip = PDSChip

/// Optional frame reporting for the offscreen hosted Ledger tests.
enum LedgerFramePart: String {
    case cardMark, detailLabel, limitRule, spendName, spendMark
    case paceHeading, percentageHeading, resetHeading
    case nameLine, name, badge, plan, status, hiddenStatus
    case recoveryChip, continueSetup, showTerminal, overflow, stopWaiting, helpLine
    case resetLine, resetFeedback, resetButton, bankedChip
    case capabilityLine, capabilityStatus, capabilityAction, capabilitySecondary
    case spendLine, spendAction
}

extension EnvironmentValues {
    @Entry var ledgerFrameProbe: LedgerFrameProbe? = nil
}

@MainActor
final class LedgerFrameProbe {
    let receive: (String, LedgerFramePart, CGRect) -> Void

    init(_ receive: @escaping (String, LedgerFramePart, CGRect) -> Void) {
        self.receive = receive
    }
}

extension View {
    func ledgerHelpLeadingInk(_ text: String) -> some View {
        padding(.leading, -OpticalLeading.leadingInkBearing(for: text, size: PDS.Typography.secondarySize, weight: .regular))
    }

    func ledgerTrailingInk(_ text: String, size: CGFloat = PDS.Typography.secondarySize) -> some View {
        padding(.trailing, -OpticalLeading.trailingInkBearing(for: text, size: size, weight: .semibold))
            .accessibilityIdentifier(size == PDS.Typography.secondarySize ? "ledger.trailing.label" : "ledger.trailing.value")
    }

    func ledgerFrame(_ part: LedgerFramePart, in row: String) -> some View {
#if DEBUG
        modifier(LedgerFrameReport(part: part, row: row))
#else
        self
#endif
    }
}

#if DEBUG
private struct LedgerFrameReport: ViewModifier {
    let part: LedgerFramePart
    let row: String
    @Environment(\.ledgerFrameProbe) private var probe

    func body(content: Content) -> some View {
        if let probe {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { probe.receive(row, part, $0) }
        } else {
            content
        }
    }
}
#endif
