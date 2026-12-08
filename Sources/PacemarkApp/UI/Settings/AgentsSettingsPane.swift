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
    private static let commandName = Text("pacemark").font(PDS.Typography.code)
    private static let commandPath = Text("~/.local/bin").font(PDS.Typography.code)
    private static let registrationHelp = Text(
        "Connect adds a server named \(commandName) to every account Pacemark tracks for that app. Remove deletes only that entry."
    )
    private static let commandHelp = Text(
        "Run \(Text("pacemark pace --json").font(PDS.Typography.code)) to print the same data."
    )

    var body: some View {
        let _ = BenchCounters.hit("AgentsSettingsPane")
        SettingsPaneScaffold(SettingsPane.agents.label) {
            accessTile
            if controller.isEnabled {
                appsTile
                    .transition(.settingsReveal(reduceMotion: reduceMotion))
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
                        CopyFeedbackButton(copy: { OtherAgentAppsSheet.copy(url.absoluteString) },
                                           label: "Copy address", horizontalPadding: .zero, verticalPadding: .zero)
                            .pdsOpticalBox()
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
            if !controller.apps.isEmpty || controller.serverURL == nil {
                VStack(alignment: .leading, spacing: PDS.Space.xs) {
                    if !controller.apps.isEmpty {
                        SettingsLedgerHelp(Self.registrationHelp)
                    }
                    if controller.serverURL == nil {
                        SettingsLedgerHelp("Connect is unavailable until the local server starts.")
                    }
                }
                .padding(.vertical, PDS.Metrics.dividerSlot)
            }
            if controller.apps.isEmpty && !controller.isLoadingApps {
                PDSEmptyState("No supported agent apps were found on this Mac.")
            } else {
                if controller.isLoadingApps && controller.apps.isEmpty {
                    SettingsLedgerHelp("Looking for agent apps…")
                }
                ForEach(controller.apps) { app in
                    appRow(app)
                }
            }
            PDSRow {
                VStack(alignment: .leading, spacing: PDS.Space.xs) {
                    PDSRowTitle("Other agent apps")
                    SettingsLedgerHelp("Add Pacemark by hand to any app that supports MCP.")
                }
                .padding(.vertical, PDS.Metrics.dividerSlot)
            } trailing: {
                otherAppsButton.pdsOpticalBox()
            }
        }
    }

    private var otherAppsButton: some View {
        Button("Show Setup…") { showsOtherApps = true }
            .buttonStyle(SetupChipButtonStyle(size: .small))
            .disabled(controller.serverURL == nil)
            .accessibilityIdentifier("agents.otherApps")
    }

    private func appRow(_ app: AgentAccessController.AppRow) -> some View {
        let row = AgentAppRowPresentation(status: app.status, activity: app.activity, error: app.errorMessage)
        return PDSRow {
            VStack(alignment: .leading, spacing: PDS.Space.xs) {
                HStack(spacing: PDS.Space.xs) {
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
                            .accessibilityIdentifier("agents.app.\(app.id.rawValue).status")
                    }
                    switch row.error {
                    case .conflict:
                        PDSStatusLine(Text("Another server named \(Self.commandName) is set up in this app. Remove it there first."))
                    case .message(let message):
                        PDSStatusLine(message)
                            .accessibilityIdentifier("agents.app.\(app.id.rawValue).\(row.status == nil ? "status" : "feedback")")
                    case nil:
                        EmptyView()
                    }
                }
                .padding(.leading, PDS.Metrics.providerMark + PDS.Space.xs)
            }
            // Keep the name and status clear of the dividers after rounding at 1×.
            .padding(.vertical, PDS.Metrics.dividerSlot)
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
                .disabled(action == .connect && controller.serverURL == nil)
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
                    PDSRowTitle("Command-line tool")
                    SettingsLedgerHelp(Self.commandHelp)
                }
            } trailing: {
                HStack(spacing: PDS.Space.s) {
                    if let status = row.status {
                        let label = row.action == .remove ? Text("Installed in \(Self.commandPath)") : Text(status)
                        label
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
                let executable = Text("~/.local/bin/pacemark").font(PDS.Typography.code)
                PDSStatusLine(Text("\(Self.commandPath) isn’t on your PATH. Add it to your PATH, or run \(executable)."))
            }
            if let error = controller.commandError {
                PDSStatusLine(error)
            } else if row.isConflict {
                PDSStatusLine(Text("Another command named \(Self.commandName) is already in \(Self.commandPath)."))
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
    enum Issue: Equatable { case conflict, message(String) }

    let status: String?
    let action: Action?
    let error: Issue?

    init(status: AgentAppStatus, activity: AgentAccessController.AppActivity, error: String?) {
        switch activity {
        case .connecting:
            (self.status, action, self.error) = ("Connecting…", nil, nil)
        case .removing:
            (self.status, action, self.error) = ("Removing…", nil, nil)
        case .idle:
            let feedback = error.map(Issue.message)
            let presentation: (String?, Action?, Issue?) = switch status {
            case .connected(let connected, let total) where connected < total:
                ("Connected to \(connected) of \(total) accounts", .connect, feedback)
            case .connected(let connected, _) where connected > 1:
                ("Connected to \(connected) accounts", .remove, feedback)
            case .connected:
                ("Connected", .remove, feedback)
            case .notConnected:
                ("Not connected", .connect, feedback)
            case .needsUpdate:
                (nil, .connect, feedback ?? .message("Address changed or entry disabled. Connect again to update it."))
            case .conflict:
                (nil, nil, .conflict)
            case .failed(let message):
                (nil, .connect, feedback ?? .message(message))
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
    let isConflict: Bool

    init(status: PacemarkCommandStatus?) {
        let presentation: (String?, Action?, Bool, Bool) = switch status {
        case nil: ("Checking…", nil, false, false)
        case .notInstalled: (nil, .install, false, false)
        case .installed(_, let onPATH): ("Installed in ~/.local/bin", .remove, !onPATH, false)
        case .installedByHomebrew: ("Installed by Homebrew", nil, false, false)
        case .conflict: (nil, nil, false, true)
        }
        (self.status, action, missingPATH, isConflict) = presentation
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
