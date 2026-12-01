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

    @Test func redemptionTransportIsOnlyComposedForTheReleaseApp() {
        let app = NotificationBundleDescriptor(identifier: "com.kezaer.pacemark", url: URL(fileURLWithPath: "/fixture/Pacemark.app"))
        let cli = NotificationBundleDescriptor(identifier: "com.kezaer.pacemark", url: URL(fileURLWithPath: "/fixture/Pacemark"))
        let qa = NotificationBundleDescriptor(identifier: "org.pacemark.qa.fixture", url: app.url)
        let launches: [(Bool, [String], [String: String], NotificationBundleDescriptor, Bool)] = [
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
}
