import PacemarkCore
import Testing
@testable import Pacemark

struct AgentsSettingsPaneTests {
    @Test(arguments: [
        (AgentAppStatus.notConnected, "Not connected", AgentAppRowPresentation.Action.connect),
        (.connected(connected: 1, total: 1), "Connected", .remove),
        (.connected(connected: 3, total: 3), "Connected to 3 accounts", .remove),
        (.connected(connected: 2, total: 3), "Connected to 2 of 3 accounts", .connect),
    ])
    func mapsConnectionStatusToRow(status: AgentAppStatus, label: String, action: AgentAppRowPresentation.Action) {
        let row = AgentAppRowPresentation(status: status, activity: .idle, error: nil)
        #expect(row.status == label)
        #expect(row.action == action)
        #expect(row.error == nil)
    }

    @Test(arguments: [
        (true, "Pacemark’s entry is out of date. Connect again to update it."),
        (false, "Pacemark’s entry is out of date."),
    ])
    func outdatedRegistrationOnlyPromptsReconnectIfItCanConnect(canConnect: Bool, message: String) {
        let row = AgentAppRowPresentation(status: .needsUpdate, activity: .idle, error: nil, canConnect: canConnect)
        #expect(row.action == .connect)
        #expect(row.status == nil)
        #expect(row.error == .message(message))
    }

    @Test func replacesTheActionWhileAnOperationIsInProgress() {
        let connecting = AgentAppRowPresentation(status: .notConnected, activity: .connecting, error: "Old error.")
        let removing = AgentAppRowPresentation(status: .connected(connected: 1, total: 1), activity: .removing, error: nil)
        #expect(connecting.status == "Connecting…")
        #expect(connecting.action == nil && connecting.error == nil)
        #expect(removing.status == "Removing…")
        #expect(removing.action == nil)
    }

    @Test func anUncheckedAppHasNoAction() {
        let row = AgentAppRowPresentation(status: nil, activity: .idle, error: nil)
        #expect(row.status == "Checking…")
        #expect(row.action == nil && row.error == nil)
    }

    @Test func separateT3ProfileShowsManualSetupWithoutAConnectAction() {
        let row = AgentAppRowPresentation(status: .antigravityManualSetup, activity: .idle, error: nil)
        #expect(row.status == "Connect Pacemark in T3’s MCP settings.")
        #expect(row.action == nil && row.error == nil)
    }

    @Test(arguments: [AgentAppStatus.failed(message: "Private diagnostic"), .connected(connected: 1, total: 2)])
    func failedRemovalOffersRemoveEvenAfterAPartialRecheck(status: AgentAppStatus) {
        let message = "Couldn’t remove Pacemark. Codex CLI reported an error."
        let row = AgentAppRowPresentation(status: status, activity: .idle, error: message,
                                          failedAction: .remove, canConnect: false)
        #expect(row.action == .remove)
        #expect(row.error == .message(message))
    }

    @Test func conflictHasNoActionAndAFailedConnectionCanBeRetried() {
        let conflict = AgentAppRowPresentation(status: .conflict, activity: .idle, error: nil)
        let failed = AgentAppRowPresentation(status: .failed(message: "Couldn’t connect."), activity: .idle,
                                             error: nil, failedAction: .connect)
        #expect(conflict.action == nil)
        #expect(conflict.error == .conflict)
        #expect(failed.action == .connect)
        #expect(failed.error == .message("Couldn’t connect."))
    }

    @Test func keepsTheKnownStatusAndActionAfterAnOperationFails() {
        let message = "Couldn’t connect. Codex CLI reported an error."
        let row = AgentAppRowPresentation(status: .notConnected, activity: .idle, error: message)
        #expect(row.action == .connect)
        #expect(row.status == "Not connected")
        #expect(row.error == .message(message))
    }

    @Test func commandActionsRespectOwnershipAndPATH() {
        #expect(AgentCommandRowPresentation(status: nil).action == nil)
        #expect(AgentCommandRowPresentation(status: .notInstalled).action == .install)
        #expect(AgentCommandRowPresentation(status: .notInstalled).status == "Not installed")
        let installed = AgentCommandRowPresentation(status: .installed(path: "/demo/.local/bin/pacemark", onPATH: false))
        #expect(installed.status == "Installed in ~/.local/bin")
        #expect(installed.action == .remove)
        #expect(installed.missingPATH)
        let homebrew = AgentCommandRowPresentation(status: .installedByHomebrew)
        #expect(homebrew.status == "Installed by Homebrew")
        #expect(homebrew.action == nil)
        let conflict = AgentCommandRowPresentation(status: .conflict)
        #expect(conflict.isConflict)
        #expect(conflict.action == nil)
    }
}
