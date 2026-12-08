#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import PacemarkCore
import SwiftUI

struct AgentsSettingsPane: View {
    let controller: AgentAccessController

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsOtherApps = false
    @State private var isChangingCommand = false
    @State private var statusRefresh = 0

    var body: some View {
        let _ = BenchCounters.hit("AgentsSettingsPane")
        SettingsPaneScaffold(SettingsPane.agents.label) {
            accessTile
            if controller.serverURL != nil {
                appsTile
                    .transition(.settingsReveal(reduceMotion: reduceMotion))
            }
            if controller.isEnabled {
                commandTile
                    .transition(.settingsReveal(reduceMotion: reduceMotion))
            }
        }
        .animation(
            PacemarkMotion.resolved(PacemarkMotion.settle, .movement, reduceMotion: reduceMotion),
            value: controller.isEnabled
        )
        .animation(
            PacemarkMotion.resolved(PacemarkMotion.settle, .movement, reduceMotion: reduceMotion),
            value: controller.serverState
        )
        .sheet(isPresented: $showsOtherApps) {
            if let url = controller.serverURL {
                OtherAgentAppsSheet(url: url)
            }
        }
        .onChange(of: controller.serverURL) { _, url in
            if url == nil { showsOtherApps = false }
        }
        .task(id: statusRefresh) {
            async let apps: Void = controller.refreshApps()
            await controller.refreshCommandStatus()
            await apps
        }
        .onChange(of: controller.isEnabled) { _, enabled in
            if enabled { statusRefresh += 1 }
        }
    }

    private var accessTile: some View {
        let failure: AgentAccessController.AgentAccessFailure? = if case .failed(let reason) = controller.serverState {
            reason
        } else {
            nil
        }
        return SettingsLedgerTile {
            PDSToggleRow(
                title: "Allow agents to read pace",
                help: "Agents on this Mac can read each account’s pace from a local server. They can’t change anything in Pacemark, and asking never starts a new reading.",
                isOn: Binding(get: { controller.isEnabled }, set: controller.setEnabled)
            )
            .padding(.vertical, failure == nil ? .zero : PDS.Metrics.dividerSlot)
            if let url = controller.serverURL {
                PDSRow {
                    PDSRowTitle("Address")
                } trailing: {
                    HStack(spacing: PDS.Space.s) {
                        Text(url.absoluteString)
                            .font(PDS.Typography.code)
                        CopyFeedbackButton(copy: { OtherAgentAppsSheet.copy(url.absoluteString) }, label: "Copy address")
                            .accessibilityIdentifier("agents.copyAddress")
                    }
                }
                .transition(.settingsReveal(reduceMotion: reduceMotion))
            } else if controller.serverState == .starting {
                SettingsLedgerHelp("Starting the local server…")
            } else if let failure {
                PDSStatusLine(Self.serverError(failure))
                    .transition(.settingsReveal(reduceMotion: reduceMotion))
            }
        }
    }

    private var appsTile: some View {
        SettingsLedgerTile("Connect your agents") {
            if controller.apps.isEmpty && !controller.isLoadingApps {
                PDSEmptyState("No supported agent apps were found on this Mac.") { otherAppsButton }
            } else {
                if controller.isLoadingApps && controller.apps.isEmpty {
                    SettingsLedgerHelp("Looking for agent apps…")
                }
                ForEach(controller.apps) { app in
                    appRow(app)
                }
                PDSRow {
                    SettingsLedgerHelp("Connect adds a server named pacemark to every account Pacemark tracks for that app. Remove deletes only that entry.")
                        // Preserve divider clearance when the wrapped text frame rounds at 1×.
                        .padding(.vertical, PDS.Metrics.dividerSlot)
                } trailing: {
                    otherAppsButton
                }
            }
        }
    }

    private var otherAppsButton: some View {
        Button("Other agent apps…") { showsOtherApps = true }
            .buttonStyle(SetupChipButtonStyle(size: .small))
            .accessibilityIdentifier("agents.otherApps")
    }

    private func appRow(_ app: AgentAccessController.AppRow) -> some View {
        let row = AgentAppRowPresentation(status: app.status, activity: app.activity, error: app.errorMessage)
        return PDSRow {
            VStack(alignment: .leading, spacing: PDS.Space.xs) {
                HStack(spacing: PDS.Space.s) {
                    if let provider = app.id.settingsProvider {
                        ProviderLogoView(providerID: provider, size: PDS.Metrics.providerMark,
                                         glyph: provider.subscriptionGlyph)
                    } else {
                        Spacer(minLength: .zero)
                            .frame(width: PDS.Metrics.providerMark)
                    }
                    PDSRowTitle(app.id.settingsName)
                        .accessibilityIdentifier("agents.app.\(app.id.rawValue).name")
                }
                VStack(alignment: .leading, spacing: PDS.Space.xs) {
                    if let status = row.status {
                        Text(status)
                            .font(PDS.Typography.numberSmall)
                            .foregroundStyle(PDS.Ink.inkSecondary)
                    }
                    if let error = row.error {
                        PDSStatusLine(error)
                    }
                }
                .padding(.leading, PDS.Metrics.providerMark + PDS.Space.s)
            }
            .padding(.vertical, row.error == nil ? .zero : PDS.Metrics.dividerSlot)
            .capHeightCentered(size: PDS.Typography.rowTitleSize, weight: .regular)
        } trailing: {
            if let action = row.action {
                Button(action.rawValue) {
                    Task {
                        switch action {
                        case .connect: await controller.connect(app.id)
                        case .remove: await controller.remove(app.id)
                        }
                    }
                }
                .buttonStyle(SetupChipButtonStyle(size: .small))
                .accessibilityLabel("\(action.rawValue) \(app.id.settingsName)")
                .accessibilityIdentifier("agents.app.\(app.id.rawValue)")
            }
        }
    }

