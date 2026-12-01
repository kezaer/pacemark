import Foundation
import PacemarkCore
import Testing
@testable import Pacemark

@MainActor
@Suite(.sharedAppState)
struct WarmUpCompositionTests {
    @Test func onlyARealLaunchUsesTheWarmUpSender() {
        for arguments in [
            ["Pacemark", "--demo"],
            ["Pacemark", "--demo", "multi-20"],
            ["Pacemark", "--render-popover", "/tmp/out", "--warm-up-only"],
            ["Pacemark", "--render-loading-preview", "/tmp/out"],
            ["Pacemark", "--bench-ui", "popover"],
        ] {
            #expect(AppComposition.usesInertWarmUp(arguments: arguments, environment: [:]), "\(arguments)")
        }
        #expect(AppComposition.usesInertWarmUp(
            arguments: ["Pacemark"],
            environment: ["XCTestConfigurationFilePath": "/tmp/probe.xctestconfiguration"]
        ))
        #expect(!AppComposition.usesInertWarmUp(arguments: ["Pacemark"], environment: [:]))
    }

    @Test func testHostUsesInertWarmUp() {
        #expect(AppComposition.usesInertWarmUp())
    }

    @Test func activeHoursControlsKeepEditsWhenHidden() {
        let warmUp = WarmUpAutomation()
        #expect(warmUp.settings.activeHours == .anyTime)
        warmUp.setEnabled(true)
        #expect(warmUp.settings.activeHours == .anyTime)

        warmUp.setUsesScheduledHours(true)
        #expect(warmUp.settings.activeHours == .standard)
        let edited = WarmUpSettings.ActiveHours.interval(startMinute: 1325, endMinute: 455)
        warmUp.setActiveHours(edited)
        warmUp.setEnabled(false)
        warmUp.setEnabled(true)
        #expect(warmUp.settings.activeHours == edited)

        warmUp.setUsesScheduledHours(false)
        #expect(warmUp.settings.activeHours == .anyTime)
        warmUp.setUsesScheduledHours(true)
        #expect(warmUp.settings.activeHours == edited)
    }

    @Test(arguments: [Calendar.Identifier.buddhist, .hebrew], ["Asia/Bangkok", "America/New_York"])
    func pickerRoundTripsLocalMinutes(calendarIdentifier: Calendar.Identifier, zoneIdentifier: String) throws {
        let timeZone = try #require(TimeZone(identifier: zoneIdentifier))
        let clock = WarmUpPickerTime(timeZone: timeZone)
        var displayCalendar = Calendar(identifier: calendarIdentifier)
        displayCalendar.timeZone = timeZone

        for minute in [3 * 60 + 17, 7 * 60 + 45, 23 * 60 + 58] {
            let date = clock.date(for: minute)
            let shown = displayCalendar.dateComponents([.hour, .minute, .second], from: date)
            #expect(shown.hour == minute / 60)
            #expect(shown.minute == minute % 60)
            #expect(shown.second == 0)
            #expect(clock.minute(of: date) == minute)

            let edited = try #require(displayCalendar.date(byAdding: .minute, value: 1, to: date))
            #expect(clock.minute(of: edited) == minute + 1)
        }
    }

    @Test func redemptionTransportIsOnlyComposedForTheReleaseApp() {
        let app = AppBundleDescriptor(identifier: "com.kezaer.pacemark", url: URL(fileURLWithPath: "/fixture/Pacemark.app"))
        let cli = AppBundleDescriptor(identifier: "com.kezaer.pacemark", url: URL(fileURLWithPath: "/fixture/Pacemark"))
        let qa = AppBundleDescriptor(identifier: "org.pacemark.qa.fixture", url: app.url)
        let launches: [(Bool, [String], [String: String], AppBundleDescriptor, Bool)] = [
            (true, [], [:], app, true),
            (false, ["--demo", "banked-resets"], [:], app, true),
            (false, ["--qa-display"], [:], app, true),
            (false, ["--render-popover", "/fixture"], [:], app, true),
            (false, [], ["XCTestConfigurationFilePath": "/fixture/Pacemark.xctestconfiguration"], app, true),
            (false, [], [:], cli, true),
            (false, [], [:], qa, true),
            (false, [], [:], app, false),
        ]
        var calls = 0
        let live = { calls += 1; return ExpiringResetAutomation() }
        for (capture, arguments, environment, bundle, release) in launches {
            _ = AppComposition.makeExpiringResetAutomation(
                capturingDemo: capture, arguments: ["Pacemark"] + arguments, environment: environment,
                bundle: bundle, allowsLive: release, live: live
            )
        }
        #expect(calls == 0)
        _ = AppComposition.makeExpiringResetAutomation(
            capturingDemo: false, arguments: ["Pacemark"], environment: [:], bundle: app, allowsLive: true, live: live
        )
        #expect(calls == 1)
    }

    @Test func manualResetConsumerIsOnlyComposedForTheBundledLiveApp() {
        let url = URL(fileURLWithPath: "/fixture/Pacemark.app")
        let app = AppBundleDescriptor(identifier: "com.kezaer.pacemark", url: url)
        let qa = AppBundleDescriptor(identifier: "org.pacemark.qa.fixture", url: url)
        let cli = AppBundleDescriptor(identifier: app.identifier, url: url.deletingPathExtension())
        let isolated: [(Bool, [String], [String: String], AppBundleDescriptor)] = [
            (true, [], [:], app),
            (false, ["--demo", "banked-resets"], [:], app),
            (false, ["--qa-display", "42"], [:], app),
            (false, ["--render-popover", "/fixture"], [:], app),
            (false, [], ["XCTestConfigurationFilePath": "/fixture/Pacemark.xctestconfiguration"], app),
            (false, [], [:], qa),
            (false, [], [:], cli),
        ]
        for (capturingDemo, arguments, environment, bundle) in isolated {
            let consumer = AppComposition.makeManualResetConsumer(
                capturingDemo: capturingDemo, arguments: ["Pacemark"] + arguments, environment: environment, bundle: bundle
            )
            #expect(consumer == nil)
        }
        #expect(AppComposition.makeManualResetConsumer(
            capturingDemo: false, arguments: ["Pacemark"], environment: [:], bundle: app
        ) != nil)
    }
}
