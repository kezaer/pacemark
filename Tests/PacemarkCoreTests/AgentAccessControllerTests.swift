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
        try await waitUntil { controller.serverState == .running(port: 47_233) }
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
        try await waitUntil { controller.serverState == .failed(.portInUse(47_233)) }
        #expect(fixture.factory.servers.last?.attempts == [47_233])
        #expect(fixture.preferences.agentAccessPort == 47_233)
        #expect(fixture.preferences.agentAccessEnabled)
        #expect(fixture.runtime.read() == nil)
    }

    @Test func firstStartTriesExactlyTenPorts() async throws {
        let fixture = try Fixture(occupied: Set(47_231...47_240))
        defer { fixture.cleanUp() }
        fixture.controller.setEnabled(true)
        try await waitUntil { fixture.controller.serverState == .failed(.portInUse(47_240)) }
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
        try await waitUntil { controller.serverState == .running(port: 47_236) }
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
        try await waitUntil { controller.serverURL != nil }
        let first = try #require(fixture.factory.servers.first)
        first.onFailure(.other("test listener failed"))
        try await waitUntil { controller.serverState == .failed(.other) }
        #expect(first.stopped)
        #expect(fixture.runtime.read() == nil)
        #expect(controller.isEnabled)

        controller.setEnabled(true)
        try await waitUntil { controller.serverURL != nil }
        first.onFailure(.other("delayed first-generation callback"))
        await Task.yield()
        #expect(controller.serverState == .running(port: 47_231))
        #expect(fixture.runtime.read()?.url == controller.serverURL)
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
        try await waitUntil { controller.serverURL != nil }
        #expect(await fixture.registrar.calls == [.status])
        await fixture.registrar.setResult(.failed(message: "Private diagnostic"))
        await controller.connect(.codex)
        #expect(await fixture.registrar.calls == [.status, .connect])
        #expect(await fixture.registrar.url == controller.serverURL)
        #expect(controller.apps.first?.errorMessage == "Couldn’t connect. Codex reported an error.")
        #expect(controller.apps.first?.activity == .idle)

        await fixture.registrar.setResult(.conflict)
        await controller.remove(.codex)
        #expect(await fixture.registrar.calls == [.status, .connect, .remove])
        #expect(controller.apps.first?.errorMessage
                == "Another server named pacemark is set up in this app. Remove it there first.")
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

    // P19
    @Test func getPaceOverLoopbackReturnsOneCachedSnapshotAndNoRefresh() async throws {
        let fixture = try Fixture(useRealServer: true)
        defer { fixture.cleanUp() }
        fixture.controller.setEnabled(true)
        try await waitUntil { fixture.controller.serverURL != nil }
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
        let accounts = try #require(structured["accounts"] as? [[String: String]])
        #expect(accounts == [["provider": "codex", "account": "default", "home": "~/.codex", "unreadable": "unavailable"]])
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
        #expect(fixture.source.refreshes == 0)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while !condition(), clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }

    private func request(_ url: URL, body: String) async throws -> [String: Any] {
        var request = URLRequest(url: url, timeoutInterval: 5)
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
        let registrar = FakeRegistrar()
        let command = FakeCommand()
        let controller: AgentAccessController

        init(enabled: Bool = false, port: UInt16? = nil, occupied: Set<UInt16> = [],
             useRealServer: Bool = false) throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            runtime = AgentAccessRuntimeFile(directory: directory)
            source = FakeSource(home: directory)
            let factory = FakeServerFactory(occupied: occupied)
            self.factory = factory
            preferences.agentAccessEnabled = enabled
            preferences.agentAccessPort = port
            controller = AgentAccessController(
                preferences: preferences, source: source, runtimeFile: runtime,
                installedApps: { [.codex] }, registrar: registrar, command: command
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
        private(set) var refreshes = 0

        init(home: URL) { self.home = home }

        func refresh() { refreshes += 1 }

        func agentPaceInput(now: Date) -> AgentPaceInput {
            reads += 1
            let accounts = [ProviderID.claude, .codex].map { provider in
                AgentPaceAccountInput(account: .builtIn(for: provider), userLabel: "", ordinal: 1,
                                      homeURL: home.appendingPathComponent(".\(provider.raw)"), userHome: home,
                                      snapshot: .pending(for: provider))
            }
            return .init(accounts: accounts, now: now, trackedHomes: [
                .init(provider: .codex, homeURL: home.appendingPathComponent(".codex"), isBuiltIn: true),
                .init(provider: .codex, homeURL: home.appendingPathComponent(".codex-extra"), isBuiltIn: false),
                .init(provider: .grok, homeURL: home.appendingPathComponent(".grok"), isBuiltIn: true),
            ])
        }
    }

    private final class FakeServerFactory: Sendable {
        let occupied: Mutex<Set<UInt16>>
        private let instances = Mutex<[FakeServer]>([])
        var servers: [FakeServer] { instances.withLock { $0 } }

        init(occupied: Set<UInt16>) { self.occupied = Mutex(occupied) }

        func makeServer(onFailure: @escaping @Sendable (AgentAccessServerError) -> Void) -> FakeServer {
            let server = FakeServer(occupied: occupied.withLock { $0 }, onFailure: onFailure)
            instances.withLock { $0.append(server) }
            return server
        }
    }

    private final class FakeServer: AgentAccessServing {
        private struct State {
            var attempts: [UInt16] = []
            var stopped = false
        }

        private let state = Mutex(State())
        let occupied: Set<UInt16>
        let onFailure: @Sendable (AgentAccessServerError) -> Void
        var attempts: [UInt16] { state.withLock { $0.attempts } }
        var stopped: Bool { state.withLock { $0.stopped } }

        init(occupied: Set<UInt16>, onFailure: @escaping @Sendable (AgentAccessServerError) -> Void) {
            self.occupied = occupied
            self.onFailure = onFailure
        }

        func start(port: UInt16) async throws(AgentAccessServerError) -> UInt16 {
            state.withLock { $0.attempts.append(port) }
            if occupied.contains(port) { throw .portInUse(port) }
            return port
        }

        func stop() { state.withLock { $0.stopped = true } }
    }

    private struct EphemeralServer: AgentAccessServing {
        let server: AgentAccessServer
        func start(port: UInt16) async throws(AgentAccessServerError) -> UInt16 { try await server.start(port: 0) }
        func stop() { server.stop() }
    }

    private actor FakeRegistrar: AgentAppRegistrar {
        enum Call { case status, connect, remove }
        private(set) var calls: [Call] = []
        private(set) var targetCount = 0
        private(set) var url: URL?
        private var result: AgentAppStatus = .notConnected

        func setResult(_ result: AgentAppStatus) { self.result = result }

        func status(app: AgentAppID, targets: [AgentRegistrationTarget], url: URL) async -> AgentAppStatus {
            calls.append(.status)
            targetCount = targets.count
            return result
        }

        func connect(app: AgentAppID, targets: [AgentRegistrationTarget], url: URL) async -> AgentAppStatus {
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

        func status() async -> PacemarkCommandStatus {
            calls.append(.status)
            return .notInstalled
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
}
