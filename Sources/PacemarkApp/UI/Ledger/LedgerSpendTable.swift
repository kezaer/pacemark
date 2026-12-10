#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import PacemarkCore

struct LedgerSpendTable: View {
    let snapshots: [APISpendSnapshot]
    let period: String
    let onOpenSettings: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        PDSCard("API spend", rhythm: Self.rhythm(snapshots: snapshots), mark: {
            Image(systemName: "creditcard")
                .font(PDS.Typography.sectionLabel)
                .imageScale(.small)
                .foregroundStyle(PDS.Ink.inkSecondary)
                .overlay {
                    if CommandLine.arguments.contains("--qa-display") {
                        Color.clear.accessibilityElement(children: .ignore)
                            .accessibilityLabel("Provider mark")
                            .accessibilityIdentifier("ledger.providerMark")
                    }
                }
                .frame(width: PDS.Metrics.providerMark, height: PDS.Metrics.providerMark, alignment: .leading)
                .ledgerFrame(.cardMark, in: PopoverColumnSlot.spendID)
        }, accessory: {
            PDSSectionHeader(period).ledgerTrailingInk(period)
        }) {
            let badgeColumn = Self.badgeColumn(snapshots)
            ForEach(snapshots, id: \.providerID) { snapshot in
                row(snapshot, badgeColumn: badgeColumn)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("ledger.spend.row")
            }
        }
        // Spend rows share the account row recipe and group gap without dividers.
        .environment(\.pdsCardDrawsDividers, false)
    }

    /// Like account rows, the badges in one card start at the widest badged name, so "OpenAI
    /// API" and "Anthropic API" put "Stale" on one edge. Nil when fewer than two rows have one.
    static func badgeColumn(_ snapshots: [APISpendSnapshot]) -> CGFloat? {
        let badged = snapshots.filter { rowPresentation($0).status.shortBadge != nil }
        guard badged.count > 1 else { return nil }
        return badged.map { LedgerBankedColumnLayout.Presentation.nameWidth(for: $0.displayName) }.max()
    }

    private func row(_ snapshot: APISpendSnapshot, badgeColumn: CGFloat?) -> some View {
        let rowID = "spend:\(snapshot.providerID.raw)"
        let (status, amount, ctaLabel) = Self.rowPresentation(snapshot)
        let message = Self.helpMessage(status, ctaLabel: ctaLabel, snapshot: snapshot)
        // Like an account that needs sign-in: the name and its explanation stack on the left,
        // and the action sits at the trailing edge, centred on the whole block.
        return HStack(alignment: .center, spacing: LedgerMetrics.rowGap) {
            VStack(alignment: .leading, spacing: LedgerMetrics.detailGap) {
                HStack(spacing: LedgerMetrics.rowGap) {
                    let badge = status.shortBadge.map { LedgerIdentityNameLine.Badge(title: $0) }
                    let nameLine = { (column: CGFloat?) in
                        LedgerIdentityNameLine(
                            title: snapshot.displayName,
                            accessibilityLabel: amount == nil ? "\(snapshot.displayName), amount unavailable" : snapshot.displayName,
                            badge: badge,
                            nameColumnWidth: column,
                            frameID: rowID,
                            namePart: .spendName
                        )
                    }
                    Group {
                        if let badgeColumn, badge != nil {
                            // A row whose badge no longer fits at the shared edge keeps it beside its name.
                            ViewThatFits(in: .horizontal) {
                                nameLine(badgeColumn)
                                nameLine(nil)
                            }
                        } else {
                            nameLine(nil)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let amount {
                        let value = snapshot.kind == .balance ? "\(amount) left" : amount
                        Text(value)
                            .font(PopoverLedgerType.value)
                            .foregroundStyle(snapshot.isLive ? Color.primary : ProviderStyle.tertiaryText(scheme: scheme))
                            .fixedSize()
                            .offset(y: LedgerMetrics.nameBaselineOffset)
                            .ledgerTrailingInk(value, size: PDS.Typography.rowTitleSize)
                            .layoutPriority(1)
                    }
                }
                .frame(height: LedgerMetrics.accountContentHeight)
                .ledgerFrame(.spendLine, in: rowID)

                if let message {
                    LedgerHelpLine(frameID: rowID) {
                        LedgerHelpLineText(message: message, frameID: rowID)
                    }
                }
            }
            if let ctaLabel {
                Button(ctaLabel, action: onOpenSettings)
                    .buttonStyle(SetupChipButtonStyle(size: .small))
                    .lineLimit(1)
                    .fixedSize()
                    .ledgerFrame(.spendAction, in: rowID)
            }
        }
        .pdsHoverTip([snapshot.displayName, amount, status.message].compactMap { $0 }.joined(separator: "\n"))
    }

    /// The help line under the name explains an action, or says the first reading is still on its
    /// way ("Waiting for cost data") so a loading row never shows a bare name.
    private static func helpMessage(_ status: APISpendRowStatus, ctaLabel: String?, snapshot: APISpendSnapshot) -> String? {
        guard ctaLabel != nil || APISpendPresentation.isAwaitingFirstReading(snapshot), let message = status.message, !message.isEmpty else { return nil }
        return message
    }

    private static func rowPresentation(
        _ snapshot: APISpendSnapshot
    ) -> (status: APISpendRowStatus, amount: String?, ctaLabel: String?) {
        let status = APISpendPresentation.rowStatus(
            freshness: snapshot.freshness, providerID: snapshot.providerID,
            displayName: snapshot.displayName, kind: snapshot.kind
        )
        let amount = APISpendPresentation.amountText(amount: snapshot.amount, currency: snapshot.currency)
        let ctaLabel = status.showsCTA(hasAmount: amount != nil) ? status.callToAction : nil
        return (status, amount, ctaLabel)
    }

    private static func rhythm(snapshots: [APISpendSnapshot]) -> PDSCardRhythm {
        guard let snapshot = snapshots.last else { return LedgerMetrics.cardRhythm(lastRow: LedgerMetrics.nameLineOptics()) }
        let (status, _, ctaLabel) = rowPresentation(snapshot)
        let chipHeight = status.shortBadge == nil ? nil : PDS.Metrics.metadataChipHeight
        let height = rowHeight(status, ctaLabel: ctaLabel, snapshot: snapshot)
        var edges = LedgerMetrics.nameLineEdges(chipHeight: chipHeight)
        if helpMessage(status, ctaLabel: ctaLabel, snapshot: snapshot) != nil {
            let lineTop = LedgerMetrics.accountContentHeight + LedgerMetrics.detailGap
            edges.append(.textBaseline(lineTop + LedgerMetrics.statusText.baseline(in: LedgerMetrics.detailRowHeight)))
        }
        if ctaLabel != nil {
            edges.append(PDSOpticalLayout.centeredControl(height: LedgerMetrics.setupChipHeight, in: height))
        }
        return LedgerMetrics.cardRhythm(lastRow: .init(height: height, edges: edges))
    }

    private static func rowHeight(_ status: APISpendRowStatus, ctaLabel: String?, snapshot: APISpendSnapshot) -> CGFloat {
        LedgerMetrics.accountContentHeight
            + (helpMessage(status, ctaLabel: ctaLabel, snapshot: snapshot) == nil
                ? .zero : LedgerMetrics.detailGap + LedgerMetrics.detailRowHeight)
    }

    static func slot(snapshots: [APISpendSnapshot]) -> PopoverColumnSlot {
        let rhythm = rhythm(snapshots: snapshots)
        let rowsHeight = snapshots.reduce(CGFloat.zero) { total, snapshot in
            let (status, _, ctaLabel) = rowPresentation(snapshot)
            return total + rowHeight(status, ctaLabel: ctaLabel, snapshot: snapshot)
        }
        return PopoverColumnSlot(
            id: PopoverColumnSlot.spendID, providerID: nil,
            fragmentHeader: Double(rhythm.topInset + rhythm.headerHeight + rhythm.headerGap),
            fragmentFooter: Double(rhythm.bottomInset),
            fixedHeight: Double(rowsHeight + CGFloat(max(0, snapshots.count - 1)) * rhythm.rowGap)
        )
    }
}
