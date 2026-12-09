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
            ForEach(snapshots, id: \.providerID) { snapshot in
                row(snapshot)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("ledger.spend.row")
            }
        }
        // Spend rows share the account row recipe and group gap without dividers.
        .environment(\.pdsCardDrawsDividers, false)
    }

    private func row(_ snapshot: APISpendSnapshot) -> some View {
        let rowID = "spend:\(snapshot.providerID.raw)"
        let (status, amount, ctaLabel) = Self.rowPresentation(snapshot)
        let message = Self.helpMessage(status, ctaLabel: ctaLabel, snapshot: snapshot)
        // Like an account that needs sign-in: the name and its explanation stack on the left,
        // and the action sits at the trailing edge, centred on the whole block.
        return HStack(alignment: .center, spacing: LedgerMetrics.rowGap) {
            VStack(alignment: .leading, spacing: LedgerMetrics.detailGap) {
                HStack(spacing: LedgerMetrics.rowGap) {
                    LedgerIdentityNameLine(
                        title: snapshot.displayName,
                        accessibilityLabel: amount == nil ? "\(snapshot.displayName), amount unavailable" : snapshot.displayName,
                        badge: status.shortBadge.map { .init(title: $0) },
                        frameID: rowID,
                        namePart: .spendName
                    )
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
        let loading = snapshot.freshness == .pending && snapshot.amount == nil
        guard ctaLabel != nil || loading, let message = status.message, !message.isEmpty else { return nil }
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
