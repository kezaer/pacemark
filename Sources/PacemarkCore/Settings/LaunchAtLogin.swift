import Foundation
import ServiceManagement

/// What the login-item registry says about Pacemark, mirrored from `SMAppService.Status` so
/// fakes can pose every case without the real registry.
public enum LaunchAtLoginStatus: Sendable, Equatable {
    case enabled
    /// Registered, but the user has turned Pacemark off in System Settings › General ›
    /// Login Items, so it will not launch until they allow it there.
    case requiresApproval
    case notRegistered
    case notFound
}

/// Launch-at-login control (U8, R15). Behind a protocol so Settings can be tested
/// without touching the real login-item registry.
public protocol LaunchAtLoginControlling: Sendable {
    var status: LaunchAtLoginStatus { get }
    func setEnabled(_ enabled: Bool) throws
}

extension LaunchAtLoginControlling {
    public var isEnabled: Bool { status == .enabled }
}

/// Production wrapper over `SMAppService.mainApp` (macOS 13+ API; replaces the
/// deprecated `SMLoginItemSetEnabled`). Registration requires the app to run from a
/// proper bundle — finalized in the Xcode app target (U1).
public struct LaunchAtLogin: LaunchAtLoginControlling {
    public init() {}

    public var status: LaunchAtLoginStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered: .notRegistered
        case .notFound: .notFound
        @unknown default: .notRegistered
        }
    }

    public func setEnabled(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        if enabled {
            if service.status != .enabled && service.status != .requiresApproval {
                try service.register()
            }
        } else if service.status != .notRegistered {
            try service.unregister()
        }
    }
}

/// B4: what Settings › General's "Launch at login" switch shows. The switch always ends on
/// what the registry actually holds, never on what the user asked for, so a registration
/// that failed or waits on the user's approval snaps back instead of reading on until the
/// next open.
public struct LaunchAtLoginSwitchState: Sendable, Equatable {
    public enum Notice: Sendable, Equatable {
        /// Registered, but off in System Settings › General › Login Items.
        case needsApproval
        /// Registration threw. `suggestsMovingToApplications` only when the running copy is
        /// translocated (Gatekeeper's read-only copy of a quarantined download), the one
        /// failure the bundle path proves that moving the app fixes.
        case failed(suggestsMovingToApplications: Bool)
        case failedToTurnOff
    }

    public var isOn: Bool
    public var notice: Notice?

    public init(isOn: Bool, notice: Notice? = nil) {
        self.isOn = isOn
        self.notice = notice
    }

    /// The state for a registry status, as Settings shows it on open.
    public init(status: LaunchAtLoginStatus) {
        self.init(isOn: status == .enabled, notice: status == .requiresApproval ? .needsApproval : nil)
    }

    public mutating func reconcile(status: LaunchAtLoginStatus) {
        let registry = Self(status: status)
        if isOn != registry.isOn || notice == .needsApproval || registry.notice == .needsApproval {
            self = registry
        }
    }

    /// Applies the switch moving to `requested`. Returns whether the registry was asked to
    /// change, for tests.
    ///
    /// A request that matches the registry leaves it alone, including a registration
    /// awaiting approval when the displayed switch is off.
    @discardableResult
    public mutating func apply(requested: Bool,
                               control: any LaunchAtLoginControlling,
                               bundleURL: URL) -> Bool {
        reconcile(status: control.status)
        guard requested != isOn else {
            return false
        }
        var threw = false
        do {
            try control.setEnabled(requested)
        } catch {
            threw = true
        }
        let status = control.status
        isOn = status == .enabled
        if status == .requiresApproval {
            // `register()` can throw while leaving the item waiting on approval; the
            // approval line is the accurate one then.
            notice = .needsApproval
        } else if threw || isOn != requested {
            notice = requested
                ? .failed(suggestsMovingToApplications: Self.isTranslocated(bundleURL))
                : .failedToTurnOff
        } else {
            notice = nil
        }
        return true
    }

    /// Gatekeeper runs a quarantined app that was never moved from a randomized, read-only
    /// path under `/AppTranslocation/`; moving it to Applications in Finder ends that.
    public static func isTranslocated(_ bundleURL: URL) -> Bool {
        bundleURL.path.contains("/AppTranslocation/")
    }
}
