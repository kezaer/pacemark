#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import CoreText
import SwiftUI
import PacemarkCore

enum LedgerMetrics {
    static let margin: CGFloat = PDS.Space.m
    static let summaryToCards = PDS.Space.s
    static let footerContentHeight = PDS.Space.xl
    private static let footerOptics = PDSOpticalLayout.Band(height: footerContentHeight, edges: [
        statusText.capRail(firstBaseline: statusText.baseline(in: footerContentHeight)),
        .textBaseline(statusText.baseline(in: footerContentHeight)),
    ])
    private static let footerInsets = PDSOpticalLayout.insets(
        for: footerOptics, target: margin, minimumBottom: PopoverFooterActions.hitPadding
    )
    static let footerToBottom = footerInsets.bottom
    static let footerTextOffset = footerInsets.contentOffset
    static let footerTextCapCenter = statusText.capCenter(in: footerContentHeight) + footerTextOffset
    // At 11 pt the cap rail leaves less than half a point between the bands.
    static let cardToFooter = max(0, footerInsets.top)
    static let corner: CGFloat = 16
    static let summaryValueHeight: CGFloat = 21
    static let summaryCaptionHeight = 2 * statusText.lineHeight
    static let summaryCaptionGap = PDS.Space.xs / 2
    static let summaryContentHeight = headingText.lineHeight + summaryValueHeight
        + PDS.Space.s + summaryCaptionHeight + summaryCaptionGap
    static let summaryOptics = PDSOpticalLayout.Band(height: summaryContentHeight, edges: [
        headingText.capRail(firstBaseline: headingText.baseline(in: headingText.lineHeight)),
        .textBaseline(summaryContentHeight - summaryCaptionHeight
            + statusText.baseline(in: summaryCaptionHeight, lines: 2)),
    ])
    static let summaryRhythm = insetCard(summaryOptics)
    static let summaryHeight = summaryContentHeight + summaryRhythm.topInset + summaryRhythm.bottomInset
    static let emptyContentHeight = nameText.lineHeight + statusText.lineHeight + setupChipHeight + 2 * PDS.Space.s
    static let emptyOptics = PDSOpticalLayout.Band(height: emptyContentHeight, edges: [
        nameText.capRail(firstBaseline: nameText.baseline(in: nameText.lineHeight)),
        .controlBox((emptyContentHeight - setupChipHeight)...emptyContentHeight),
    ])
    static let emptyRhythm = insetCard(emptyOptics)
    static let emptyHeight = emptyContentHeight + emptyRhythm.topInset + emptyRhythm.bottomInset
    static let sectionHeaderHeight = PDS.Metrics.sectionHeader
    static let capabilityHeaderContentHeight = PDS.Metrics.row
    static let capabilityHeaderHeight = capabilityHeaderContentHeight + 2 * PDS.Space.s
    static let headerToFirstAccount: CGFloat = .zero
    // Keep the former row insets and divider slot between accounts.
    static let accountGap = 2 * PDS.Space.s + PDS.Metrics.dividerSlot
    static let detailGap: CGFloat = .zero
    static let rowHeight: CGFloat = PDS.Metrics.row
    private static let nameChipHeight = max(PDS.Metrics.metadataChipHeight, PDS.Metrics.compactMetadataChipHeight)
    static let accountContentHeight = max(rowHeight - PDS.Space.s, nameChipHeight + 2 * nameText.baselineClearance)
    static var statusFont: NSFont { .systemFont(ofSize: PDS.Typography.secondarySize) }
    static let statusText = PDSOpticalLayout.TextMetrics(font: statusFont)
    static let nameText = PDSOpticalLayout.TextMetrics(font: PopoverLedgerType.nameFont)
    static let headingText = PDSOpticalLayout.TextMetrics(font: .systemFont(
        ofSize: PDS.Typography.secondarySize, weight: .semibold
    ))
    static let wrappedStatusHeight = 2 * statusText.lineHeight
    static let setupChipHeight = PDSOpticalLayout.TextMetrics(
        font: .systemFont(ofSize: PDS.SetupChip.fontSize, weight: .semibold)
    ).lineHeight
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
    // Both popover columns use the narrower label track so a held split keeps the same row heights.
    static let detailLabelWidth = columnWidth(for: 2) - 2 * PDS.Metrics.cardHorizontalInset
        - readingWidth - limitLabelInset - rowGap
    static let sectionCorner: CGFloat = PDS.Radius.card
    static let columnGap = PDS.Space.s
    // The count chip used to add 2pt to each header. Keep the visible 1.2 provider spacing.
    static let providerCardGap: CGFloat = 6

    private static func insetCard(_ band: PDSOpticalLayout.Band) -> PDSCardRhythm {
        let insets = PDSOpticalLayout.insets(for: band, target: PDS.Metrics.cardHorizontalInset)
        return PDSCardRhythm(headerHeight: .zero, headerGap: .zero, rowGap: .zero,
                             topInset: insets.top, bottomInset: insets.bottom)
    }

    static func cardRhythm(capabilityControlHeight: CGFloat? = nil, lastRow: PDSOpticalLayout.Band) -> PDSCardRhythm {
        let headerHeight = capabilityControlHeight == nil ? PDS.Metrics.cardHeader : capabilityHeaderHeight
        var edges = [headingText.capRail(firstBaseline: headingText.baseline(in: headerHeight))]
        if let capabilityControlHeight {
            edges.append(PDSOpticalLayout.centeredControl(height: capabilityControlHeight, in: headerHeight))
        }
        let header = PDSOpticalLayout.Band(height: headerHeight, edges: edges)
        return PDSCardRhythm(header: header, headerGap: headerToFirstAccount, rowGap: accountGap, lastRow: lastRow)
    }

    static func statusLineCount(for text: String, width: CGFloat) -> Int {
        let attributed = NSAttributedString(string: text, attributes: [.font: statusFont])
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        var lines = 0
        var start = 0
        while start < attributed.length {
            let length = CTTypesetterSuggestLineBreak(typesetter, start, Double(width))
            start += max(length, 1)
            lines += 1
        }
        return max(lines, 1)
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

    // The planner reserves a common bottom rail. Align the lowest visible edge to it,
    // keeping the text and chips on a shared cap centre as plans and badges come and go.
    static func nameAlignment(hasMetadata: Bool, hasReset: Bool) -> (name: CGFloat, chip: CGFloat) {
        let textDepth = nameText.baseline(in: nameText.lineHeight) - nameText.capCenter(in: nameText.lineHeight)
        let depth = max(textDepth, hasMetadata ? PDS.Metrics.metadataChipHeight / 2 : 0,
                       hasReset ? PDS.Metrics.compactMetadataChipHeight / 2 : 0)
        let chip = nameChipHeight / 2 - depth
        return (chip + nameText.lineHeight / 2 - nameText.capCenter(in: nameText.lineHeight), chip)
    }

    static func nameLineEdge(in height: CGFloat) -> PDSOpticalLayout.Edge {
        PDSOpticalLayout.centeredControl(height: nameChipHeight, in: height)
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
    case resetLine, resetFeedback, resetButton, bankedChip, paceBar
    case capabilityLine, capabilityStatus, capabilityAction, capabilitySecondary
    case spendLine, spendAction
    case emptyHeading, emptyAction, summaryHeading, summaryCaption, summaryValue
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
