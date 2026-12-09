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
        return VStack(spacing: LedgerMetrics.detailGap) {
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

            if let ctaLabel {
                LedgerHelpLine(frameID: rowID) {
                    HStack(spacing: PDS.Space.xs) {
                        if let message = status.message, !message.isEmpty {
                            LedgerHelpLineText(message: message, frameID: rowID)
                        }
                        Button(ctaLabel, action: onOpenSettings)
                            .buttonStyle(SetupChipButtonStyle(size: .small))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .ledgerFrame(.spendAction, in: rowID)
                    }
                }
            }
        }
        .pdsHoverTip([snapshot.displayName, amount, status.message].compactMap { $0 }.joined(separator: "\n"))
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
        let lastRow: PDSOpticalLayout.Band
        if let snapshot = snapshots.last {
            let (status, _, ctaLabel) = rowPresentation(snapshot)
            if ctaLabel != nil {
                let hasMessage = status.message.map { !$0.isEmpty } ?? false
                lastRow = LedgerMetrics.helpLineOptics(
                    hasMessage: hasMessage, controlHeight: LedgerMetrics.setupChipHeight
                )
            } else {
                lastRow = LedgerMetrics.nameLineOptics(
                    chipHeight: status.shortBadge == nil ? nil : PDS.Metrics.metadataChipHeight
                )
            }
        } else {
            lastRow = LedgerMetrics.nameLineOptics()
        }
        return LedgerMetrics.cardRhythm(lastRow: lastRow)
    }

    static func slot(snapshots: [APISpendSnapshot]) -> PopoverColumnSlot {
        let rhythm = rhythm(snapshots: snapshots)
        let rowsHeight = snapshots.reduce(CGFloat.zero) { total, snapshot in
            let (_, _, ctaLabel) = rowPresentation(snapshot)
            let rowHeight = LedgerMetrics.accountContentHeight
                + (ctaLabel == nil ? .zero : LedgerMetrics.detailGap + LedgerMetrics.detailRowHeight)
            return total + rowHeight
        }
        return PopoverColumnSlot(
            id: PopoverColumnSlot.spendID, providerID: nil,
            fragmentHeader: Double(rhythm.topInset + rhythm.headerHeight + rhythm.headerGap),
            fragmentFooter: Double(rhythm.bottomInset),
            fixedHeight: Double(rowsHeight + CGFloat(max(0, snapshots.count - 1)) * rhythm.rowGap)
        )
    }
}
