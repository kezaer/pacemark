import AppKit
import Foundation
import PacemarkCore
import Testing
@testable import Pacemark

/// P3/P4 R13.1 and R9: the usage history and `--replay-pace` in the composition root.
@MainActor
@Suite(.sharedAppState)
struct UsageHistoryCompositionTests {
    let hosted = ["XCTestConfigurationFilePath": "/tmp/probe.xctestconfiguration"]

    /// R9: the new command-line mode is registered with both guards.
    @Test func replayPaceIsAnInertIsolatedLaunch() {
        let arguments = ["Pacemark", PaceReplayCommand.flag, "boundary-hover"]
        let bundle = NotificationBundleDescriptor(identifier: "com.kezaer.pacemark", url: URL(fileURLWithPath: "/Applications/Pacemark.app"))
        #expect(AppComposition.usesIsolatedServices(arguments: arguments, environment: [:]))
        #expect(AppComposition.usesInertNotificationClient(arguments: arguments, environment: [:], bundle: bundle))
        #expect(AppComposition.makeNotificationClient(arguments: arguments, environment: [:], bundle: bundle) is InertNotificationClient)
    }

    @Test func onlyARealLaunchKeepsAUsageHistory() {
        let memory = InMemoryUsageHistoryPersistence()
        for arguments in [
            ["Pacemark", "--demo"],
            ["Pacemark", "--demo", "multi-20"],
            ["Pacemark", "--render-popover", "/tmp/out"],
            ["Pacemark", "--render-loading-preview", "/tmp/out"],
            ["Pacemark", "--bench-ui", "popover"],
            ["Pacemark", PaceReplayCommand.flag, "idle-account"],
        ] {
            #expect(AppComposition.makeUsageHistoryStore(arguments: arguments, environment: [:], persistence: { memory }) == nil,
                    "\(arguments)")
        }
        #expect(AppComposition.makeUsageHistoryStore(arguments: ["Pacemark"], environment: hosted, persistence: { memory }) == nil)
        // This process is the XCTest host.
        #expect(AppComposition.makeUsageHistoryStore(persistence: { memory }) == nil)
        #expect(AppComposition.makeUsageHistoryStore(arguments: ["Pacemark"], environment: [:], persistence: { memory }) != nil)
        #expect(memory.writeCount == 0)
    }

    @Test func theHistoryFileLivesInPacemarksApplicationSupportFolder() throws {
        let persistence = try #require(FileUsageHistoryPersistence.standard())
        #expect(persistence.url.lastPathComponent == "usage-history.v1.bin")
        #expect(persistence.url.deletingLastPathComponent().lastPathComponent == "Pacemark")
        #expect(persistence.url.path.contains("/Library/Application Support/"))
    }

    /// The SystemWake seam forwards NSWorkspace's sleep and wake to the store's handlers.
    @Test func theWakeObserverForwardsSleepAndWake() async {
        let center = NotificationCenter()
        let observer = SystemWakeObserver(center: center)
        var events: [String] = []
        observer.start(willSleep: { events.append("sleep") }, didWake: { events.append("wake") })
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(events == ["sleep", "wake"])
        observer.stop()
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(events == ["sleep", "wake"])
    }

    @Test func aStoreWithoutHistoryIsNotAttached() {
        let center = NotificationCenter()
        let observer = SystemWakeObserver(center: center)
        let store = UsageStore(providers: [], preferences: Preferences(defaults: DemoMemoryDefaults()))
        observer.attach(to: store)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(!store.keepsUsageHistory)
    }
}
