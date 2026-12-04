#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import PacemarkCore

struct LedgerSpendTable: View {
    // Keep spend rows on their established baseline within the 22 pt band.
    private static let textBaselineOffset: CGFloat = 1
    private static let badgeOffset = LedgerMetrics.nameText.baseline(
        in: PDS.Metrics.metadataChipHeight, offset: textBaselineOffset
    ) - PDS.Metrics.metadataChipHeight
    let snapshots: [APISpendSnapshot]
    let period: String
    let onOpenSettings: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        PDSCard("API spend", rhythm: Self.rhythm(snapshots: snapshots), mark: {
            Image(systemName: "creditcard").font(PDS.Typography.sectionLabel)
                .frame(height: PDS.Metrics.providerMark)
                .foregroundStyle(.secondary)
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

    }

    private func row(_ snapshot: APISpendSnapshot) -> some View {
        let rowID = "spend:\(snapshot.providerID.raw)"
        let status = APISpendPresentation.rowStatus(freshness: snapshot.freshness, providerID: snapshot.providerID,
                                                     displayName: snapshot.displayName, kind: snapshot.kind)
        let amount = APISpendPresentation.amountText(amount: snapshot.amount, currency: snapshot.currency)
        return HStack(spacing: PDS.Space.xs) {
            ProviderLogoView(providerID: snapshot.providerID, size: PDS.Metrics.providerMark, alignment: .leading)
                .ledgerFrame(.spendMark, in: rowID)
            Text(snapshot.displayName)
                .font(PopoverLedgerType.name).lineLimit(1)
                .ledgerFrame(.spendName, in: rowID)
                .offset(y: Self.textBaselineOffset)
                .accessibilityLabel(amount == nil ? "\(snapshot.displayName), amount unavailable" : snapshot.displayName)
            if let badge = status.shortBadge {
                LedgerChip(text: badge)
                    .offset(y: Self.badgeOffset)
            }
            Spacer(minLength: .zero)
            if let label = status.callToAction, status.showsCTA(hasAmount: amount != nil) {
                Button(label, action: onOpenSettings)
                    .buttonStyle(SetupChipButtonStyle(size: .small))
                    .lineLimit(1)
                    .ledgerFrame(.spendAction, in: rowID)
            }
            if let amount {
                let value = snapshot.kind == .balance ? "\(amount) left" : amount
                Text(value)
                    .font(PopoverLedgerType.value)
                    .foregroundStyle(snapshot.isLive ? Color.primary : ProviderStyle.tertiaryText(scheme: scheme))
                    .fixedSize()
                    .offset(y: Self.textBaselineOffset)
                    .ledgerTrailingInk(value, size: PDS.Typography.rowTitleSize)
            }
        }
        .frame(height: LedgerMetrics.spendRowHeight)
        .ledgerFrame(.spendLine, in: rowID)
        .pdsHoverTip([snapshot.displayName, amount, status.message].compactMap { $0 }.joined(separator: "\n"))
    }

    private static func rhythm(snapshots: [APISpendSnapshot]) -> PDSCardRhythm {
        let height = LedgerMetrics.spendRowHeight
        var edges: [PDSOpticalLayout.Edge] = []
        if let snapshot = snapshots.last {
            let status = APISpendPresentation.rowStatus(freshness: snapshot.freshness, providerID: snapshot.providerID,
                                                         displayName: snapshot.displayName, kind: snapshot.kind)
            let hasAmount = APISpendPresentation.amountText(amount: snapshot.amount, currency: snapshot.currency) != nil
            edges.append(.textBaseline(LedgerMetrics.nameText.baseline(in: height, offset: textBaselineOffset)))
            if status.callToAction != nil && status.showsCTA(hasAmount: hasAmount) {
                edges.append(PDSOpticalLayout.centeredControl(height: LedgerMetrics.setupChipHeight, in: height))
            }
        }
        return LedgerMetrics.cardRhythm(lastRow: .init(height: height, edges: edges))
    }

    static func slot(snapshots: [APISpendSnapshot]) -> PopoverColumnSlot {
        let rhythm = rhythm(snapshots: snapshots)
        return PopoverColumnSlot(id: PopoverColumnSlot.spendID, providerID: nil,
                                 fragmentHeader: Double(rhythm.headerHeight + rhythm.headerGap),
                                 fragmentFooter: Double(rhythm.bottomInset),
                                 fixedHeight: Double(LedgerMetrics.spendRowHeight * CGFloat(snapshots.count)
                                    + CGFloat(max(0, snapshots.count - 1)) * rhythm.rowGap))
    }
}
