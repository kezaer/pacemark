#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import PacemarkCore
import SwiftUI

struct ExpiringResetsSettingsPane: View {
    let store: UsageStore
    let onOpenAccounts: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let _ = BenchCounters.hit("ExpiringResetsSettingsPane")
        let enabled = store.expiringResets.settings.isEnabled
        let rows = store.expiringResetRows
        SettingsPaneScaffold(SettingsPane.expiringResets.label) {
            if rows.isEmpty {
                SettingsLedgerTile {
                    PDSEmptyState("No Codex accounts for expiring resets.") {
                        Button("Open Accounts", action: onOpenAccounts)
                            .buttonStyle(SetupChipButtonStyle(size: .small))
                            .accessibilityIdentifier("expiringResets.openAccounts")
                    }
                }
            } else {
                SettingsLedgerTile {
                    PDSToggleRow(
                        title: "Use resets before they expire",
                        help: "Pacemark uses one banked reset per expiry on eligible Codex accounts, including T3 Code and attached folders. If a temporary error occurs, it retries every minute until the reset expires.",
                        isOn: Binding(get: { enabled }, set: store.setExpiringResetsEnabled)
                    )
                    if enabled { leadTimePicker }
                    if store.expiringResets.journalUnavailable {
                        PDSStatusLine("Automatic resets are paused while Pacemark can’t read or save their history.")
                    }
                }
                if enabled { accountCard(rows) }
            }
        }
        .animation(PacemarkMotion.resolved(PacemarkMotion.settle, .movement, reduceMotion: reduceMotion), value: enabled)
    }

    private var leadTimePicker: some View {
        PDSPickerRow("Use a reset") {
            SettingsPopUpMenu(
                items: ExpiringResetLeadTime.allCases.map {
                    let minutes = String($0.rawValue)
                    let duration = Countdown.spokenDuration("\(minutes)m")
                    return .init(id: minutes, title: "\(duration) before expiry")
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

    private func accountCard(_ rows: [UsageStore.ExpiringResetRow]) -> some View {
        let name = ProviderID.codex.displayName
        return SettingsLedgerTile(title: name, provider: .codex,
                                  titleAccessibilityLabel: PDSSectionHeader.accountLabel(name, count: rows.count),
                                  caption: { EmptyView() }) {
            ForEach(rows) { row in
                PDSRow {
                    PDSRowTitle(row.label)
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
                        PDSStatusLine("\(message).")
                    }
                }
                .onAppear { LiveSmoke.expiringResetRowAppeared(row) }
            }
        }
    }
}
