import Foundation
import Testing
@testable import PacemarkCore

struct T3AntigravityLaunchTests {
    private struct ManagedFixture {
        let executable: URL
        let instanceHash = "ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32"
        let activeManifest: URL
        let dataDirectory: URL

        init(root: URL, enabled: Bool = true) throws {
            let userdata = root.appendingPathComponent(".t3/userdata")
            let settings = userdata.appendingPathComponent("settings.json")
            let tools = root.appendingPathComponent(".t3/tools/antigravity-acp/darwin-arm64")
            activeManifest = tools.appendingPathComponent("active.json")
            executable = tools.appendingPathComponent("versions/fixture/antigravity")
            dataDirectory = userdata.appendingPathComponent("providers/antigravity/\(instanceHash)/antigravity-acp")
            for location in [executable.deletingLastPathComponent(), dataDirectory] {
                try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
            }
            try Data(#"{"providerInstances":{"antigravity":{"driver":"antigravity","enabled":\#(enabled)}}}"#.utf8)
                .write(to: settings)
            try Data(#"{"releaseId":"fixture"}"#.utf8).write(to: activeManifest)
            try Data().write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        }
    }

    @Test func automaticDiscoveryPrefersEnabledInstancesWhilePinnedLookupKeepsItsSource() throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let managed = try ManagedFixture(root: root, enabled: false)
        let userdata = root.appendingPathComponent(".t3/userdata")
        let settings = userdata.appendingPathComponent("settings.json")
        let t3 = T3Installation(userHome: root, architecture: .arm64)
        for id in ["alpha", "omega"] {
            let hash = T3Installation.instanceHash(id)
            let directory = userdata.appendingPathComponent("providers/antigravity/\(hash)/antigravity-acp")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        func writeInstances(defaultEnabled: Bool) throws {
            try Data(#"""
            {"providerInstances":{
              "antigravity":{"driver":"antigravity","enabled":\#(defaultEnabled)},
              "aardvark":{"driver":"antigravity","enabled":true},
              "alpha":{"driver":"antigravity","enabled":true},
              "omega":{"driver":"antigravity","enabled":true}
            }}
            """#.utf8).write(to: settings)
        }
        try writeInstances(defaultEnabled: false)
        #expect(t3.antigravity()?.instanceID == "alpha")
        #expect(t3.antigravity(instanceHash: managed.instanceHash)?.instanceID == "antigravity")
        try writeInstances(defaultEnabled: true)
        #expect(t3.antigravity()?.instanceID == "antigravity")
    }

    @Test(arguments: [true, false])
    func aMissingSignInFileKeepsTheConfiguredT3SourceSelected(enabled: Bool) throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default
        let managed = try ManagedFixture(root: root, enabled: enabled)
        let token = managed.dataDirectory.appendingPathComponent("antigravity-oauth-token")
        let probeHomes = root.appendingPathComponent("Pacemark/AntigravityHomes")
        let t3 = T3Installation(userHome: root, architecture: .arm64)
        let resolver = AntigravityLaunchResolver(
            t3: t3, probeHomesRoot: probeHomes, resolveSystemExecutable: { "/fixture/bin/agy" }
        )
        #expect(t3.antigravity()?.dataDirectory.path == managed.dataDirectory.path)
        #expect(resolver.resolveProbe(selection: .configured, preference: .autoPreferT3) == .failure(.t3SignInUnverified))
        #expect(resolver.resolveProbeWithTarget(selection: .configured, preference: .autoPreferT3).target
                == .t3Instance(managed.instanceHash))
        #expect(resolver.resolveProbe(selection: .configured, preference: .t3Managed) == .failure(.t3SignInUnverified))
        #expect(!files.fileExists(atPath: probeHomes.path))
        #expect(resolver.resolveSignIn(target: .t3Managed) == nil)
        #expect(resolver.resolveSignIn(target: .t3Instance(managed.instanceHash)) == nil)
        #expect(!files.fileExists(atPath: token.path))

        // An unreadable, empty fixture still qualifies by existence. It contains no token bytes.
        try Data().write(to: token)
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: token.path)
        let result = try resolver.resolveProbe(selection: .configured, preference: .autoPreferT3).get()
        #expect(result.executable == managed.executable.path)
        guard case .t3Managed(let instance, let home) = result.signInHome else {
            Issue.record("Expected T3 launch")
            return
        }
        #expect(instance == "antigravity")
        #expect(result.signInHome.environmentOverrides == [
            "HOME": home.path, "GEMINI_HOME": home.appendingPathComponent(".gemini").path,
            "AGY_ACP_FORCE_FILE_STORAGE": "1", "SSH_CONNECTION": "127.0.0.1 0 127.0.0.1 0",
        ])
        #expect(AntigravitySignInHome.system.environmentOverrides.isEmpty)
        let link = home.appendingPathComponent(".gemini/antigravity-cli")
        #expect(try files.destinationOfSymbolicLink(atPath: link.path) == managed.dataDirectory.path)
        let system = AntigravityLaunchPlan(executable: "/fixture/bin/agy", signInHome: .system)
        #expect(resolver.resolveProbe(selection: .configured, preference: .systemCLI) == .success(system))

        let otherInstance = String(repeating: "b", count: 64)
        #expect(resolver.resolveSignIn(target: .t3Instance(otherInstance)) == nil)
        #expect(resolver.resolveProbe(selection: .setup(.t3Instance(otherInstance)), preference: .systemCLI)
            == .failure(.managedSourceUnavailable))

        try Data(#"{"releaseId":"../fixture"}"#.utf8).write(to: managed.activeManifest)
        #expect(t3.antigravity() == nil)
        #expect(resolver.resolveProbe(selection: .configured, preference: .autoPreferT3) == .success(system))
        #expect(resolver.resolveProbe(selection: .configured, preference: .t3Managed) == .failure(.managedSourceUnavailable))
        #expect(resolver.resolveSignIn(target: .t3Managed) == nil)
        #expect(resolver.resolveSignIn(target: .system) == system)
    }

    @MainActor
    @Test(arguments: [false, true])
    func finishedT3HandoffChecksTheManagedHomeEvenWhenTheSystemSignInDiffers(systemSignedIn: Bool) async throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let managed = try ManagedFixture(root: root)
        let usage = try #require(Bundle.module.url(forResource: "antigravity-usage-live", withExtension: "stdout"))
        let credits = try #require(Bundle.module.url(forResource: "antigravity-credits-live", withExtension: "stdout"))
        let executable = root.appendingPathComponent("fake-system-agy")
        let log = root.appendingPathComponent("system-probes")
        let script = #"""
        printf '%s\n' "$*" >> "$CALL_LOG"
        if [ "$1" = --version ]; then
          printf '%s\n' '1.5.13'
        elif [ "$SYSTEM_SIGNED_IN" = 0 ]; then
          printf '%s\n' 'Authentication required. Please visit the URL to log in:' >&2
          exit 1
        else
          case "$*" in
            */usage*) /bin/cat "$USAGE_FIXTURE" ;;
            *) /bin/cat "$CREDITS_FIXTURE" ;;
          esac
        fi
        """#
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let resolver = AntigravityLaunchResolver(
            t3: T3Installation(userHome: root, architecture: .arm64),
            probeHomesRoot: root.appendingPathComponent("probe-homes"),
            resolveSystemExecutable: { executable.path }
        )
        let source = AntigravityCLIUsageSource(
            resolveProbe: { resolver.resolveProbeWithTarget(selection: $0, preference: .systemCLI) },
            rechecksLaunch: true, resolveLoginPath: { "/usr/bin:/bin" },
            inheritedEnvironment: {
                ["HOME": root.path, "CALL_LOG": log.path, "USAGE_FIXTURE": usage.path,
                 "CREDITS_FIXTURE": credits.path, "SYSTEM_SIGNED_IN": systemSignedIn ? "1" : "0"]
            },
            workingDirectory: root.appendingPathComponent("workspace").path, deadline: 30, versionDeadline: 30,
            interpreter: "/bin/sh", memory: .none
        )
        let account = ProviderAccount.builtIn(for: .antigravity)
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setSurfaceEnabled(true, for: .antigravitySubscription)
        let store = UsageStore(providers: [AntigravityProvider(source: source)], preferences: preferences)
        let coordinator = SetupSessionCoordinator(
            prepare: { _, _, _, _ in .failure(.stagingFailed) },
            open: { _ in .failure(.terminalRejected) },
            accountExists: { $0 == account.key },
            requestRefresh: { store.refreshAccountNow($0, origin: .setupCheck) },
            handoffBoundary: { store.invalidateUsageForHandoffBoundary($0) }
        )
        store.attachSetupCoordinator(coordinator)
        defer { store.attachSetupCoordinator(nil) }
        await store.refreshAccount(account.key)
        let systemFreshness: Freshness = systemSignedIn ? .live : .stale(.providerSetup(.antigravitySignedOut))
        #expect(store.snapshot(for: account.key).freshness == systemFreshness)
        let previousCalls = try String(contentsOf: log, encoding: .utf8)

        let target = AntigravitySignInTarget.t3Instance(managed.instanceHash)
        coordinator.restoreActiveHandoff(account.key, antigravityTarget: target)
        coordinator.handoffDidEnd(account.key, completion: .succeeded)
        await store.refreshAccount(account.key, origin: .setupCheck)

        #expect(store.snapshot(for: account.key).freshness == .stale(.providerSetup(.antigravityT3SignInUnverified)))
        #expect(coordinator.state(for: account.key) == .failed(.provider(.antigravityT3SignInUnverified)))
        #expect(coordinator.antigravitySignInTarget(for: account.key) == target)
        #expect(try String(contentsOf: log, encoding: .utf8) == previousCalls)
    }

    @MainActor
    @Test(arguments: [false, true])
    func changingTheSourceClearsFailedRecoveryAndKeepsAnActiveHandoffPinned(active: Bool) async {
        let account = ProviderAccount.builtIn(for: .antigravity)
        let key = account.key
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setSurfaceEnabled(true, for: .antigravitySubscription)
        preferences.antigravitySourcePreference = .t3Managed
        let store = UsageStore(providers: [DemoUsageProvider(id: .antigravity, displayName: "Antigravity",
                                                             snapshot: .pending(for: .antigravity))],
                               preferences: preferences)
        let coordinator = SetupSessionCoordinator(
            prepare: { _, _, _, _ in .failure(.stagingFailed) },
            open: { _ in .failure(.terminalRejected) }, accountExists: { $0 == key }, requestRefresh: { _ in }
        )
        store.attachSetupCoordinator(coordinator)
        defer { coordinator.forceCancel(key) }
        let target = AntigravitySignInTarget.t3Instance(String(repeating: "a", count: 64))
        coordinator.restoreActiveHandoff(key, antigravityTarget: target)
        if !active {
            coordinator.handoffDidEnd(key)
            coordinator.receive(.stale(for: .antigravity, reason: .providerSetup(.antigravityT3SignInUnverified)), for: key)
            #expect(coordinator.state(for: key) == .failed(.provider(.antigravityT3SignInUnverified)))
        }

        store.setAntigravitySourcePreference(.systemCLI)

        #expect(coordinator.hasActiveHandoff(for: key) == active)
        #expect(coordinator.antigravitySignInTarget(for: key, fallback: store.antigravitySignInTarget)
            == (active ? target : .system))
        #expect(coordinator.antigravityProbeSelection(for: key) == (active ? .setup(target) : .configured))
        if !active { #expect(coordinator.state(for: key) == .idle) }
        await store.waitForAccountProbesToFinish()
    }

    @MainActor
    @Test(arguments: [ProviderSetupOutcome.antigravityCLIMissing, .antigravityManagedSourceUnavailable,
                      .antigravityTransientCapture, .antigravityT3SignInUnverified])
    func anUnknownTargetFailureYieldsToTheNextSettledOutcome(outcome: ProviderSetupOutcome) {
        let key = ProviderAccount.builtIn(for: .antigravity).key
        let coordinator = SetupSessionCoordinator(
            prepare: { _, _, _, _ in .failure(.stagingFailed) },
            open: { _ in .failure(.terminalRejected) }, accountExists: { $0 == key }, requestRefresh: { _ in }
        )
        let unknown = UsageSnapshot.stale(for: .antigravity, reason: .providerSetup(.antigravitySignInTargetUnknown))
        coordinator.restoreActiveHandoff(key)
        coordinator.handoffDidEnd(key)
        coordinator.receive(unknown, for: key)
        coordinator.receive(.pending(for: .antigravity), for: key)
        coordinator.receive(unknown, for: key)
        #expect(coordinator.state(for: key) == .failed(.provider(.antigravitySignInTargetUnknown)))
        #expect(coordinator.antigravitySignInTarget(for: key, fallback: .t3Managed) == nil)

        coordinator.receive(.stale(for: .antigravity, reason: .providerSetup(outcome)), for: key)

        #expect(coordinator.state(for: key) == .idle)
        #expect(coordinator.antigravitySignInTarget(for: key, fallback: .t3Managed) == .t3Managed)
    }

    @Test func probeLinkReplacementAndParentChecksFailClosed() throws {
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default
        let home = root.appendingPathComponent("Pacemark/AntigravityHomes/instance")
        let first = root.appendingPathComponent("first")
        let second = root.appendingPathComponent("second")
        let location = home.appendingPathComponent(".gemini/antigravity-cli")
        let linker = ProbeHomeLinker()
        for folder in [first, second] {
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        #expect(linker.ensureSignInLink(probeHome: home, target: first))
        let firstLink = try files.attributesOfItem(atPath: location.path)[.systemFileNumber] as? UInt64
        #expect(linker.ensureSignInLink(probeHome: home, target: first))
        #expect(try files.attributesOfItem(atPath: location.path)[.systemFileNumber] as? UInt64 == firstLink)
        #expect(linker.ensureSignInLink(probeHome: home, target: second))
        #expect(try files.destinationOfSymbolicLink(atPath: location.path) == second.path)
        #expect(try files.contentsOfDirectory(atPath: location.deletingLastPathComponent().path) == ["antigravity-cli"])
        try files.removeItem(at: location)
        try Data("keep".utf8).write(to: location)
        #expect(!linker.ensureSignInLink(probeHome: home, target: second))
        #expect(try String(contentsOf: location, encoding: .utf8) == "keep")
        try files.removeItem(at: location.deletingLastPathComponent())
        try files.createSymbolicLink(at: location.deletingLastPathComponent(), withDestinationURL: first)
        #expect(!linker.ensureSignInLink(probeHome: home, target: second))
        #expect(try files.contentsOfDirectory(atPath: first.path).isEmpty)
    }

    @Test func upgradeClearsOnlyTheOldManagedSignOutLatch() async throws {
        let defaults = DemoMemoryDefaults()
        let prefs = Preferences(defaults: defaults)
        #expect(prefs.antigravitySourcePreference == .autoPreferT3)
        prefs.antigravitySourcePreference = .systemCLI
        #expect(Preferences(defaults: defaults).antigravitySourcePreference == .systemCLI)
        prefs.antigravitySignedOut = true
        prefs.antigravitySignedOutHomes = ["t3:fixture"]
        let root = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("fake-agy")
        let probeHome = root.appendingPathComponent("probe-home")
        let log = root.appendingPathComponent("calls")
        try Data(#"""
        case "$1" in
          --version) printf '%s\n' '1.5.13' ;;
          *) printf '%s\n' "$HOME" >> "$CALL_LOG"
             if [ "$(command -v open)" = /usr/bin/open ] || open; then exit 2; fi
             printf '%s\n' 'Authentication required. Please visit the URL to log in:' >&2
             exit 1 ;;
        esac
        """#.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let system = AntigravityLaunchPlan(executable: script.path, signInHome: .system)
        let t3 = AntigravityLaunchPlan(
            executable: script.path, signInHome: .t3Managed(instanceID: "fixture", probeHome: probeHome)
        )
        let source = AntigravityCLIUsageSource(
            resolveLaunch: { prefs.antigravitySourcePreference == .systemCLI ? system : t3 },
            rechecksLaunch: true, resolveLoginPath: { "/usr/bin:/bin" },
            inheritedEnvironment: { ["CALL_LOG": log.path, "HOME": root.path] },
            workingDirectory: root.appendingPathComponent("work").path, deadline: 30, versionDeadline: 30,
            interpreter: "/bin/sh", memory: .preferences(prefs)
        )
        #expect(!prefs.antigravitySignedOut)
        #expect(prefs.antigravitySignedOutHomes == ["system"])
        #expect(await source.capture() == .failed(.signedOut))
        #expect(!FileManager.default.fileExists(atPath: log.path))
        prefs.antigravitySourcePreference = .autoPreferT3
        #expect(await source.capture() == .failed(.t3SignInUnverified))
        let selection = await UserRequestedProbeContext.$origins.withValue([.sourceSelection]) {
            await source.capture()
        }
        #expect(selection == .failed(.t3SignInUnverified))
        #expect(try String(contentsOf: log, encoding: .utf8) == String(repeating: probeHome.path + "\n", count: 2))
        let refresh = await UserRequestedProbeContext.$origins.withValue([.fullRefresh]) {
            await source.capture()
        }
        #expect(refresh == .failed(.t3SignInUnverified))
        #expect(prefs.antigravitySignedOutHomes == ["system"])
        prefs.antigravitySourcePreference = .systemCLI
        #expect(await source.capture() == .failed(.signedOut))
        #expect(try String(contentsOf: log, encoding: .utf8) == String(repeating: probeHome.path + "\n", count: 3))
    }

    @Test func switchingSourcesDoesNotForgetTheNoTurnSafetyStop() async throws {
        let defaults = DemoMemoryDefaults()
        let prefs = Preferences(defaults: defaults)
        let root = try fixtureDirectory()
        let calls = root.appendingPathComponent("calls")
        defer { try? FileManager.default.removeItem(at: root) }
        let system = root.appendingPathComponent("system-agy")
        let unmanaged = root.appendingPathComponent("t3-agy")
        let sourceScript = #"""
        case "$1" in
          --version) printf '%s\n' '1.5.13' ;;
          *) printf '%s\n' "$0" >> "$CALL_LOG"
             printf '%s\n' '{"status":"SUCCESS","stats":{"num_turns":1,"total_tokens":3}}' ;;
        esac
        """#
        for script in [system, unmanaged] {
            try Data(sourceScript.utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        }
        @Sendable func makeSource() -> AntigravityCLIUsageSource {
            AntigravityCLIUsageSource(
                resolveLaunch: {
                    prefs.antigravitySourcePreference == .systemCLI
                        ? .init(executable: system.path, signInHome: .system)
                        : .init(executable: unmanaged.path, signInHome: .t3Managed(instanceID: "t3-fixture", probeHome: root))
                },
                rechecksLaunch: true, resolveLoginPath: { "/usr/bin:/bin" },
                inheritedEnvironment: { ["CALL_LOG": calls.path] },
                workingDirectory: root.path, deadline: 30, versionDeadline: 30,
                interpreter: "/bin/sh", memory: .preferences(prefs)
            )
        }
        let source = makeSource()
        #expect(await source.capture() == .failed(.unsupportedClient))
        prefs.antigravitySourcePreference = .systemCLI
        #expect(await source.capture() == .failed(.unsupportedClient))
        prefs.antigravitySourcePreference = .autoPreferT3
        #expect(await source.capture() == .failed(.unsupportedClient))
        #expect(await makeSource().capture() == .failed(.unsupportedClient))
        let attempts = try String(contentsOf: calls, encoding: .utf8).split(whereSeparator: \.isNewline)
        #expect(attempts.map(String.init) == [unmanaged.path, system.path])
    }
}
