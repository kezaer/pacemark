import Foundation
import Testing
@testable import PacemarkCore

/// B4: the "Launch at login" switch ends on what the login-item registry holds.
struct LaunchAtLoginSwitchStateTests {
    /// A fake registry: records every call, and moves to a scripted status when asked to
    /// register or unregister. Never touches `SMAppService`.
    final class FakeControl: LaunchAtLoginControlling, @unchecked Sendable {
        struct Failure: Error {}
        private let lock = NSLock()
        private var current: LaunchAtLoginStatus
        private let afterRegister: LaunchAtLoginStatus
        private let registerThrows: Bool
        private(set) var calls: [Bool] = []

        init(status: LaunchAtLoginStatus,
             afterRegister: LaunchAtLoginStatus = .enabled,
             registerThrows: Bool = false) {
            current = status
            self.afterRegister = afterRegister
            self.registerThrows = registerThrows
        }

        var status: LaunchAtLoginStatus { lock.withLock { current } }

        func setEnabled(_ enabled: Bool) throws {
            try lock.withLock {
                calls.append(enabled)
                if enabled {
                    current = afterRegister
                    if registerThrows { throw Failure() }
                } else {
                    current = .notRegistered
                }
            }
        }
    }

    static let installed = URL(fileURLWithPath: "/Applications/Pacemark.app")
    static let translocated = URL(fileURLWithPath:
        "/private/var/folders/ab/xyz/T/AppTranslocation/1234-ABCD/d/Pacemark.app")

    @Test func openReadsTheRegistry() {
        #expect(LaunchAtLoginSwitchState(status: .enabled) == .init(isOn: true))
        #expect(LaunchAtLoginSwitchState(status: .notRegistered) == .init(isOn: false))
        #expect(LaunchAtLoginSwitchState(status: .notFound) == .init(isOn: false))
        #expect(LaunchAtLoginSwitchState(status: .requiresApproval) == .init(isOn: false, notice: .needsApproval))
    }

    @Test func successfulRegistrationStaysOnWithNoNotice() {
        let control = FakeControl(status: .notRegistered)
        var state = LaunchAtLoginSwitchState(status: control.status)
        let asked1 = state.apply(requested: true, control: control, bundleURL: Self.installed)
        #expect(asked1)
        #expect(state == .init(isOn: true))
        #expect(control.calls == [true])
    }

    @Test func turningOffUnregisters() {
        let control = FakeControl(status: .enabled)
        var state = LaunchAtLoginSwitchState(status: control.status)
        let asked2 = state.apply(requested: false, control: control, bundleURL: Self.installed)
        #expect(asked2)
        #expect(state == .init(isOn: false))
        #expect(control.calls == [false])
    }

    @Test func aThrowingRegistrationSnapsBack() {
        let control = FakeControl(status: .notRegistered, afterRegister: .notRegistered, registerThrows: true)
        var state = LaunchAtLoginSwitchState(status: control.status)
        state.apply(requested: true, control: control, bundleURL: Self.installed)
        #expect(state == .init(isOn: false, notice: .failed(suggestsMovingToApplications: false)))
    }

    @Test func aTranslocatedCopyIsToldToMoveToApplications() {
        let control = FakeControl(status: .notRegistered, afterRegister: .notRegistered, registerThrows: true)
        var state = LaunchAtLoginSwitchState(status: control.status)
        state.apply(requested: true, control: control, bundleURL: Self.translocated)
        #expect(state == .init(isOn: false, notice: .failed(suggestsMovingToApplications: true)))
        #expect(LaunchAtLoginSwitchState.isTranslocated(Self.translocated))
        #expect(!LaunchAtLoginSwitchState.isTranslocated(Self.installed))
    }

    @Test func aRegistrationWaitingOnApprovalSnapsBackAndSaysWhere() {
        let control = FakeControl(status: .notRegistered, afterRegister: .requiresApproval)
        var state = LaunchAtLoginSwitchState(status: control.status)
        state.apply(requested: true, control: control, bundleURL: Self.installed)
        #expect(state == .init(isOn: false, notice: .needsApproval))
    }

    @Test func aThrowWhileWaitingOnApprovalShowsTheApprovalLine() {
        let control = FakeControl(status: .notRegistered, afterRegister: .requiresApproval, registerThrows: true)
        var state = LaunchAtLoginSwitchState(status: control.status)
        state.apply(requested: true, control: control, bundleURL: Self.translocated)
        #expect(state == .init(isOn: false, notice: .needsApproval))
    }

    /// The no-loop guard: writing the snapped-back value into the binding re-fires the
    /// change handler with it. That echo must not unregister the pending item or clear the
    /// line that explains it.
    @Test func theSnapBackEchoNeverUnregisters() {
        let control = FakeControl(status: .notRegistered, afterRegister: .requiresApproval)
        var state = LaunchAtLoginSwitchState(status: control.status)
        state.apply(requested: true, control: control, bundleURL: Self.installed)
        let asked3 = state.apply(requested: state.isOn, control: control, bundleURL: Self.installed)
        #expect(!asked3)
        #expect(control.calls == [true])
        #expect(control.status == .requiresApproval)
        #expect(state == .init(isOn: false, notice: .needsApproval))

        let failing = FakeControl(status: .notRegistered, afterRegister: .notRegistered, registerThrows: true)
        var failed = LaunchAtLoginSwitchState(status: failing.status)
        failed.apply(requested: true, control: failing, bundleURL: Self.installed)
        let asked4 = failed.apply(requested: failed.isOn, control: failing, bundleURL: Self.installed)
        #expect(!asked4)
        #expect(failing.calls == [true])
        #expect(failed.notice == .failed(suggestsMovingToApplications: false))
    }

    /// Settings opening on General writes the registry's value into the switch; when it is
    /// already on, that must not register again.
    @Test func readingAnEnabledItemOnOpenDoesNotReRegister() {
        let control = FakeControl(status: .enabled)
        var state = LaunchAtLoginSwitchState(isOn: false)
        let asked5 = state.apply(requested: true, control: control, bundleURL: Self.installed)
        #expect(!asked5)
        #expect(control.calls.isEmpty)
    }

    @Test func externalApprovalClearsTheNoticeEvenWhenTheRequestMatches() {
        let control = FakeControl(status: .enabled)
        var state = LaunchAtLoginSwitchState(status: .requiresApproval)
        let askedForApproval = state.apply(requested: true, control: control, bundleURL: Self.installed)
        #expect(!askedForApproval)
        #expect(state == .init(status: .enabled))
        #expect(control.calls.isEmpty)
    }
}
