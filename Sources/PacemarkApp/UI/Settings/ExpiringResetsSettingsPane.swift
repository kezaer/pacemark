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
        return SettingsLedgerTile(title: name, provider: .codex,
                                  titleAccessibilityLabel: PDSSectionHeader.accountLabel(name, count: rows.count),
                                  caption: { EmptyView() }) {
            ForEach(rows) { row in
                ExpiringResetAccountRow(row: row)
                    .onAppear { LiveSmoke.expiringResetRowAppeared(row) }
            }
        }
    }
}

private struct ExpiringResetAccountRow: View {
    // The native disclosure supplies part of the provider mark's leading slot.
    private static let accountLabelInset = PDS.Metrics.providerMark + PDS.Space.xs
    private static let disclosureLabelInset = PDS.Metrics.providerMark - PDS.Space.s
    // The native label reserves a trailing inset that the disclosure's content does not.
    private static let disclosureTrailingInset = PDS.Space.xs

    let row: UsageStore.ExpiringResetRow
    @State private var expanded = false
    @State private var showingRecent = false

    private var inventory: ExpiringResetPresentation { row.inventory }

    var body: some View {
        if !inventory.entries.isEmpty || inventory.next != nil || !inventory.recent.isEmpty {
            PDSDisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: .zero) {
                    if let next = inventory.next {
                        label(next.label)
                            .frame(minHeight: PDS.Metrics.row)
                    }
                    entries(inventory.entries)
                    if let missing = inventory.unknownExpiryLabel {
                        trailingText(missing)
                            .frame(minHeight: PDS.Metrics.row)
                    }
                    if !inventory.recent.isEmpty {
                        PDSDisclosureGroup(isExpanded: $showingRecent) {
                            VStack(alignment: .leading, spacing: .zero) {
                                entries(inventory.recent)
                            }
                        } label: {
                            PDSRowTitle("Recent outcomes (\(inventory.recent.count))")
                                .frame(minHeight: PDS.Metrics.row)
                        }
                    }
                }
                .padding(.leading, Self.accountLabelInset)
            } label: {
                summary
                    .padding(.leading, Self.disclosureLabelInset)
                    .padding(.trailing, -Self.disclosureTrailingInset)
            }
            .accessibilityIdentifier("expiringResets.inventory.\(row.id.accountID.raw)")
        } else {
            summary.padding(.leading, Self.accountLabelInset)
        }
    }

    private var summary: some View {
        HStack(spacing: PDS.Space.s) {
            PDSRowTitle(row.label)
            Spacer(minLength: PDS.Space.s)
            VStack(alignment: .trailing, spacing: PDS.Space.xs) {
                label(inventory.summary)
                if let freshness = inventory.freshness { label(freshness) }
                if let pauseReason = row.pauseReason { trailingText("\(pauseReason).") }
            }
            .multilineTextAlignment(.trailing)
        }
        .frame(minHeight: PDS.Metrics.rowCompact)
        .accessibilityElement(children: .combine)
    }

    private func entries(_ entries: [ExpiringResetPresentation.Entry]) -> some View {
        ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
            HStack(spacing: PDS.Space.s) {
                Text(entry.when.text).font(PDS.Typography.body.monospacedDigit()).foregroundStyle(PDS.Ink.ink)
                Spacer(minLength: PDS.Space.s)
                if let status = entry.status {
                    trailingText(status)
                        .multilineTextAlignment(.trailing)
                }
            }
            .frame(minHeight: PDS.Metrics.row)
            .help(entry.when.help)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityLabel(entry.when.spoken)
        }
    }

    private func label(_ label: ExpiringResetPresentation.Label) -> some View {
        trailingText(label.text)
            .help(label.help)
            .accessibilityLabel(label.spoken)
    }

    private func trailingText(_ text: String) -> some View {
        Text(text).font(PDS.Typography.numberSmall).foregroundStyle(PDS.Ink.ink)
    }
}
