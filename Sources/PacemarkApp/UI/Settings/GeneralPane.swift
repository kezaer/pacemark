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
    @Environment(\.settingsCardContentWidth) private var contentWidth
    @Environment(\.displayScale) private var displayScale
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
                settings: Binding(get: { store.paceSettings }, set: store.setPaceSettings)
            )
            SettingsLedgerTile("Background activity") {
                let bounds = Preferences.minimumIntervalMinutes...Preferences.maximumIntervalMinutes
                PDSPickerRow("Refresh every", help: "Choose an interval from \(bounds.lowerBound) to \(bounds.upperBound) minutes.") {
                    PDSNumberField("Refresh every", unit: "min", value: refreshInterval,
                                   in: bounds, identifier: "general.refreshInterval")
                }
                if !slower.isEmpty {
                    cadenceTable(slower)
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

    private enum CadenceColumn { case provider, interval }

    private func cadenceTable(_ rows: [PollCadencePresentation.EffectiveInterval]) -> some View {
        let valueFont = PDSFittedText(font: .monospacedDigitSystemFont(ofSize: PDS.Typography.rowTitleSize, weight: .semibold))
        let values = rows.map { "Every \($0.minutes)\u{00A0}min" }
        let valueWidth = values.map { valueFont.width($0) }.reduce(SettingsTableText.heading.width("Effective interval"), max)
        let plan = PDSFittedColumns<CadenceColumn>(columns: [
            .init(.provider, .elideWithReveal(minimum: SettingsTableText.identityMinimum)),
            .init(.interval, .required(valueWidth), alignment: .trailing)
        ], spacing: PDS.Space.s, scale: displayScale, expanding: .provider).resolve(width: contentWidth)
        return VStack(spacing: .zero) {
            PDSFittedRow(plan: plan, primaryHeight: PDS.Metrics.rowCompact) {
                SettingsTableHeading("Provider").pdsFittedColumn(CadenceColumn.provider)
                SettingsTableHeading("Effective interval").pdsFittedColumn(CadenceColumn.interval)
            }
            PDSTableRows(followsHeadings: true) {
                ForEach(rows, id: \.providerID) { row in
                    let brand = store.subscriptionPresentation(for: row.providerID)
                    let name = brand.name
                    PDSFittedRow(plan: plan, primaryHeight: PDS.Metrics.row) {
                        HStack(spacing: PDS.Space.xs) {
                            ProviderLogoView(providerID: row.providerID, size: PDS.Metrics.providerMark, glyph: brand.glyph)
                            Text(name).font(PDS.Typography.body).lineLimit(1)
                        }
                        .help(name)
                        .accessibilityLabel(name)
                        .pdsFittedColumn(CadenceColumn.provider)

                        Text("Every \(row.minutes)\u{00A0}min")
                            .font(PopoverLedgerType.value)
                            .fixedSize()
                            .pdsFittedColumn(CadenceColumn.interval)
                    }
                }
            }
        }
        .pdsTableStart()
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
            if softwareUpdates.isDevelopmentBuild {
                PDSEmptyState("Automatic updates are off for development builds.")
            } else {
                SettingsLedgerSwitch(title: "Automatically check for updates", isOn: automaticChecks)
                if softwareUpdates.automaticallyChecksForUpdates {
                    SettingsLedgerSwitch(title: "Download and install updates automatically", help: "Installs when you quit Pacemark.", isOn: automaticDownloads)
                        .disabled(!softwareUpdates.allowsAutomaticUpdates)
                }
            }

            checkRow
        }
        .animation(PacemarkMotion.resolved(PacemarkMotion.settle, .movement, reduceMotion: reduceMotion), value: softwareUpdates.automaticallyChecksForUpdates)
    }

    private var checkRow: some View {
        PDSRow {
            // Sparkle's date isn't observable, so the line re-reads it on a slow tick and
            // picks up a check made while the pane is open.
            TimelineView(.periodic(from: .now, by: 15)) { _ in
                if let lastChecked = softwareUpdates.lastUpdateCheckDate {
                    Text("Last checked \(lastChecked.formatted(date: .abbreviated, time: .shortened))")
                        .font(PDS.Typography.numberSmall)
                        .foregroundStyle(PDS.Ink.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } trailing: {
            Button("Check for Updates…") {
                softwareUpdates.checkForUpdates()
            }
            .buttonStyle(SetupChipButtonStyle(size: .small))
            .controlSize(.small)
            .disabled(!softwareUpdates.presentation.canCheckForUpdates)
            .pdsOpticalBox()
        }
    }
}
