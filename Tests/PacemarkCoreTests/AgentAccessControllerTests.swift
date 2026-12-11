import Foundation
import Synchronization
import Testing
@testable import PacemarkCore

@MainActor
struct AgentAccessControllerTests {
    // P19
    @Test func offByDefaultDoesNotStartOrReadAgentApps() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }

        fixture.controller.restoreOnLaunch()
        #expect(!fixture.controller.isEnabled)
        #expect(fixture.controller.serverState == .off)
        #expect(fixture.controller.serverURL == nil)
        #expect(fixture.factory.servers.isEmpty)
        #expect(fixture.runtime.read() == nil)
        #expect(await fixture.registrar.calls.isEmpty)
    }

    @Test func firstStartFallsBackAndSavedPortNeverMoves() async throws {
        let fixture = try Fixture(occupied: [47_231, 47_232])
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        controller.setEnabled(true)
        #expect(controller.serverState == .starting)
        await controller.waitForStartup()
        #expect(controller.serverState == .running(port: 47_233))
        let first = try #require(fixture.factory.servers.first)
        #expect(first.attempts == [47_231, 47_232, 47_233])
        #expect(fixture.preferences.agentAccessPort == 47_233)
        #expect(fixture.runtime.read()?.url == controller.serverURL)
        #expect(fixture.runtime.read()?.pid == getpid())
        #expect(await fixture.registrar.calls.isEmpty)

        controller.setEnabled(false)
        #expect(first.stopped)
        #expect(controller.serverState == .off)
        #expect(fixture.runtime.read() == nil)
        #expect(!fixture.preferences.agentAccessEnabled)

        fixture.factory.occupied.withLock { $0 = [47_233] }
        controller.setEnabled(true)
        await controller.waitForStartup()
        #expect(controller.serverState == .failed(.portInUse(47_233)))
        #expect(fixture.factory.servers.last?.attempts == [47_233])
        #expect(fixture.preferences.agentAccessPort == 47_233)
        #expect(fixture.preferences.agentAccessEnabled)
        #expect(fixture.runtime.read() == nil)
    }

    @Test func firstStartTriesExactlyTenPorts() async throws {
        let fixture = try Fixture(occupied: Set(47_231...47_240))
        defer { fixture.cleanUp() }
        fixture.controller.setEnabled(true)
        await fixture.controller.waitForStartup()
        #expect(fixture.controller.serverState == .failed(.portInUse(47_240)))
        #expect(fixture.factory.servers.last?.attempts == Array(47_231...47_240))
        #expect(fixture.preferences.agentAccessPort == nil)
        #expect(fixture.runtime.read() == nil)
    }

    @Test func restoreBindsSavedPortAndTerminationPreservesSwitch() async throws {
        let fixture = try Fixture(enabled: true, port: 47_236)
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        #expect(controller.isEnabled)
        #expect(controller.serverState == .off)
        controller.restoreOnLaunch()
        await controller.waitForStartup()
        #expect(controller.serverState == .running(port: 47_236))
        #expect(fixture.factory.servers.last?.attempts == [47_236])
        #expect(await fixture.registrar.calls.isEmpty)
        controller.stopForTermination()
        #expect(fixture.factory.servers.last?.stopped == true)
        #expect(fixture.preferences.agentAccessEnabled)
        #expect(fixture.runtime.read() == nil)
        controller.restoreOnLaunch()
        #expect(controller.serverState == .off)
    }

    @Test func terminalFailureRemovesFileAndAnOldCallbackCannotStopNewServer() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        controller.setEnabled(true)
        await controller.waitForStartup()
        #expect(controller.serverState == .running(port: 47_231))
        let first = try #require(fixture.factory.servers.first)
        first.onFailure(.other("test listener failed"))
        try await waitUntil { controller.serverState == .failed(.other) }
        #expect(first.stopped)
        #expect(fixture.runtime.read() == nil)
        #expect(controller.isEnabled)

        controller.setEnabled(true)
        await controller.waitForStartup()
        first.onFailure(.other("delayed first-generation callback"))
        await Task.yield()
        #expect(controller.serverState == .running(port: 47_231))
        #expect(fixture.runtime.read()?.url == controller.serverURL)
    }

    @Test func disablingDuringStartupDiscardsTheLateListener() async throws {
        let (startGate, release) = AsyncStream.makeStream(of: Void.self)
        defer { release.finish() }
        let fixture = try Fixture(firstStartGate: startGate)
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        controller.setEnabled(true)
        try await waitUntil { fixture.factory.servers.first?.attempts == [47_231] }
        let first = try #require(fixture.factory.servers.first)

        controller.setEnabled(false)
        #expect(first.stopped)
        #expect(fixture.runtime.read() == nil)
        #expect(fixture.preferences.agentAccessPort == nil)
        controller.setEnabled(true)
        release.finish()

        await controller.waitForStartup()
        #expect(controller.serverState == .running(port: 47_231))
        #expect(first.stopCount == 2)
        #expect(fixture.factory.servers.last?.stopped == false)
        #expect(fixture.runtime.read()?.url == controller.serverURL)
    }

    @Test func runtimeWriteFailureClosesTheListener() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try FileManager.default.createDirectory(at: fixture.directory.appendingPathComponent("agent-access.json"),
                                                withIntermediateDirectories: false)
        fixture.controller.setEnabled(true)
        await fixture.controller.waitForStartup()
        #expect(fixture.controller.serverState == .failed(.other))
        #expect(fixture.factory.servers.last?.stopped == true)
        #expect(fixture.preferences.agentAccessPort == nil)
        #expect(fixture.runtime.read() == nil)
    }

    @Test func onlyExplicitActionsReadRegistrationsAndConnectRequiresRunning() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        await controller.refreshApps()
        #expect(controller.apps.map(\.id) == [.codex])
        #expect(await fixture.registrar.calls == [.status])
        #expect(await fixture.registrar.targetCount == 2)

        await controller.connect(.codex)
        #expect(await fixture.registrar.calls == [.status])
        #expect(controller.apps.first?.errorMessage == "Turn on agent access before connecting.")

        controller.setEnabled(true)
        await controller.waitForStartup()
        #expect(controller.serverState == .running(port: 47_231))
        #expect(await fixture.registrar.calls == [.status])
        await fixture.registrar.setResult(.failed(message: "Private diagnostic"))
        await controller.connect(.codex)
        #expect(await fixture.registrar.calls == [.status, .connect])
        #expect(await fixture.registrar.url == controller.serverURL)
        #expect(controller.apps.first?.errorMessage == "Couldn’t connect. Codex CLI reported an error.")
        #expect(controller.apps.first?.activity == .idle)

        await fixture.registrar.setResult(.conflict)
        await controller.remove(.codex)
        #expect(await fixture.registrar.calls == [.status, .connect, .remove])
        #expect(controller.apps.first?.errorMessage
                == "Another server named pacemark is set up in this app. Remove it there first.")
    }

    enum ListenerChange: CaseIterable, Sendable { case none, stop, restart }

    @Test(arguments: ListenerChange.allCases, [false, true])
    func connectChecksTheServerAndHomeAfterExecutableLookup(change: ListenerChange, detachHome: Bool) async throws {
        let lookup = AsyncGate()
        defer { lookup.release() }
        let runner = PausingRegistrationRunner(lookup: lookup)
        let fixture = try Fixture(registrationRunner: runner)
        defer { fixture.cleanUp() }
        fixture.source.trackedHomes = Array(fixture.source.trackedHomes.prefix(1))
        let controller = fixture.controller
        controller.setEnabled(true)
        await controller.waitForStartup()
        await controller.refreshApps()
        let firstURL = try #require(controller.serverURL)

        let connect = Task { await controller.connect(.codex) }
        await lookup.waitUntilEntered()
        #expect(runner.addCalls == 0)
        if change != .none { controller.setEnabled(false) }
        if change == .restart {
            controller.setEnabled(true)
            await controller.waitForStartup()
            #expect(controller.serverURL == firstURL)
        }
        if detachHome { fixture.source.trackedHomes = [] }
        lookup.release()
        await connect.value

        if change != .none || detachHome {
            #expect(runner.addCalls == 0)
            #expect(controller.apps.first?.status != .connected(connected: 1, total: 1))
        } else {
            #expect(runner.addCalls == 1)
            #expect(controller.apps.first?.status == .connected(connected: 1, total: 1))
        }
        #expect(controller.apps.first?.activity == .idle)
    }

    @Test(arguments: [false, true])
    func antigravityConnectRechecksTheT3ProfileAfterLookup(switchProfile: Bool) async throws {
        let lookup = AsyncGate()
        defer { lookup.release() }
        let runner = PausingRegistrationRunner(lookup: lookup)
        let fixture = try Fixture(registrationRunner: runner, installedApps: { [.antigravity] })
        defer { fixture.cleanUp() }

        let standalone = fixture.directory.appendingPathComponent(".gemini/config/mcp_config.json")
        let linked = T3Installation.antigravityDataDirectory(userHome: fixture.directory, instanceHash: "linked")
        let separate = T3Installation.antigravityDataDirectory(userHome: fixture.directory, instanceHash: "separate")
        let linkedConfig = linked.deletingLastPathComponent().appendingPathComponent("config/mcp_config.json")
        let separateConfig = separate.deletingLastPathComponent().appendingPathComponent("config/mcp_config.json")
        for config in [linkedConfig, separateConfig] {
            try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try FileManager.default.createSymbolicLink(at: linkedConfig, withDestinationURL: standalone)
        try Data("{}".utf8).write(to: separateConfig)
        fixture.source.trackedHomes = [.init(provider: .antigravity, homeURL: linked, isBuiltIn: true)]

        let controller = fixture.controller
        controller.setEnabled(true)
        await controller.waitForStartup()
        await controller.refreshApps()
        #expect(controller.apps.first?.status == .notConnected)

        let connect = Task { await controller.connect(.antigravity) }
        await lookup.waitUntilEntered()
        if switchProfile {
            fixture.source.trackedHomes = [.init(provider: .antigravity, homeURL: separate, isBuiltIn: true)]
        }
        lookup.release()
        await connect.value

        #expect(runner.addCalls == (switchProfile ? 0 : 1))
        if switchProfile {
            #expect(controller.apps.first?.status != .connected(connected: 1, total: 1))
            await controller.refreshApps()
            #expect(controller.apps.first?.status == .antigravityManualSetup)
        } else {
            #expect(controller.apps.first?.status == .connected(connected: 1, total: 1))
        }
    }

    @Test(arguments: [AgentAppID.codex, .antigravity])
    func connectWithoutTrackedAccountsExplainsHowToAddOne(app: AgentAppID) async throws {
        let fixture = try Fixture(installedApps: { [app] })
        defer { fixture.cleanUp() }
        fixture.source.trackedHomes.removeAll { $0.provider == .codex }
        let controller = fixture.controller
        controller.setEnabled(true)
        await controller.waitForStartup()
        await controller.refreshApps()

        await controller.connect(app)
        #expect(await fixture.registrar.calls == [.status])
        #expect(controller.apps.first?.status == .notConnected)
        #expect(controller.apps.first?.activity == .idle)
        let title = app == .codex ? "Codex CLI" : "Antigravity"
        #expect(controller.apps.first?.errorMessage
                == "Pacemark doesn’t track an account for \(title) yet. Add one in Accounts, then connect.")
    }

    @Test func connectWithTrackedAccountButNoHomeOffersManualSetup() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        fixture.source.trackedHomes = [.init(provider: .codex, homeURL: nil, isBuiltIn: true)]
        let controller = fixture.controller
        controller.setEnabled(true)
        await controller.waitForStartup()
        await controller.refreshApps()

        await controller.connect(.codex)
        #expect(await fixture.registrar.calls == [.status])
        #expect(controller.apps.first?.status == .notConnected)
        #expect(controller.apps.first?.errorMessage
                == "Pacemark couldn’t find a supported configuration for Codex CLI. See Other agent apps… to connect manually.")
    }

    @Test(arguments: [false, true])
    func replacementRefreshKeepsResultsWhenTheFirstCallerIsCancelled(enableDuringScan: Bool) async throws {
        let (scanStarted, signalScan) = AsyncStream.makeStream(of: Void.self)
        let (scanGate, releaseScan) = AsyncStream.makeStream(of: Void.self)
        defer { releaseScan.finish() }
        let fixture = try Fixture(occupied: [47_231], firstStatusRead: {
            signalScan.yield(())
            for await _ in scanGate { break }
        })
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        await fixture.registrar.setResult(.connected(connected: 1, total: 2))

        let first = Task { await controller.refreshApps() }
        var scans = scanStarted.makeAsyncIterator()
        await scans.next()
        #expect(controller.isLoadingApps)
        #expect(controller.hasDiscoveredApps)
        #expect(controller.apps.count == 1)
        #expect(controller.apps.first?.status == nil)
        await controller.connect(.codex)
        await controller.remove(.codex)
        #expect(await fixture.registrar.calls == [.status])

        let (replacementStarted, signalReplacement) = AsyncStream.makeStream(of: Void.self)
        let replacement = Task {
            signalReplacement.yield(())
            await controller.refreshApps()
        }
        var replacements = replacementStarted.makeAsyncIterator()
        await replacements.next()
        first.cancel()
        await first.value
        #expect(controller.isLoadingApps)
        if enableDuringScan {
            controller.setEnabled(true)
            await controller.waitForStartup()
            #expect(controller.serverState == .running(port: 47_232))
        }
        releaseScan.finish()
        await replacement.value

        #expect(!controller.isLoadingApps)
        #expect(controller.apps.map(\.id) == [.codex])
        #expect(controller.apps.first?.status == .connected(connected: 1, total: 2))
        #expect(await fixture.registrar.calls == (enableDuringScan ? [.status, .status] : [.status]))
        #expect(await fixture.registrar.url?.port == (enableDuringScan ? 47_232 : 47_231))
    }

    @Test func leavingAgentsDuringDiscoveryDoesNotStartRegistrationReads() async throws {
        let discovery = AsyncGate()
        defer { discovery.release() }
        let fixture = try Fixture(installedApps: {
            await discovery.pause()
            return [.codex]
        })
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        let refresh = Task { await controller.refreshApps() }
        await discovery.waitUntilEntered()
        #expect(!controller.hasDiscoveredApps)

        refresh.cancel()
        await refresh.value
        discovery.release()
        #expect(!controller.isLoadingApps)
        #expect(controller.apps.isEmpty)
        #expect(await fixture.registrar.calls.isEmpty)

        await controller.refreshApps()
        #expect(controller.hasDiscoveredApps)
        #expect(controller.apps.first?.status == .notConnected)
        #expect(await fixture.registrar.calls == [.status])
    }

    @Test func leavingAgentsDuringAHomeReadSkipsTheRemainingHomes() async throws {
        let runner = BlockingStatusRunner()
        let fixture = try Fixture(registrationRunner: runner)
        defer { fixture.cleanUp() }
        let refresh = Task { await fixture.controller.refreshApps() }
        await runner.waitUntilReading()

        refresh.cancel()
        await refresh.value
        runner.releaseRead()
        // A queued empty check waits behind the cancelled read without making any CLI calls.
        let url = try #require(URL(string: "http://127.0.0.1:47231/mcp"))
        _ = await fixture.registration.status(app: .codex, targets: [], url: url)
        #expect(runner.readCount == 1)
        #expect(fixture.controller.apps.first?.status == nil)
    }

    @Test func aRecheckPreservesRemovalRetryUntilTheRemainingEntriesAreGone() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        await fixture.registrar.setResult(.connected(connected: 2, total: 2))
        await controller.refreshApps()

        await fixture.registrar.setResult(.failed(message: "Private diagnostic"))
        await controller.remove(.codex)
        #expect(controller.apps.first?.failedAction == .remove)
        #expect(controller.apps.first?.errorMessage == "Couldn’t remove Pacemark. Codex CLI reported an error.")

        await fixture.registrar.setResult(.connected(connected: 1, total: 2))
        await controller.refreshApps()
        #expect(controller.apps.first?.status == .connected(connected: 1, total: 2))
        #expect(controller.apps.first?.failedAction == .remove)

        await fixture.registrar.setResult(.notConnected)
        await controller.refreshApps()
        #expect(controller.apps.first?.failedAction == nil)
        #expect(controller.apps.first?.errorMessage == nil)
    }

    @Test func replacementRefreshWaitsForStatusFromTheCurrentHomes() async throws {
        let originalScan = AsyncGate()
        let updatedScan = AsyncGate()
        defer {
            originalScan.release()
            updatedScan.release()
        }
        let fixture = try Fixture(readStatus: { targetCount in
            await (targetCount == 1 ? originalScan : updatedScan).pause()
            return .connected(connected: 1, total: targetCount)
        })
        defer { fixture.cleanUp() }
        let allHomes = fixture.source.trackedHomes
        fixture.source.trackedHomes = Array(allHomes.prefix(1))
        let controller = fixture.controller
        let first = Task { await controller.refreshApps() }
        await originalScan.waitUntilEntered()
        fixture.source.trackedHomes = allHomes
        let (replacementStarted, signalReplacement) = AsyncStream.makeStream(of: Void.self)
        let replacement = Task {
            signalReplacement.yield(())
            await controller.refreshApps()
        }
        var replacements = replacementStarted.makeAsyncIterator()
        await replacements.next()
        originalScan.release()

        await updatedScan.waitUntilEntered()
        #expect(controller.apps.first?.status == nil)
        #expect(controller.isLoadingApps)
        updatedScan.release()
        await first.value
        await replacement.value
        #expect(await fixture.registrar.calls == [.status, .status])
        #expect(controller.apps.first?.status == .connected(connected: 1, total: 2))
        #expect(!controller.isLoadingApps)
    }

    @Test func commandReadsAndChangesOnlyOnRequest() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        #expect(controller.commandStatus == nil)
        #expect(await fixture.command.calls.isEmpty)
        await controller.refreshCommandStatus()
        #expect(controller.commandStatus == .notInstalled)
        await controller.installCommand()
        #expect(controller.commandStatus == .installed(path: "/fixture/bin/pacemark", onPATH: true))
        await controller.removeCommand()
        #expect(controller.commandStatus == .notInstalled)
        #expect(await fixture.command.calls == [.status, .install, .remove])
    }

    enum NewerCommandAction: CaseIterable, Sendable { case refresh, install, remove }

    @Test(arguments: NewerCommandAction.allCases)
    func oldCommandStatusCannotOverwriteNewerState(action: NewerCommandAction) async throws {
        let firstRead = AsyncGate()
        defer { firstRead.release() }
        let fixture = try Fixture(readCommand: { read in
            if read == 1 {
                await firstRead.pause()
                return .conflict
            }
            return .installedByHomebrew
        })
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        let old = Task { await controller.refreshCommandStatus() }
        await firstRead.waitUntilEntered()

        let expected: PacemarkCommandStatus
        switch action {
        case .refresh:
            await controller.refreshCommandStatus()
            expected = .installedByHomebrew
        case .install:
            await controller.installCommand()
            expected = .installed(path: "/fixture/bin/pacemark", onPATH: true)
        case .remove:
            await controller.removeCommand()
            expected = .notInstalled
        }
        #expect(controller.commandStatus == expected)
        firstRead.release()
        await old.value
        #expect(controller.commandStatus == expected)
    }

    // P19
    @Test func getPaceOverLoopbackReadsOneCachedSnapshot() async throws {
        let fixture = try Fixture(useRealServer: true)
        defer { fixture.cleanUp() }
        fixture.controller.setEnabled(true)
        await fixture.controller.waitForStartup()
        let url = try #require(fixture.controller.serverURL)

        let listed = try await request(url, body: #"""
            {"jsonrpc":"2.0","id":1,"method":"tools/list"}
            """#)
        let tools = try #require(listed["tools"] as? [[String: Any]])
        #expect(tools.compactMap { $0["name"] as? String } == ["get_pace"])
        #expect(tools.first?["outputSchema"] != nil)
        #expect(fixture.source.reads == 0)

        let result = try await request(url, body: #"""
            {"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_pace","arguments":{"provider":"codex"}}}
            """#)
        let structured = try #require(result["structuredContent"] as? [String: Any])
        #expect(structured["pacemark"] as? [String: String] == [
            "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
        ])
        let accounts = try #require(structured["accounts"] as? [[String: Any]])
        #expect(accounts.count == 1)
        let account = try #require(accounts.first)
        #expect(account["provider"] as? String == "codex")
        #expect(account["account"] as? String == "default")
        #expect(account["home"] as? String == "~/.codex")
        #expect(account["observed_at"] != nil)
        let main = try #require(account["main"] as? [String: Any])
        #expect(main["used_pct"] as? Int == 30)
        #expect(main["period"] as? String == "weekly")
        let content = try #require(result["content"] as? [[String: String]])
        let message = try #require(content.first?["text"])
        let textJSON = try #require(JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any])
        #expect(NSDictionary(dictionary: textJSON) == NSDictionary(dictionary: structured))
        #expect(fixture.source.reads == 1)

        let rejected = try await request(url, body: #"""
            {"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_pace","arguments":{"provider":"invalid"}}}
            """#)
        #expect(rejected["isError"] as? Bool == true)
        #expect(rejected["structuredContent"] == nil)
        #expect((rejected["content"] as? [[String: String]])?.first?["text"] == AgentPaceToolError.unknownProvider.errorDescription)
        #expect(fixture.source.reads == 1)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(60)
        while !condition(), clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }

    private func request(_ url: URL, body: String) async throws -> [String: Any] {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.httpBody = Data(body.utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (bytes, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        let message = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        return try #require(message["result"] as? [String: Any])
    }

    @MainActor private struct Fixture {
        let directory: URL
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        let source: FakeSource
        let runtime: AgentAccessRuntimeFile
        let factory: FakeServerFactory
        let registrar: FakeRegistrar
        let registration: any AgentAppRegistrar
        let command: FakeCommand
        let controller: AgentAccessController

        init(enabled: Bool = false, port: UInt16? = nil, occupied: Set<UInt16> = [],
             firstStartGate: AsyncStream<Void>? = nil, useRealServer: Bool = false,
             registrationRunner: (any AgentCLIRunner)? = nil,
             installedApps: @escaping @Sendable () async -> [AgentAppID] = { [.codex] },
             firstStatusRead: @escaping @Sendable () async -> Void = {},
             readStatus: @escaping @Sendable (Int) async -> AgentAppStatus? = { _ in nil },
             readCommand: @escaping @Sendable (Int) async -> PacemarkCommandStatus = { _ in .notInstalled }) throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            runtime = AgentAccessRuntimeFile(directory: directory)
            source = FakeSource(home: directory)
            let factory = FakeServerFactory(occupied: occupied, firstStartGate: firstStartGate)
            self.factory = factory
            registrar = FakeRegistrar(firstStatusRead: firstStatusRead, readStatus: readStatus)
            command = FakeCommand(readStatus: readCommand)
            if let registrationRunner { registration = DefaultAgentAppRegistrar(runner: registrationRunner) }
            else { registration = registrar }
            preferences.agentAccessEnabled = enabled
            preferences.agentAccessPort = port
            controller = AgentAccessController(
                preferences: preferences, source: source, runtimeFile: runtime,
                installedApps: installedApps, registrar: registration, command: command, userHome: directory
            ) { tool, onFailure in
                if useRealServer {
                    return EphemeralServer(server: .init(
                        tools: [tool], serverVersion: "test", instructions: "", onFailure: onFailure
                    ))
                }
                return factory.makeServer(onFailure: onFailure)
            }
        }

        func cleanUp() {
            controller.stopForTermination()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @MainActor private final class FakeSource: AgentPaceSource {
        let home: URL
        private(set) var reads = 0
        var trackedHomes: [AgentTrackedHome]

        init(home: URL) {
            self.home = home
            trackedHomes = [
                .init(provider: .codex, homeURL: home.appendingPathComponent(".codex"), isBuiltIn: true),
                .init(provider: .codex, homeURL: home.appendingPathComponent(".codex-extra"), isBuiltIn: false),
                .init(provider: .grok, homeURL: home.appendingPathComponent(".grok"), isBuiltIn: true),
            ]
        }

        func agentPaceInput(now: Date) -> AgentPaceInput {
            reads += 1
            let observed = now.addingTimeInterval(-60)
            let accounts = [ProviderID.claude, .codex].map { provider in
                let reading = UsageSnapshot(providerID: provider, windows: [
                    .init(kind: .weekly, utilization: 30, resetsAt: now.addingTimeInterval(84 * 3600))
                ], planLabel: nil, capturedAt: observed, freshness: .live)
                return AgentPaceAccountInput(account: .builtIn(for: provider), userLabel: "", ordinal: 1,
                                             homeURL: home.appendingPathComponent(".\(provider.raw)"), userHome: home,
                                             snapshot: reading)
            }
            return .init(accounts: accounts, now: now, trackedHomes: trackedHomes)
        }
    }

    private final class FakeServerFactory: Sendable {
        let occupied: Mutex<Set<UInt16>>
        private let firstStartGate: AsyncStream<Void>?
        private let instances = Mutex<[FakeServer]>([])
        var servers: [FakeServer] { instances.withLock { $0 } }

        init(occupied: Set<UInt16>, firstStartGate: AsyncStream<Void>?) {
            self.occupied = Mutex(occupied)
            self.firstStartGate = firstStartGate
        }

        func makeServer(onFailure: @escaping @Sendable (AgentAccessServerError) -> Void) -> FakeServer {
            let occupiedPorts = occupied.withLock { $0 }
            return instances.withLock { servers in
                let server = FakeServer(occupied: occupiedPorts, startGate: servers.isEmpty ? firstStartGate : nil,
                                        onFailure: onFailure)
                servers.append(server)
                return server
            }
        }
    }

    private final class FakeServer: AgentAccessServing {
        private struct State {
            var attempts: [UInt16] = []
            var stopCount = 0
        }

        private let state = Mutex(State())
        private let startGate: AsyncStream<Void>?
        let occupied: Set<UInt16>
        let onFailure: @Sendable (AgentAccessServerError) -> Void
        var attempts: [UInt16] { state.withLock { $0.attempts } }
        var stopCount: Int { state.withLock { $0.stopCount } }
        var stopped: Bool { stopCount > 0 }

        init(occupied: Set<UInt16>, startGate: AsyncStream<Void>?,
             onFailure: @escaping @Sendable (AgentAccessServerError) -> Void) {
            self.occupied = occupied
            self.startGate = startGate
            self.onFailure = onFailure
        }

        func start(port: UInt16) async throws(AgentAccessServerError) -> UInt16 {
            state.withLock { $0.attempts.append(port) }
            if let startGate {
                for await _ in startGate { break }
            }
            if occupied.contains(port) { throw .portInUse(port) }
            return port
        }

        func stop() { state.withLock { $0.stopCount += 1 } }
    }

    private struct EphemeralServer: AgentAccessServing {
        let server: AgentAccessServer
        func start(port: UInt16) async throws(AgentAccessServerError) -> UInt16 { try await server.start(port: 0) }
        func stop() { server.stop() }
    }

    private actor FakeRegistrar: AgentAppRegistrar {
        enum Call { case status, connect, remove }
        private let firstStatusRead: @Sendable () async -> Void
        private let readStatus: @Sendable (Int) async -> AgentAppStatus?
        private(set) var calls: [Call] = []
        private(set) var targetCount = 0
        private(set) var url: URL?
        private var result: AgentAppStatus = .notConnected

        init(firstStatusRead: @escaping @Sendable () async -> Void,
             readStatus: @escaping @Sendable (Int) async -> AgentAppStatus?) {
            self.firstStatusRead = firstStatusRead
            self.readStatus = readStatus
        }

        func setResult(_ result: AgentAppStatus) { self.result = result }

        func status(app: AgentAppID, targets: [AgentRegistrationTarget], url: URL) async -> AgentAppStatus {
            calls.append(.status)
            targetCount = targets.count
            self.url = url
            if calls.count == 1 { await firstStatusRead() }
            return await readStatus(targets.count) ?? result
        }

        func connect(app: AgentAppID, targets: [AgentRegistrationTarget], url: URL,
                     mayWrite: @escaping @Sendable (AgentRegistrationTarget) -> Bool) async -> AgentAppStatus {
            calls.append(.connect)
            self.url = url
            return result
        }

        func remove(app: AgentAppID, targets: [AgentRegistrationTarget]) async -> AgentAppStatus {
            calls.append(.remove)
            return result
        }
    }

    private actor FakeCommand: AgentCommandInstalling {
        enum Call { case status, install, remove }
        private(set) var calls: [Call] = []
        private let readStatus: @Sendable (Int) async -> PacemarkCommandStatus

        init(readStatus: @escaping @Sendable (Int) async -> PacemarkCommandStatus) { self.readStatus = readStatus }

        func status() async -> PacemarkCommandStatus {
            calls.append(.status)
            return await readStatus(calls.filter { $0 == .status }.count)
        }

        func install() async throws(PacemarkCommandInstallError) -> PacemarkCommandStatus {
            calls.append(.install)
            return .installed(path: "/fixture/bin/pacemark", onPATH: true)
        }

        func remove() async throws(PacemarkCommandInstallError) -> PacemarkCommandStatus {
            calls.append(.remove)
            return .notInstalled
        }
    }

    private struct AsyncGate: Sendable {
        private let entered = AsyncStream.makeStream(of: Void.self)
        private let released = AsyncStream.makeStream(of: Void.self)

        func pause() async {
            entered.continuation.yield(())
            for await _ in released.stream { break }
        }

        func waitUntilEntered() async {
            var iterator = entered.stream.makeAsyncIterator()
            _ = await iterator.next()
        }

        func release() { released.continuation.finish() }
    }

    private final class PausingRegistrationRunner: AgentCLIRunner, Sendable {
        private let lookup: AsyncGate
        private let lookups = Mutex(0)
        private let additions = Mutex(0)
        var addCalls: Int { additions.withLock { $0 } }

        init(lookup: AsyncGate) { self.lookup = lookup }

        func executable(for app: AgentAppID) async -> String? {
            let lookupCount = lookups.withLock {
                $0 += 1
                return $0
            }
            if lookupCount == 2 { await lookup.pause() }
            return "/fixture/agent"
        }

        func run(executable: String, arguments: [String], environment: [String: String], timeout: TimeInterval)
            -> Result<AgentCLIResult, FailureReason> {
            if arguments.starts(with: ["mcp", "get"]) {
                return .success(AgentCLIResult(exitCode: 1, codexEntryMissing: true))
            }
            if arguments.starts(with: ["mcp", "add"]) {
                additions.withLock { $0 += 1 }
                return .success(AgentCLIResult(exitCode: 0))
            }
            return .failure(.transient("Unexpected registration command."))
        }
    }

    private final class BlockingStatusRunner: AgentCLIRunner, Sendable {
        private let started = AsyncStream.makeStream(of: Void.self)
        private let release = DispatchSemaphore(value: 0)
        private let reads = Mutex(0)

        var readCount: Int { reads.withLock { $0 } }

        func waitUntilReading() async {
            var iterator = started.stream.makeAsyncIterator()
            _ = await iterator.next()
        }

        func releaseRead() { release.signal() }

        func executable(for app: AgentAppID) async -> String? { "/fixture/codex" }

        func run(executable: String, arguments: [String], environment: [String: String], timeout: TimeInterval)
            -> Result<AgentCLIResult, FailureReason> {
            let count = reads.withLock {
                $0 += 1
                return $0
            }
            if count == 1 {
                started.continuation.yield(())
                release.wait()
            }
            return .success(AgentCLIResult(exitCode: 1, codexEntryMissing: true))
        }
    }
}
