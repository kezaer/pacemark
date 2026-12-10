#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import SwiftUI
import PacemarkCore

struct LedgerSpendTable: View {
    let snapshots: [APISpendSnapshot]
    let period: String
    var width = LedgerMetrics.columnWidth(for: 1)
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
            let badgeColumn = self.badgeColumn
            ForEach(snapshots, id: \.providerID) { snapshot in
                row(snapshot, badgeColumn: badgeColumn)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("ledger.spend.row")
            }
        }
        // Spend rows share the account row recipe and group gap without dividers.
        .environment(\.pdsCardDrawsDividers, false)
        .ledgerFrame(.cardBounds, in: PopoverColumnSlot.spendID)
    }

    private var badgeColumn: CGFloat? {
        LedgerIdentityTrack.sharedWidth(snapshots.compactMap { snapshot in
            let (status, amount, ctaLabel) = Self.rowPresentation(snapshot)
            guard let badge = status.shortBadge else { return nil }
            let valueWidth = amount.map { amount in
                let value = snapshot.kind == .balance ? "\(amount) left" : amount
                return LedgerViewWidths.width(.spendAmount(value)) { Self.amountLabel(value) } + LedgerMetrics.rowGap
            } ?? 0
            let actionWidth = ctaLabel.map { label in
                LedgerViewWidths.width(.spendAction(label)) { Self.settingsAction(label, action: {}) } + LedgerMetrics.rowGap
            } ?? 0
            return LedgerIdentityTrack(name: LedgerIdentityNameLine.nameWidth(for: snapshot.displayName),
                                       chips: LedgerIdentityNameLine.chipWidth(badge) + LedgerMetrics.nameGap,
                                       room: width - 2 * PDS.Metrics.cardHorizontalInset - valueWidth - actionWidth)
        })
    }

    private func row(_ snapshot: APISpendSnapshot, badgeColumn: CGFloat?) -> some View {
        let rowID = "spend:\(snapshot.providerID.raw)"
        let (status, amount, ctaLabel) = Self.rowPresentation(snapshot)
        let message = Self.helpMessage(status, ctaLabel: ctaLabel, snapshot: snapshot)
        return LedgerRowLines(frameID: rowID, nameLinePart: .spendLine) {
            HStack(spacing: LedgerMetrics.rowGap) {
                let badge = status.shortBadge.map { LedgerIdentityNameLine.Badge(title: $0) }
                LedgerIdentityNameLine(
                    title: snapshot.displayName,
                    accessibilityLabel: amount == nil ? "\(snapshot.displayName), amount unavailable" : snapshot.displayName,
                    badge: badge, nameColumnWidth: badge == nil ? nil : badgeColumn, frameID: rowID, namePart: .spendName
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                if let amount {
                    let value = snapshot.kind == .balance ? "\(amount) left" : amount
                    Self.amountLabel(value)
                        .foregroundStyle(snapshot.isLive ? Color.primary : ProviderStyle.tertiaryText(scheme: scheme))
                        .ledgerFrame(.spendAmount, in: rowID)
                        .layoutPriority(1)
                }
            }
        } details: {
            if let message {
                LedgerHelpLine(frameID: rowID) { LedgerHelpLineText(message: message, frameID: rowID) }
            }
        } action: {
            if let ctaLabel {
                Self.settingsAction(ctaLabel, action: onOpenSettings).ledgerFrame(.spendAction, in: rowID)
            }
        }
        .pdsHoverTip([snapshot.displayName, amount, status.message].compactMap { $0 }.joined(separator: "\n"))
    }

    private static func amountLabel(_ text: String) -> some View {
        Text(text)
            .font(PopoverLedgerType.value)
            .fixedSize()
            .offset(y: LedgerMetrics.nameBaselineOffset)
            .ledgerTrailingInk(text, size: PDS.Typography.rowTitleSize)
    }

    private static func settingsAction(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(SetupChipButtonStyle(size: .small))
            .lineLimit(1)
            .fixedSize()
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
