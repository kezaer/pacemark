import Foundation
import Observation

@MainActor @Observable public final class AgentAccessController {
    public enum ServerState: Equatable, Sendable {
        case off, starting, running(port: UInt16), failed(AgentAccessFailure)
    }

    public enum AgentAccessFailure: Equatable, Sendable {
        case portInUse(UInt16), other
    }

    public enum AppActivity: Equatable, Sendable {
        case idle, connecting, removing
    }

    public struct AppRow: Identifiable, Equatable, Sendable {
        public let id: AgentAppID
        public var status: AgentAppStatus
        public var activity: AppActivity
        public var errorMessage: String?
    }

    public private(set) var isEnabled = false
    public private(set) var serverState: ServerState = .off
    public var serverURL: URL? { nil }
    public private(set) var apps: [AppRow] = []
    public private(set) var isLoadingApps = false
    public private(set) var commandStatus: PacemarkCommandStatus?
    public private(set) var commandError: String?

    public init() {}

    public func setEnabled(_ on: Bool) {}
    public func refreshApps() async {}
    public func connect(_ app: AgentAppID) async {}
    public func remove(_ app: AgentAppID) async {}
    public func refreshCommandStatus() async {}
    public func installCommand() async {}
    public func removeCommand() async {}
}
