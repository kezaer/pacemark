#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import PacemarkCore
import SwiftUI

struct ExpiringResetsSettingsPane: View {
    let store: UsageStore
    let onOpenAccounts: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let _ = BenchCounters.hit("ExpiringResetsSettingsPane")
        let enabled = store.expiringResets.settings.isEnabled
        let hasAccounts = store.displayAccounts(for: .codex).contains { !$0.isRemembered }
        SettingsPaneScaffold(SettingsPane.expiringResets.label) {
            if !hasAccounts {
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
                TimelineView(.periodic(from: .now, by: 60)) { _ in
                    accountCard(store.expiringResetRows)
                }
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
        let lines = rows.flatMap(\.inventory.lines).filter { $0.absolute != nil }
        let columns = SettingsTableTracks(columns: [
            .init(.account, .elideWithReveal(minimum: SettingsTableText.identityMinimum)),
            .init(.expires, .required(timeWidth(heading: "Expires", values: lines.compactMap(\.absolute)))),
            .init(.remaining, .required(timeWidth(heading: "In", values: lines.map(\.text))))
        ], spacing: PDS.Space.s, scale: displayScale, expanding: .account)
        return SettingsLedgerTile(title: name, provider: .codex,
                                  titleAccessibilityLabel: PDSSectionHeader.accountLabel(name, count: rows.count),
                                  caption: { EmptyView() }) {
            PDSSettingsTable(columns: columns) {
                SettingsTableHeading("Account")
                    .padding(.leading, PDS.Metrics.providerMark + PDS.Space.xs)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .pdsSettingsTableHeadingColumn(SettingsTableColumn.account.rawValue)
                timeHeading("Expires", column: .expires)
                timeHeading("In", column: .remaining)
            } rows: { columns in
                ForEach(rows) { row in
                    VStack(spacing: .zero) {
                        ForEach(row.inventory.lines.indices, id: \.self) { index in
                            expiryRow(row.inventory.lines[index], account: row.label, columns: columns)
                        }
                    }
                    .onAppear { LiveSmoke.expiringResetRowAppeared(row) }
                }
            }
        }
    }

    private func timeWidth(heading: String, values: [String]) -> CGFloat {
        max(SettingsTableText.heading.width(heading), values.map { SettingsTableText.number.width($0) }.max() ?? 0)
    }

    private func timeHeading(_ title: String, column: SettingsTableColumn) -> some View {
        SettingsTableHeading(title)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .pdsSettingsTableHeadingColumn(column.rawValue)
    }

    private func expiryRow(_ line: ExpiringResetPresentation.Line, account: String, columns: SettingsTableTracks) -> some View {
        PDSSettingsTableRow(columns: columns, lastCellSpansRemainingColumns: line.absolute == nil) {
            VStack(alignment: .leading, spacing: PDS.Space.xs) {
                Text(account).font(PopoverLedgerType.name).lineLimit(1)
                    .help(account)
                    .accessibilityLabel(line.spokenLastRead.map { "\(account), \($0)" } ?? account)
                    .accessibilityIdentifier("expiringResets.account")
                if let age = line.lastRead {
                    Text(age).font(PDS.Typography.secondary).foregroundStyle(PDS.Ink.inkTertiary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.leading, PDS.Metrics.providerMark + PDS.Space.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .pdsSettingsTableCellColumn(SettingsTableColumn.account.rawValue)
            if let absolute = line.absolute {
                timeCell(absolute, spoken: line.help, help: line.help, identifier: "expiringResets.absolute")
                    .pdsSettingsTableCellColumn(SettingsTableColumn.expires.rawValue)
                timeCell(line.text, spoken: line.spoken, help: line.help, identifier: "expiringResets.expiry")
                    .pdsSettingsTableCellColumn(SettingsTableColumn.remaining.rawValue)
            } else {
                timeCell(line.text, spoken: line.spoken, help: line.help, identifier: "expiringResets.expiry")
                    .pdsSettingsTableCellColumn("availability")
            }
        }
        .padding(.vertical, PDS.Space.s + PDS.Metrics.dividerSlot)
    }

    private func timeCell(_ title: String, spoken: String, help: String, identifier: String) -> some View {
        Text(title)
            .font(PopoverLedgerType.status)
            .foregroundStyle(PDS.Ink.inkSecondary)
            .fixedSize()
            .help(help)
            .accessibilityLabel(spoken)
            .accessibilityIdentifier(identifier)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}
