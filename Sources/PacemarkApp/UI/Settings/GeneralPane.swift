#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI
import PacemarkCore

struct GeneralSettingsPane: View {
    @Binding var intervalMinutes: Int
    @Binding var launchAtLogin: Bool
    let softwareUpdates: SoftwareUpdateControlling
    let store: UsageStore
    let onIntervalChange: (Int) -> Void
    let onLaunchAtLoginChange: (Bool) -> Void

    @Environment(\.loadingDate) private var pinnedDate
    private var controls = MenuBarMeterControls()

    var body: some View {
        let _ = BenchCounters.hit("GeneralSettingsPane")
        let slower = PollCadencePresentation.effectiveIntervals(
            for: store.providerOrder, cadences: store.pollCadences
        )
        SettingsPaneScaffold(SettingsPane.general.label) {
            MenuBarMeterLegend(
                tuning: controls.tuning, date: pinnedDate ?? Date(), tolerance: store.paceTolerance,
                linked: store.paceSettings.linked
            )
            PaceToleranceSettingsTile(
                settings: Binding(get: { store.paceSettings }, set: store.setPaceSettings),
                onForgetHistory: { await store.forgetUsageHistory() },
                hasHistorySinceForget: store.hasUsageHistorySinceForget,
                isErasePending: store.isUsageHistoryErasePending
            )
            SettingsLedgerTile("Background activity") {
                let bounds = Preferences.minimumIntervalMinutes...Preferences.maximumIntervalMinutes
                PDSPickerRow("Refresh every", help: "Choose an interval from \(bounds.lowerBound) to \(bounds.upperBound) minutes.") {
                    PDSNumberField("Refresh every", unit: "min", value: refreshInterval,
                                   in: bounds, identifier: "general.refreshInterval")
                }
                if !slower.isEmpty {
                    HStack {
                        PDSSectionHeader("Provider")
                        Spacer()
                        PDSSectionHeader("Effective interval")
                    }
                    .padding(.top, PDS.Space.xs)
                    .frame(minHeight: PDS.Metrics.rowCompact)
                    ForEach(slower, id: \.providerID) { row in
                        HStack(spacing: PDS.Space.xs) {
                            ProviderLogoView(providerID: row.providerID, size: 14)
                            Text(store.displayNames[row.providerID] ?? row.providerID.displayName)
                                .font(PDS.Typography.body)
                            Spacer()
                            Text("Every \(row.minutes)\u{00A0}min")
                                .font(PopoverLedgerType.value)
                        }
                        .frame(minHeight: PDS.Metrics.row)
                    }
                    SettingsLedgerHelp("Providers read through a CLI take turns, so when one has many accounts, Pacemark reads each of them less often than you chose.")
                        .padding(.vertical, PDS.Space.xs)
                }
                SettingsLedgerSwitch(title: "Open at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in onLaunchAtLoginChange(enabled) }
            }

            if softwareUpdates.canCheckForUpdates {
                SoftwareUpdatesTile(softwareUpdates: softwareUpdates)
            }
        }
    }

    private var refreshInterval: Binding<Int> {
        Binding(get: { intervalMinutes }, set: { minutes in
            intervalMinutes = minutes
            onIntervalChange(minutes)
        })
    }
}

struct SoftwareUpdatesTile: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let softwareUpdates: SoftwareUpdateControlling
    private var automaticChecks: Binding<Bool> {
        Binding(
            get: { softwareUpdates.automaticallyChecksForUpdates },
            set: { softwareUpdates.automaticallyChecksForUpdates = $0 }
        )
    }

    private var automaticDownloads: Binding<Bool> {
        Binding(
            get: { softwareUpdates.automaticallyDownloadsUpdates },
            set: { softwareUpdates.automaticallyDownloadsUpdates = $0 }
        )
    }

    var body: some View {
        SettingsLedgerTile("Updates") {
            SettingsLedgerSwitch(title: "Automatically check for updates", isOn: automaticChecks)
            if softwareUpdates.automaticallyChecksForUpdates {
                SettingsLedgerSwitch(title: "Download and install updates automatically", help: "Installs when you quit Pacemark.", isOn: automaticDownloads)
                    .disabled(!softwareUpdates.allowsAutomaticUpdates)
            }

            checkRow.frame(minHeight: PDS.Metrics.row)
        }
        .animation(PacemarkMotion.resolved(PacemarkMotion.settle, .movement, reduceMotion: reduceMotion), value: softwareUpdates.automaticallyChecksForUpdates)
    }

    private var checkRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: PDS.Space.m) {
            Button("Check for Updates…") {
                softwareUpdates.checkForUpdates()
            }
            .buttonStyle(SetupChipButtonStyle(size: .small))
            .controlSize(.small)
            .disabled(!softwareUpdates.presentation.canCheckForUpdates)
            Spacer(minLength: PDS.Space.m)
            // Sparkle's date isn't observable, so the line re-reads it on a slow tick and
            // picks up a check made while the pane is open.
            TimelineView(.periodic(from: .now, by: 15)) { _ in
                if let lastChecked = softwareUpdates.lastUpdateCheckDate {
                    Text("Last checked \(lastChecked.formatted(date: .abbreviated, time: .shortened))")
                        .font(PDS.Typography.numberSmall)
                        .foregroundStyle(PDS.Ink.inkSecondary)
                        .lineLimit(1)
                }
            }
        }
    }
}
