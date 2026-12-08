public struct DemoAgentAccess {
    public enum Pose: String, CaseIterable, Sendable {
        case off
        case onMixed = "on-mixed"
        case onConflict = "on-conflict"
        case onChecking = "on-checking"
        case onRemoveFailed = "on-remove-failed"
        case onAntigravityManualSetup = "on-antigravity-manual-setup"
        case onEmpty = "on-empty"
        case onPortFailed = "on-port-failed"
        case commandInstalled = "command-installed"
        case commandHomebrew = "command-homebrew"
        case commandConflict = "command-conflict"
        case commandNotOnPath = "command-not-on-path"

        public init(arguments: [String]) {
            guard let flag = arguments.firstIndex(of: "--demo-agents"),
                  let token = arguments.dropFirst(flag + 1).first,
                  let pose = Self(rawValue: token) else {
                self = .off
                return
            }
            self = pose
        }
    }

    let pose: Pose

    func serverState(isEnabled: Bool) -> AgentAccessController.ServerState {
        guard isEnabled else { return .off }
        let port = AgentAccessController.defaultPort
        return pose == .onPortFailed ? .failed(.portInUse(port)) : .running(port: port)
    }

    var apps: [AgentAccessController.AppRow] {
        switch pose {
        case .onEmpty:
            []
        case .onConflict:
            [.init(id: .claudeCode, status: .conflict), .init(id: .codex, status: .failed(message: ""))]
        case .onChecking:
            [.init(id: .claudeCode, status: nil), .init(id: .codex, status: nil)]
        case .onRemoveFailed:
            [.init(id: .codex, status: .failed(message: ""), failedAction: .remove)]
        case .onAntigravityManualSetup:
            [.init(id: .antigravity, status: .antigravityManualSetup)]
        default:
            [
                .init(id: .claudeCode, status: .connected(connected: 1, total: 1)),
                .init(id: .codex, status: .connected(connected: 2, total: 3)),
                .init(id: .grokBuild, status: .notConnected),
                .init(id: .antigravity, status: .needsUpdate),
            ]
        }
    }

    private static let commandPath = "/Users/demo/.local/bin/pacemark"

    var commandStatus: PacemarkCommandStatus {
        switch pose {
        case .commandInstalled: .installed(path: Self.commandPath, onPATH: true)
        case .commandHomebrew: .installedByHomebrew
        case .commandConflict: .conflict
        case .commandNotOnPath: .installed(path: Self.commandPath, onPATH: false)
        default: .notInstalled
        }
    }

    static func registrationResult(for status: AgentAppStatus, activity: AgentAccessController.AppActivity) -> AgentAppStatus {
        switch (activity, status) {
        case (_, .conflict), (_, .failed), (_, .antigravityManualSetup), (.idle, _): status
        case (.removing, _): .notConnected
        case (.connecting, .connected(_, let total)): .connected(connected: total, total: total)
        case (.connecting, _): .connected(connected: 1, total: 1)
        }
    }

    static func commandResult(status: PacemarkCommandStatus?, install: Bool) -> PacemarkCommandStatus? {
        switch (install, status) {
        case (true, .notInstalled): .installed(path: commandPath, onPATH: true)
        case (false, .installed): .notInstalled
        default: status
        }
    }
}
