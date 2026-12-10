import Foundation
import Testing
import PacemarkCore
@testable import Pacemark

/// Antigravity registration: one single-account provider on its own CLI lane, one shared read
/// path, the launches that never start `agy`, and the Terminal sign-in handoff's script.
@MainActor
@Suite(.sharedAppState)
struct AntigravityCompositionTests {
    private let realLaunch: [String: String] = [:]

    @Test func theRegistryListsAntigravityDirectlyAboveCopilotWithCapacityOne() throws {
        let registry = AppComposition.subscriptionProviderRegistry
        let ids = registry.map(\.id)
        let index = try #require(ids.firstIndex(of: .antigravity))
        #expect(ids[index + 1] == .copilot)
        #expect(ids == [.claude, .codex, .grok, .cursor, .antigravity, .copilot, .opencode])
        let antigravity = try #require(registry.first { $0.id == .antigravity })
        #expect(antigravity.accountCapacity == 1)
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("pacemark-antigravity-\(UUID().uuidString)/ClaudeProbe", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workspace.deletingLastPathComponent()) }
        let provider = AppComposition.provider(
            for: .builtIn(for: .antigravity), builtInClaudeWorkspace: workspace
        )
        #expect(provider is AntigravityProvider)
        #expect(provider.accountCapacity == antigravity.accountCapacity)
        #expect(provider.pollingLane == .serial("antigravity-cli"))
        #expect(provider.accountKey == AccountKey(providerID: .antigravity, accountID: .primary))
    }

    @Test func anExtraAccountNeverReadsTheDefaultLogin() {
        let extra = ProviderAccount(id: AccountID("work"), providerID: .antigravity, label: "Work")
        let provider = AppComposition.provider(for: extra)
        #expect(!(provider is AntigravityProvider))
    }

    @Test func demosHarnessesAndTheTestHostNeverStartAgy() {
        for arguments in [
            ["Pacemark", "--demo"],
            ["Pacemark", "--demo", "six-providers"],
            ["Pacemark", "--render-popover", "/tmp/out"],
            ["Pacemark", "--render-loading-preview", "/tmp/out"],
            ["Pacemark", "--bench-ui", "settings"],
        ] {
            #expect(AppComposition.usesInertAntigravity(arguments: arguments, environment: realLaunch), "\(arguments)")
            #expect(AppComposition.makeAntigravityCLISource(arguments: arguments, environment: realLaunch)
                is InertAntigravityUsageSource)
        }
        let testHost = ["XCTestConfigurationFilePath": "/tmp/probe.xctestconfiguration"]
        #expect(AppComposition.makeAntigravityCLISource(arguments: ["Pacemark"], environment: testHost)
            is InertAntigravityUsageSource)
        // This process is the XCTest host, so the launch's shared source is inert too.
        #expect(AppComposition.usesInertAntigravity())
        #expect(AppComposition.antigravityUsageSource is InertAntigravityUsageSource)
        #expect(!AppComposition.usesInertAntigravity(arguments: ["Pacemark"], environment: realLaunch))
    }

    @Test func aRealLaunchReadsThroughTheOfficialClient() {
        #expect(AppComposition.makeAntigravityCLISource(arguments: ["Pacemark"], environment: realLaunch)
            is AntigravityCLIUsageSource)
    }

    @Test func theInertSourceStartsNothing() async {
        #expect(await InertAntigravityUsageSource().capture() == .failed(.transient(.spawnFailed)))
        // A provider over the inert source is a "will retry" row, never signed out or missing.
        let snapshot = await AntigravityProvider(source: InertAntigravityUsageSource()).fetchSnapshot()
        #expect(snapshot.freshness == .stale(.providerSetup(.antigravityTransientCapture)))
    }

    @Test func signInAndInstallRouteThroughTheSharedHandoff() {
        #expect(SetupSessions.recoveryRoute(for: .connectAntigravity) == .antigravitySignIn(.system))
        #expect(SetupSessions.recoveryRoute(for: .installAntigravityCLI)
            == .documentation(AntigravityCLI.installationURL))
        #expect(AccountHealth.neverSignedInOutcome(for: .antigravity) == .antigravitySignedOut)
    }

    @Test func managedRecoveryOpensT3AndCheckNowRechecksWithoutPreparingAHandoff() async {
        let account = ProviderAccount.builtIn(for: .antigravity)
        let outcome = ProviderSetupOutcome.antigravityT3SignInUnverified
        #expect(ProviderSetupOutcome(rawValue: "antigravitySignedOutInT3") == outcome)
        let snapshot = UsageSnapshot.stale(for: .antigravity, reason: .providerSetup(outcome))
        let actions = settingsRecoveryActions(snapshot: snapshot, account: account, setupState: .idle)
        #expect(actions?.primaryLabel == "Open T3 Code")
        #expect(actions?.secondaryLabel == "Check Now")
        #expect(SetupSessions.recoveryRoute(for: outcome.recoveryPresentation.primaryAction) == .openT3Code)
        #expect(outcome.recoveryPresentation.automaticPolicy != .boundedChecksAfterHandoff)
        #expect(!snapshot.accountHealth.confirmsSignOut)

        var preparations = 0
        let coordinator = SetupSessionCoordinator(
            prepare: { _, _, _, _ in
                preparations += 1
                return .failure(.stagingFailed)
            },
            open: { _ in .failure(.terminalRejected) }, accountExists: { $0 == account.key },
            requestRefresh: { _ in }
        )
        var checks = 0
        SetupSessions.withCoordinator(coordinator) {
            SetupSessions.performRecovery(.openT3Code, for: account, onRetry: {})
            SetupSessions.openSetup(for: account, onRetry: {}, antigravityTarget: .t3Managed)
            SetupSessions.performRecovery(.checkNow, for: account) {
                checks += 1
            }
        }
        let deadline = ContinuousClock.now + .seconds(30)
        while checks == 0 && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(checks == 1)
        #expect(preparations == 0)
        #expect(coordinator.state(for: account.key) == .idle)
    }

    @Test func stagingAcceptsOnlyTheSystemAntigravityTarget() async throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("pacemark-sign-in-\(UUID())")
        defer { try? FileManager.default.removeItem(at: workspace) }
        let resolver = AntigravityLaunchResolver(
            t3: T3Installation(userHome: workspace),
            resolveSystemExecutable: { "/fixture/system-agy" }
        )
        let account = ProviderAccount.builtIn(for: .antigravity)
        for target in [AntigravitySignInTarget.t3Managed, .t3Instance(String(repeating: "a", count: 64))] {
            let result = await SetupSessions.prepareHandoff(
                for: account, mode: .standard, builtInClaudeWorkspace: workspace,
                antigravityTarget: target, antigravityLaunchResolver: resolver
            )
            #expect(result == .failure(.provider(.antigravityT3SignInUnverified)))
            #expect(SetupSessions.stagedHandoff(for: account.key) == nil)
        }

        let unidentified = await SetupSessions.prepareHandoff(
            for: account, mode: .standard, builtInClaudeWorkspace: workspace, antigravityLaunchResolver: resolver
        )
        #expect(unidentified == .failure(.provider(.antigravitySignInTargetUnknown)))
        let reset = await SetupSessions.prepareHandoff(
            for: account, mode: .standard, purpose: .reset, builtInClaudeWorkspace: workspace,
            antigravityTarget: .system, antigravityLaunchResolver: resolver
        )
        #expect(reset == .failure(.stagingFailed))

        let result = await SetupSessions.prepareHandoff(
            for: account, mode: .standard, builtInClaudeWorkspace: workspace,
            antigravityTarget: .system, antigravityLaunchResolver: resolver
        )
        let handoff = try result.get()
        #expect(handoff.antigravityTarget == .system)
        let prepared = try #require(SetupSessions.stagedHandoff(for: account.key))
        #expect(prepared.manualCommand == "env -u SSH_CONNECTION '/fixture/system-agy' acp --login")
        var checkedRecordBeforeOpen = false
        let opened = await SetupSessions.openPreparedHandoff(
            handoff,
            resolveTerminalApplication: { _ in workspace.appendingPathComponent("Fake Terminal.app") },
            openScript: { _, _ in
                #expect(AccountStorage.setupHandoffRecord(marker: prepared.completionMarker)?.antigravityTarget == .system)
                checkedRecordBeforeOpen = true
                return false
            },
            copy: { _ in true }
        )
        if case .failure(.terminalRejected) = opened {} else {
            Issue.record("Expected the inert Terminal opener to decline")
        }
        #expect(checkedRecordBeforeOpen)
        await SetupSessions.discardPreparedHandoff(handoff)
    }

    enum TerminalAtRelaunch: CaseIterable, Sendable {
        case open
        case closedWithResult
        case closedWithoutResult
    }

    @Test(arguments: TerminalAtRelaunch.allCases)
    func relaunchRetiresOldManagedHandoffs(terminal: TerminalAtRelaunch) async throws {
        let account = ProviderAccount.builtIn(for: .antigravity)
        let target = AntigravitySignInTarget.t3Instance(String(repeating: "a", count: 64))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pacemark-relaunch-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = SetupCompletionMarker(
            pendingPath: root.appendingPathComponent("pending").path,
            completedPath: root.appendingPathComponent("complete").path
        )
        let startedAt = terminal == .closedWithoutResult ? Date(timeIntervalSince1970: 1) : .now
        let generation = try AccountStorage.prepareSetupCompletionMarker(marker, startedAt: startedAt)
        try AccountStorage.writeSetupHandoffRecord(
            .init(waitingPolicy: .exitSignalled, terminalBundleIdentifier: "com.apple.Terminal", antigravityTarget: target),
            marker: marker, generation: generation
        )
        let record = try #require(AccountStorage.setupHandoffRecord(marker: marker))
        #expect(record.antigravityTarget == target)

        var checks = 0
        let coordinator = SetupSessionCoordinator(
            prepare: { _, _, _, _ in .failure(.stagingFailed) },
            open: { _ in .failure(.terminalRejected) }, accountExists: { $0 == account.key },
            requestRefresh: { _ in checks += 1 }
        )
        switch terminal {
        case .open:
            #expect(AccountStorage.setupHandoffIsActive(marker: marker))
            #expect(SetupSessions.restoreActiveHandoff(marker, for: account.key, coordinator: coordinator) == nil)
        case .closedWithResult, .closedWithoutResult:
            if terminal == .closedWithResult {
                try Data("complete:setup:\(generation):0\n".utf8)
                    .write(to: URL(fileURLWithPath: marker.completedPath + "." + generation))
            }
            #expect(!AccountStorage.setupHandoffIsActive(marker: marker))
            SetupSessions.settleFinishedHandoff(marker, for: account.key, coordinator: coordinator)
        }
        #expect(AccountStorage.setupHandoffRecord(marker: marker) == nil)
        #expect(coordinator.state(for: account.key) == .idle)
        #expect(!coordinator.hasActiveHandoff(for: account.key))
        #expect(checks == 0)
    }

    @Test func theSignInScriptRunsOnlyTheCLIsOwnLogin() {
        let script = AntigravityCLI.loginScript(executablePath: "/opt/homebrew/bin/agy")
        #expect(script.contains("exec env -u SSH_CONNECTION '/opt/homebrew/bin/agy' acp --login"))
        #expect(!script.contains("/usage"))
        #expect(!script.contains(" -p "))
        #expect(AntigravityCLI.manualLoginCommand(executablePath: "/opt/homebrew/bin/agy")
            == "env -u SSH_CONNECTION '/opt/homebrew/bin/agy' acp --login")
        let missing = AntigravityCLI.loginScript(executablePath: nil)
        #expect(missing.contains("Antigravity CLI was not found"))
        #expect(missing.contains("exit 127"))
    }

    @Test func aLegacyUnpinnedHandoffDoesNotBorrowTheConfiguredSystemTarget() {
        let account = ProviderAccount.builtIn(for: .antigravity)
        let coordinator = SetupSessionCoordinator(
            prepare: { _, _, _, _ in .failure(.stagingFailed) },
            open: { _ in .failure(.terminalRejected) }, accountExists: { $0 == account.key },
            requestRefresh: { _ in }
        )
        coordinator.restoreActiveHandoff(account.key)
        coordinator.handoffDidEnd(account.key, completion: .succeeded)
        #expect(coordinator.antigravitySignInTarget(for: account.key, fallback: .system) == nil)
        coordinator.forceCancel(account.key)
    }
}
