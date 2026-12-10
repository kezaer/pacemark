import AppKit
import SwiftUI
import Testing
import PacemarkCore
@testable import Pacemark

@MainActor
func demoGeometryStore(_ scenario: DemoFixture.MultiAccountScenario, defaults: DemoMemoryDefaults = DemoMemoryDefaults()) async -> UsageStore {
    // The 20-account render fixture has the same displayed rows without simulated CLI delays.
    let store = scenario == .envelope ? PopoverRenderHarness.multiStore(for: scenario)
        : AppComposition.demoMultiAccountStore(scenario: scenario, defaults: defaults)
    await store.refreshAll()
    return store
}

/// Hosted tests can order windows for layout without appearing on a user's display.
@MainActor
final class TestHostWindow: NSWindow {
    static var requestedScale: CGFloat? {
        ProcessInfo.processInfo.environment["PACEMARK_TEST_BACKING_SCALE"] == "1" ? 1 : nil
    }

    override var backingScaleFactor: CGFloat { Self.requestedScale ?? super.backingScaleFactor }

    init(size: NSSize, styleMask: NSWindow.StyleMask = [.borderless]) {
        let origin = NSPoint(x: -20_000, y: -20_000)
        super.init(contentRect: NSRect(origin: origin, size: size), styleMask: styleMask, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        collectionBehavior = [.transient, .ignoresCycle, .stationary]
        setFrameOrigin(origin)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func orderFront(_ sender: Any?) {
        checkPlacement()
        super.orderFront(sender)
    }

    override func orderFrontRegardless() {
        checkPlacement()
        super.orderFrontRegardless()
    }

    private func checkPlacement() {
        precondition(NSScreen.screens.allSatisfy { !$0.frame.intersects(frame) },
                     "Hosted test window intersects an active display")
    }
}

extension View {
    @MainActor
    func testHostDisplayScale() -> some View {
        transformEnvironment(\.displayScale) { scale in
            if let requested = TestHostWindow.requestedScale { scale = requested }
        }
    }
}

/// Hosted tests share NSApplication, demo defaults and SetupSessions across suites.
/// `.serialized` only orders a suite's children; this scope also excludes other suites
/// while an asynchronous test yields the main actor.
struct SharedAppState: TestTrait, SuiteTrait, TestScoping {
    private static let gate = AppStateTestGate()

    var isRecursive: Bool { true }

    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        !test.isSuite && testCase != nil ? self : nil
    }

    func provideScope(for test: Test, testCase: Test.Case?,
                      performing function: @Sendable () async throws -> Void) async throws {
        await Self.gate.acquire()
        do {
            try await function()
            await Self.gate.release()
        } catch {
            await Self.gate.release()
            throw error
        }
    }
}

extension Trait where Self == SharedAppState {
    static var sharedAppState: Self { Self() }
}

private actor AppStateTestGate {
    private var held = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !held {
            held = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty {
            held = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

private actor AppStateScopeProbe {
    static let shared = AppStateScopeProbe()
    private var active = 0

    func verifyExclusiveAccess() async throws {
        active += 1
        defer { active -= 1 }
        try await Task.sleep(for: .milliseconds(1))
        #expect(active == 1, "Shared app state must remain exclusive across suites and test cases")
    }
}

@Suite(.sharedAppState)
struct SharedAppStateFirstSuiteTests {
    @MainActor @Test func ordinaryTestExcludesPeerSuite() async throws {
        try await AppStateScopeProbe.shared.verifyExclusiveAccess()
    }

    @Test(arguments: 0..<8) func excludesPeerSuiteAndCases(_ caseID: Int) async throws {
        try await AppStateScopeProbe.shared.verifyExclusiveAccess()
    }
}

@Suite(.sharedAppState)
struct SharedAppStateSecondSuiteTests {
    @MainActor @Test func ordinaryTestExcludesPeerSuite() async throws {
        try await AppStateScopeProbe.shared.verifyExclusiveAccess()
    }

    @Test(arguments: 0..<8) func excludesPeerSuiteAndCases(_ caseID: Int) async throws {
        try await AppStateScopeProbe.shared.verifyExclusiveAccess()
    }
}
