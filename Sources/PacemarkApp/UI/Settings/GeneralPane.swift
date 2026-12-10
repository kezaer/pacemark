#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI
import PacemarkCore

struct GeneralSettingsPane: View {
    @Binding var launchAtLogin: Bool
    let launchAtLoginNotice: LaunchAtLoginSwitchState.Notice?
    let softwareUpdates: SoftwareUpdateControlling

    var body: some View {
        let _ = BenchCounters.hit("GeneralSettingsPane")
        SettingsPaneScaffold(SettingsPane.general.label) {
            SettingsLedgerTile {
                SettingsLedgerSwitch(title: "Open at login", help: launchAtLoginHelp, isOn: $launchAtLogin)
            }
            if softwareUpdates.canCheckForUpdates {
                SoftwareUpdatesTile(softwareUpdates: softwareUpdates)
            }
        }
    }

    private var launchAtLoginHelp: String? {
        switch launchAtLoginNotice {
        case .needsApproval:
            "Allow Pacemark in System Settings › General › Login Items."
        case .failed(suggestsMovingToApplications: true):
            "Couldn’t turn on Open at login. Move Pacemark to Applications and try again."
        case .failed(suggestsMovingToApplications: false):
            "Couldn’t turn on Open at login. Try again."
        case .failedToTurnOff:
            "Couldn’t turn off Open at login. Try again."
        case nil:
            nil
        }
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
