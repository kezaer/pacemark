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
            for: .builtIn(for: .antigravity), credentials: CredentialStore(), builtInClaudeWorkspace: workspace
        )
        #expect(provider is AntigravityProvider)
        #expect(provider.accountCapacity == antigravity.accountCapacity)
        #expect(provider.pollingLane == .serial("antigravity-cli"))
        #expect(provider.accountKey == AccountKey(providerID: .antigravity, accountID: .primary))
    }

    @Test func anExtraAccountNeverReadsTheDefaultLogin() {
        let extra = ProviderAccount(id: AccountID("work"), providerID: .antigravity, label: "Work")
        let provider = AppComposition.provider(for: extra, credentials: CredentialStore())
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
        #expect(SetupSessions.recoveryRoute(for: .connectAntigravityInT3) == .antigravitySignIn(.t3Managed))
    }

    @Test func managedSignInUsesTheSameHomeAndStorageModeAsTheProbe() {
        let home = AntigravitySignInHome.t3Managed(
            instanceID: "fixture", probeHome: URL(fileURLWithPath: "/fixture/home with spaces")
        )
        let args = AntigravityCLI.manualLoginCommand(executablePath: "/fixture/bin/agy", home: home)
        #expect(args == "env HOME='/fixture/home with spaces' SSH_CONNECTION='127.0.0.1 0 127.0.0.1 0' '/fixture/bin/agy' acp --login")
        #expect(AntigravityCLI.loginScript(executablePath: "/fixture/bin/agy", home: home).contains("exec " + args))
        for outcome in [ProviderSetupOutcome.antigravitySignedOut, .antigravitySignedOutInT3] {
            #expect(outcome.recoveryPresentation.status == "Sign in with the official Antigravity CLI")
            let expected: SetupRecoveryAction = outcome == .antigravitySignedOutInT3
                ? .connectAntigravityInT3 : .connectAntigravity
            #expect(outcome.recoveryPresentation.primaryAction == expected)
            #expect(outcome.recoveryPresentation.automaticPolicy == .boundedChecksAfterHandoff)
        }
    }

    @Test func aManagedRecoveryAndItsRetryPassTheSameTargetToPreparation() async {
        let account = ProviderAccount.builtIn(for: .antigravity)
        var targets: [AntigravitySignInTarget?] = []
        let coordinator = SetupSessionCoordinator(
            prepare: { _, _, _, target in
                targets.append(target)
                return .failure(.antigravityManagedHomeUnavailable)
            },
            open: { _ in .failure(.terminalRejected) }, accountExists: { $0 == account.key },
            requestRefresh: { _ in }
        )
        defer {
            coordinator.forceCancel(account.key)
            SetupSessions.withCoordinator(coordinator) { SetupSessions.settle(for: account) }
        }
        SetupSessions.withCoordinator(coordinator) {
            SetupSessions.performRecovery(.connectAntigravityInT3, for: account, onRetry: {})
        }
        for _ in 0..<50 where coordinator.state(for: account.key) == .preparing { await Task.yield() }
        #expect(coordinator.state(for: account.key) == .failed(.antigravityManagedHomeUnavailable))
        SetupSessions.withCoordinator(coordinator) {
            SetupSessions.tryAgain(for: account, route: .startNewHandoff(.setup), onRetry: {})
        }
        for _ in 0..<50 where coordinator.state(for: account.key) == .preparing { await Task.yield() }
        #expect(targets == [.t3Managed, .t3Managed])
    }

    @Test func stagingUsesTheRequestedAntigravityHomeWithNoLiveSnapshotOrSignInFile() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("pacemark-sign-in-\(UUID())", isDirectory: true)
        defer { try? files.removeItem(at: root) }
        let tools = root.appendingPathComponent(".t3/tools/antigravity-acp/darwin-arm64")
        let managed = tools.appendingPathComponent("versions/fixture/antigravity")
        let users = root.appendingPathComponent(".t3/userdata")
        let instance = "ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32"
        let dataHome = users.appendingPathComponent("providers/antigravity/\(instance)/antigravity-acp")
        for folder in [managed.deletingLastPathComponent(), dataHome] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data(#"{"providerInstances":{"antigravity":{"driver":"antigravity","enabled":true}}}"#.utf8)
            .write(to: users.appendingPathComponent("settings.json"))
        try Data(#"{"releaseId":"fixture"}"#.utf8).write(to: tools.appendingPathComponent("active.json"))
        try Data().write(to: managed)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: managed.path)

        let workspace = root.appendingPathComponent("ClaudeProbe")
        let probeHomes = root.appendingPathComponent("Sign In Homes")
        let resolver = AntigravityLaunchResolver(
            t3: T3Installation(userHome: root, architecture: .arm64), probeHomesRoot: probeHomes,
            resolveSystemExecutable: { "/fixture/system-agy" }
        )
        let account = ProviderAccount.builtIn(for: .antigravity)
        for target in [AntigravitySignInTarget.t3Managed, .system] {
            let result = await SetupSessions.prepareHandoff(
                for: account, mode: .standard, builtInClaudeWorkspace: workspace,
                antigravityTarget: target, antigravityLaunchResolver: resolver
            )
            guard case .success(let handoff) = result else {
                Issue.record("Could not stage the requested Antigravity source")
                continue
            }
            #expect(handoff.antigravityTarget == (target == .system ? .system : .t3Instance(instance)))
            let prepared = SetupSessions.stagedHandoff(for: account.key)
            if let prepared {
                let script = try String(contentsOf: prepared.scriptURL, encoding: .utf8)
                #expect(script.contains(prepared.manualCommand))
                #expect(prepared.manualCommand.contains("HOME='\(probeHomes.appendingPathComponent(instance).path)'")
                    == (target == .t3Managed))
                #expect(prepared.manualCommand.contains(managed.path) == (target == .t3Managed))
                #expect(prepared.manualCommand.contains("/fixture/system-agy") == (target == .system))
                var checkedRecordBeforeOpen = false
                let opened = await SetupSessions.openPreparedHandoff(
                    handoff,
                    resolveTerminalApplication: { _ in root.appendingPathComponent("Fake Terminal.app") },
                    openScript: { _, _ in
                        let record = AccountStorage.setupHandoffRecord(marker: prepared.completionMarker)
                        #expect(record?.antigravityTarget == handoff.antigravityTarget)
                        checkedRecordBeforeOpen = true
                        return false
                    },
                    copy: { _ in true }
                )
                if case .failure(.terminalRejected) = opened {} else {
                    Issue.record("Expected the inert Terminal opener to decline")
                }
                #expect(checkedRecordBeforeOpen)
            } else {
                Issue.record("No staged Antigravity script")
            }
            await SetupSessions.discardPreparedHandoff(handoff)
        }

        try files.removeItem(at: dataHome)
        let missing = await SetupSessions.prepareHandoff(
            for: account, mode: .standard, builtInClaudeWorkspace: workspace,
            antigravityTarget: .t3Managed, antigravityLaunchResolver: resolver
        )
        #expect(missing == .failure(.antigravityManagedHomeUnavailable))
        #expect(SetupSessions.stagedHandoff(for: account.key) == nil)
        #expect(SetupSessions.failureMessage(for: .antigravityManagedHomeUnavailable, account: account).contains("T3 Code"))

        let unidentified = await SetupSessions.prepareHandoff(
            for: account, mode: .standard, builtInClaudeWorkspace: workspace, antigravityLaunchResolver: resolver
        )
        #expect(unidentified == .failure(.provider(.antigravitySignInTargetUnknown)))
        #expect(SetupSessions.stagedHandoff(for: account.key) == nil)

        let reset = await SetupSessions.prepareHandoff(
            for: account, mode: .standard, purpose: .reset, builtInClaudeWorkspace: workspace,
            antigravityTarget: .system, antigravityLaunchResolver: resolver
        )
        #expect(reset == .failure(.stagingFailed))
        #expect(SetupSessions.stagedHandoff(for: account.key) == nil)
    }

    enum TerminalAtRelaunch: CaseIterable, Sendable {
        case open
        case closedWithResult
        case closedWithoutResult
    }

    @Test(arguments: TerminalAtRelaunch.allCases)
    func untypedRetryAfterRelaunchUsesTheRecordedManagedInstance(terminal: TerminalAtRelaunch) async throws {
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

        var retryTargets: [AntigravitySignInTarget?] = []
        let coordinator = SetupSessionCoordinator(
            prepare: { _, _, _, target in
                retryTargets.append(target)
                return .failure(.antigravityManagedHomeUnavailable)
            },
            open: { _ in .failure(.terminalRejected) }, accountExists: { $0 == account.key },
            requestRefresh: { _ in }
        )
        defer {
            coordinator.forceCancel(account.key)
            SetupSessions.withCoordinator(coordinator) { SetupSessions.settle(for: account) }
        }

        switch terminal {
        case .open:
            #expect(AccountStorage.setupHandoffIsActive(marker: marker))
            SetupSessions.restoreActiveHandoff(marker, for: account.key, coordinator: coordinator)
            #expect(coordinator.hasActiveHandoff(for: account.key))
            #expect(coordinator.antigravitySignInTarget(for: account.key) == target)
            coordinator.handoffDidEnd(account.key, completion: .succeeded)
        case .closedWithResult, .closedWithoutResult:
            if terminal == .closedWithResult {
                try Data("complete:setup:\(generation):0\n".utf8)
                    .write(to: URL(fileURLWithPath: marker.completedPath + "." + generation))
            }
            #expect(!AccountStorage.setupHandoffIsActive(marker: marker))
            SetupSessions.settleFinishedHandoff(marker, for: account.key, coordinator: coordinator)
            #expect(AccountStorage.setupHandoffRecord(marker: marker) == nil)
        }
        #expect(coordinator.state(for: account.key) == .verifying)
        coordinator.receive(.stale(for: .antigravity, reason: .providerSetup(.antigravitySignedOutInT3)), for: account.key)
        #expect(coordinator.state(for: account.key) == .failed(.closedBeforeSignIn))
        SetupSessions.withCoordinator(coordinator) { SetupSessions.tryAgain(for: account, onRetry: {}) }
        for _ in 0..<100 where coordinator.state(for: account.key) == .preparing { await Task.yield() }
        #expect(retryTargets == [target])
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
