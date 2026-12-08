public enum DemoAgentAccess {
    public enum Pose: String, CaseIterable, Sendable {
        case off
        case onMixed = "on-mixed"
        case onConflict = "on-conflict"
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
}
