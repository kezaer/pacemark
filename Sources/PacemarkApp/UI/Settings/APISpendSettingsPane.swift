#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI
import PacemarkCore

struct APISpendSettingsPane: View {
    let store: UsageStore
    @Binding var apiSpendPeriod: APISpendPeriod
    let surfaceBinding: (UsageSurface) -> Binding<Bool>

    var body: some View {
        let _ = BenchCounters.hit("APISpendSettingsPane")
        SettingsPaneScaffold(SettingsPane.apiSpend.label) {
            SettingsLedgerTile("Spending") {
                if store.registeredAPISpendProviderOrder.isEmpty {
                    PDSHelpText("API spend tracking is no longer available in Pacemark.")
                } else {
                    demoSpendSettings
                }
            }
        }
    }

    @ViewBuilder
    private var demoSpendSettings: some View {
        PDSPickerRow("Period") {
            Picker("Period", selection: $apiSpendPeriod) {
                ForEach(APISpendPeriod.allCases, id: \.self) { period in
                    Text(period.label).tag(period)
                }
            }
            .pdsSegmented()
            .accessibilityIdentifier("apiSpend.period")
            .fixedSize()
            .onChange(of: apiSpendPeriod) { _, period in
                store.setAPISpendPeriod(period)
                store.refreshAPISpendNow()
            }
        }
        ForEach(store.registeredAPISpendProviderOrder, id: \.self) { provider in
            if let surface = UsageSurface.api(for: provider) {
                HStack(spacing: PDS.Space.xs) {
                    ProviderLogoView(providerID: provider, size: PDS.Metrics.providerMark)
                    PDSSectionHeader(surface.displayName)
                }
                .padding(.vertical, PDS.Space.s)
                PDSPickerRow("Track spending") {
                    Toggle(surface.displayName, isOn: surfaceBinding(surface))
                        .toggleStyle(.switch)
                        .controlSize(.regular)
                        .labelsHidden()
                }
                if store.isSurfaceEnabled(surface) {
                    spendReadout(for: provider)
                }
            }
        }
    }

    private func spendReadout(for provider: ProviderID) -> some View {
        let snapshot = store.apiSpendSnapshot(for: provider)
        let status = APISpendPresentation.rowStatus(
            freshness: snapshot.freshness, providerID: snapshot.providerID,
            displayName: snapshot.displayName, kind: snapshot.kind
        )
        let amount = APISpendPresentation.amountText(amount: snapshot.amount, currency: snapshot.currency)
        let context = snapshot.kind == .balance ? "Credit balance" : snapshot.periodLabel
        return HStack(alignment: .firstTextBaseline, spacing: PDS.Space.xs) {
            if let amount {
                Text(amount)
                    .font(PopoverLedgerType.hero)
                    .foregroundStyle(snapshot.isLive ? PDS.Ink.ink : PDS.Ink.inkSecondary)
            }
            SettingsLedgerHelp(context)
                .accessibilityLabel(amount == nil ? "\(context), unavailable" : context)
            if let badge = status.shortBadge {
                LedgerChip(text: badge, outlined: true)
            }
            Spacer()
        }
        .frame(minHeight: 32)
        .help(status.message ?? "")
    }
}
