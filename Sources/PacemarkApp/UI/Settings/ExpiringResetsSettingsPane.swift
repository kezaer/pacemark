#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import PacemarkCore
import SwiftUI

struct ExpiringResetsSettingsPane: View {
    let store: UsageStore

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let _ = BenchCounters.hit("ExpiringResetsSettingsPane")
        let enabled = store.expiringResets.settings.isEnabled
        SettingsPaneScaffold(SettingsPane.expiringResets.label, subtitle: "Use banked resets before their deadline.") {
            SettingsLedgerTile {
                PDSToggleRow(
                    title: "Use resets before they expire",
                    help: "Pacemark uses one banked reset per expiry on each supported account. If an attempt fails, it retries every minute until the reset expires.",
                    isOn: Binding(get: { enabled }, set: store.setExpiringResetsEnabled)
                )
                if enabled { leadTimePicker }
                if store.expiringResets.journalUnavailable {
                    PDSHelpText("Automatic resets are paused while Pacemark can’t read or save their history.")
                }
            }
            if enabled {
                ForEach(store.accountSettingsProviderOrder, id: \.self) { provider in
                    let accounts = store.displayAccounts(for: provider)
                    if !accounts.isEmpty { accountCard(provider, accounts: accounts) }
                }
            }
        }
        .animation(PacemarkMotion.resolved(PacemarkMotion.settle, .movement, reduceMotion: reduceMotion), value: enabled)
    }

    private var leadTimePicker: some View {
        PDSPickerRow("Use a reset") {
            SettingsPopUpMenu(
                items: ExpiringResetLeadTime.allCases.map {
                    .init(id: String($0.rawValue), title: "\($0.rawValue) minutes before expiry")
                },
                selected: String(store.expiringResets.settings.leadTime.rawValue),
                accessibilityLabel: "Use a reset before expiry",
                identifier: "expiringResets.leadTime",
                onChoose: { value in
                    if let minutes = Int(value), let lead = ExpiringResetLeadTime(rawValue: minutes) {
                        store.setExpiringResetLeadTime(lead)
                    }
                }
            )
        }
    }

    private func accountCard(_ provider: ProviderID, accounts: [DisplayAccount]) -> some View {
        PDSCard(provider.displayName, count: accounts.count, mark: {
            ProviderLogoView(providerID: provider, size: PDS.Metrics.providerMark)
        }, accessory: { EmptyView() }) {
            ForEach(accounts, id: \.key) { account in
                let row = store.expiringResetRow(for: account)
                PDSRow {
                    VStack(alignment: .leading, spacing: PDS.Space.xs) {
                        PDSRowTitle(row.label)
                        if case .unsupported(let reason) = row.status { PDSHelpText(reason) }
                    }
                } trailing: {
                    switch row.status {
                    case .supported(let activity):
                        TimelineView(.periodic(from: .now, by: 60)) { _ in
                            let text = activity.text(now: store.expiringResetsDisplayDate)
                            Text(text).font(PopoverLedgerType.status)
                                .foregroundStyle(PDS.Ink.inkSecondary)
                                .accessibilityLabel(Countdown.spokenAge(text))
                        }
                    case .paused(let message):
                        Text(message).font(PDS.Typography.secondary).foregroundStyle(PDS.Ink.inkSecondary)
                    case .unsupported:
                        Text("Not supported").font(PDS.Typography.secondary).foregroundStyle(PDS.Ink.inkSecondary)
                    }
                }
            }
        }
    }
}
