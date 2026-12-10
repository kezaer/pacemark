import AppKit
import Foundation
import Network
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
        #expect(AppComposition.usesIsolatedServices(arguments: arguments, environment: [:]))
    }

    @Test func dumpFailuresIsAnInertIsolatedLaunch() {
        let arguments = ["Pacemark", "--dump-failures"]
        #expect(AppComposition.usesIsolatedServices(arguments: arguments, environment: [:]))
    }

    @Test func theAppFactoryPersistsTheCoachLedger() {
        let defaults = DemoMemoryDefaults()
        let coordinator = AppComposition.makeNotificationCoordinator(poster: InertNotificationPoster(), defaults: defaults)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        coordinator.paceCoach.ledger.noteAccepted(.warning, at: now, calendar: calendar)
        #expect(defaults.data(forKey: DefaultsPaceCoachLedgerStorage.key) != nil)
        let reopened = AppComposition.makeNotificationCoordinator(poster: InertNotificationPoster(), defaults: defaults)
        #expect(reopened.paceCoach.ledger.acceptedToday(.warning, now: now, calendar: calendar) == 1)
    }

    @Test func dumpFailuresReadsOnlyTheRecordAndSkipsDemoAndTestLaunches() throws {
        let defaults = DemoMemoryDefaults()
        let data = Data(#"[{"timestamp":42,"provider":"claude","account":"extra","stage":{"capture":{}}}]"#.utf8)
        defaults.set(data, forKey: "probeFailures.v1")
        let arguments = ["Pacemark", "--dump-failures"]

        #expect(Entry.failureDiagnosticLines(arguments: arguments, environment: [:], defaults: defaults) == [
            "timestamp=2001-01-01T00:00:42Z provider=claude account=extra stage=capture",
        ])
        #expect(Entry.failureDiagnosticLines(arguments: arguments + ["--demo"], environment: [:], defaults: defaults).isEmpty)
        #expect(Entry.failureDiagnosticLines(arguments: arguments, environment: hosted, defaults: defaults).isEmpty)
        #expect(defaults.data(forKey: "probeFailures.v1") == data)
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
        let clockCenter = NotificationCenter()
        let observer = SystemWakeObserver(center: center, clockCenter: clockCenter)
        var events: [String] = []
        observer.start(willSleep: { events.append("sleep") }, didWake: { events.append("wake") },
                       clockDidChange: { events.append("clock") })
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        clockCenter.post(name: .NSSystemClockDidChange, object: nil)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(events == ["sleep", "clock", "wake"])
        observer.stop()
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        clockCenter.post(name: .NSSystemClockDidChange, object: nil)
        #expect(events == ["sleep", "clock", "wake"])
    }

    @Test func networkMonitorRefreshesOnlyAfterAnOfflineToOnlineTransition() async {
        let center = NotificationCenter()
        let observer = SystemWakeObserver(center: center)
        let provider = DemoUsageProvider(id: .claude, displayName: "Claude", snapshot: DemoFixture.claudeSnapshot)
        let store = UsageStore(providers: [provider], preferences: Preferences(defaults: DemoMemoryDefaults()))
        defer { observer.stop() }

        func simulate(_ statuses: [NWPath.Status]) async {
            let observation = observer.attach(to: store) {
                AsyncStream { continuation in
                    for status in statuses { continuation.yield(status) }
                    continuation.finish()
                }
            }
            await observation.value
            await store.waitForAccountProbesToFinish()
        }

        await simulate([.satisfied, .satisfied, .unsatisfied])
        #expect(store.snapshot(for: provider.accountKey).freshness == .pending)

        await simulate([.unsatisfied, .satisfied])
        #expect(store.snapshot(for: provider.accountKey).freshness == .live)
    }
}