    private var commandTile: some View {
        let row = AgentCommandRowPresentation(status: controller.commandStatus)
        return SettingsLedgerTile("Command line") {
            PDSRow {
                VStack(alignment: .leading, spacing: PDS.Space.xs) {
                    PDSRowTitle("pacemark command")
                    SettingsLedgerHelp("Run pacemark pace --json to print the same data.")
                }
            } trailing: {
                HStack(spacing: PDS.Space.s) {
                    if let status = row.status {
                        Text(status)
                            .font(PDS.Typography.secondary)
                            .foregroundStyle(PDS.Ink.inkSecondary)
                    }
                    if let action = row.action {
                        Button(action.rawValue) { changeCommand(action) }
                            .buttonStyle(SetupChipButtonStyle(size: .small))
                            .disabled(isChangingCommand)
                            .accessibilityLabel("\(action.rawValue) pacemark command")
                            .accessibilityIdentifier("agents.command.action")
                    }
                }
            }
            if row.missingPATH {
                SettingsLedgerHelp("~/.local/bin isn’t on your PATH.")
            }
            if let error = controller.commandError ?? row.error {
                PDSStatusLine(error)
            }
        }
    }

    private func changeCommand(_ action: AgentCommandRowPresentation.Action) {
        guard !isChangingCommand else { return }
        isChangingCommand = true
        Task {
            defer { isChangingCommand = false }
            switch action {
            case .install: await controller.installCommand()
            case .remove: await controller.removeCommand()
            }
        }
    }

    private static func serverError(_ failure: AgentAccessController.AgentAccessFailure) -> String {
        switch failure {
        case .portInUse(let port):
            "Another app is using port \(port). Quit it, then turn this switch off and on."
        case .other:
            "Couldn’t start the local server. Turn this switch off and on to retry."
        }
    }
}

struct AgentAppRowPresentation: Equatable {
    enum Action: String { case connect = "Connect", remove = "Remove" }

    let status: String?
    let action: Action?
    let error: String?

    init(status: AgentAppStatus, activity: AgentAccessController.AppActivity, error: String?) {
        switch activity {
        case .connecting:
            (self.status, action, self.error) = ("Connecting…", nil, nil)
        case .removing:
            (self.status, action, self.error) = ("Removing…", nil, nil)
        case .idle:
            let presentation: (String?, Action?, String?) = switch status {
            case .connected(let connected, let total) where connected < total:
                ("Connected to \(connected) of \(total) accounts", .connect, error)
            case .connected(let connected, _) where connected > 1:
                ("Connected to \(connected) accounts", .remove, error)
            case .connected:
                ("Connected", .remove, error)
            case .notConnected:
                ("Not connected", .connect, error)
            case .needsUpdate:
                ("Needs update", .connect, error)
            case .conflict:
                (nil, nil, "Another server named pacemark is set up in this app. Remove it there first.")
            case .failed(let message):
                (nil, nil, error ?? message)
            }
            (self.status, action, self.error) = presentation
        }
    }
}

struct AgentCommandRowPresentation: Equatable {
    enum Action: String { case install = "Install", remove = "Remove" }

    let status: String?
    let action: Action?
    let missingPATH: Bool
    let error: String?

    init(status: PacemarkCommandStatus?) {
        let presentation: (String?, Action?, Bool, String?) = switch status {
        case nil: ("Checking…", nil, false, nil)
        case .notInstalled: (nil, .install, false, nil)
        case .installed(_, let onPATH): ("Installed in ~/.local/bin", .remove, !onPATH, nil)
        case .installedByHomebrew: ("Installed by Homebrew", nil, false, nil)
        case .conflict: (nil, nil, false, "Another command named pacemark is already in ~/.local/bin.")
        }
        (self.status, action, missingPATH, error) = presentation
    }
}

private extension AgentAppID {
    var settingsName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex CLI"
        case .grokBuild: "Grok Build"
        case .antigravity: "Antigravity"
        case .geminiCLI: "Gemini CLI"
        case .copilotCLI: "Copilot CLI"
        }
    }

    var settingsProvider: ProviderID? {
        switch self {
        case .claudeCode: .claude
        case .codex: .codex
        case .grokBuild: .grok
        case .antigravity: .antigravity
        case .geminiCLI: nil
        case .copilotCLI: .copilot
        }
    }
}
