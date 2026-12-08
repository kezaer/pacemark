import Foundation
import Observation

protocol AgentAccessServing: Sendable {
    func start(port: UInt16) async throws(AgentAccessServerError) -> UInt16
    func stop()
}

extension AgentAccessServer: AgentAccessServing {}

protocol AgentCommandInstalling: Sendable {
    func status() async -> PacemarkCommandStatus
    func install() async throws(PacemarkCommandInstallError) -> PacemarkCommandStatus
    func remove() async throws(PacemarkCommandInstallError) -> PacemarkCommandStatus
}

extension PacemarkCommandInstaller: AgentCommandInstalling {}

@MainActor @Observable public final class AgentAccessController {
    public enum ServerState: Equatable, Sendable {
        case off, starting, running(port: UInt16), failed(AgentAccessFailure)
    }

    public enum AgentAccessFailure: Equatable, Sendable {
        case portInUse(UInt16), other

        fileprivate init(_ error: AgentAccessServerError) {
            switch error {
            case .portInUse(let port): self = .portInUse(port)
            case .other: self = .other
            }
        }
    }

    public enum AppActivity: Equatable, Sendable {
        case idle, connecting, removing
    }

    public struct AppRow: Identifiable, Equatable, Sendable {
        public let id: AgentAppID
        public var status: AgentAppStatus
        public var activity: AppActivity = .idle
        public var errorMessage: String?
    }

    public private(set) var isEnabled: Bool
    public private(set) var serverState: ServerState
    public var serverURL: URL? {
        guard case .running(let port) = serverState else { return nil }
        return Self.endpoint(port: port)
    }
    public private(set) var apps: [AppRow] = []
    public private(set) var isLoadingApps = false
    public private(set) var commandStatus: PacemarkCommandStatus?
    public private(set) var commandError: String?

    nonisolated static let defaultPort: UInt16 = 47_231

    typealias ServerFactory = @Sendable (
        _ tool: MCPToolHandler, _ onFailure: @escaping @Sendable (AgentAccessServerError) -> Void
    ) -> any AgentAccessServing

    private struct Live: Sendable {
        let preferences: Preferences
        let readPace: @MainActor @Sendable () -> AgentPaceInput
        let runtimeFile: AgentAccessRuntimeFile
        let installedApps: @Sendable () async -> [AgentAppID]
        let registrar: any AgentAppRegistrar
        let command: any AgentCommandInstalling
        let makeServer: ServerFactory
    }

    private let live: Live?
    private let demo: DemoAgentAccess?
    @ObservationIgnored private var server: (any AgentAccessServing)?
    @ObservationIgnored private var startup: Task<Void, Never>?
    @ObservationIgnored private var serverGeneration = 0
    @ObservationIgnored private var appScan: Task<Void, Never>?
    @ObservationIgnored private var appRevisions: [AgentAppID: Int] = [:]
    @ObservationIgnored private var commandRevision = 0
    @ObservationIgnored private var isChangingCommand = false
    @ObservationIgnored private var isTerminating = false

    public convenience init(preferences: Preferences, source: any AgentPaceSource,
                            executableURL: URL, serverVersion: String) {
        self.init(
            preferences: preferences, source: source, runtimeFile: AgentAccessRuntimeFile(),
            installedApps: AgentAppCatalog.installed, registrar: DefaultAgentAppRegistrar(),
            command: PacemarkCommandInstaller(executableURL: executableURL)
        ) { tool, onFailure in
            AgentAccessServer(
                tools: [tool], serverVersion: serverVersion,
                instructions: "Read Pacemark’s cached quota pace for tracked accounts.", onFailure: onFailure
            )
        }
    }

    init(preferences: Preferences, source: any AgentPaceSource, runtimeFile: AgentAccessRuntimeFile,
         installedApps: @escaping @Sendable () async -> [AgentAppID], registrar: any AgentAppRegistrar,
         command: any AgentCommandInstalling, makeServer: @escaping ServerFactory) {
        live = Live(preferences: preferences, readPace: { source.agentPaceInput(now: Date()) },
                    runtimeFile: runtimeFile, installedApps: installedApps,
                    registrar: registrar, command: command, makeServer: makeServer)
        demo = nil
        isEnabled = preferences.agentAccessEnabled
        serverState = .off
    }

    public init(demo pose: DemoAgentAccess.Pose) {
        live = nil
        let demo = DemoAgentAccess(pose: pose)
        let enabled = pose != .off
        self.demo = demo
        isEnabled = enabled
        serverState = demo.serverState(isEnabled: enabled)
        apps = demo.apps
        commandStatus = demo.commandStatus
        for index in apps.indices {
            updateRow(index, status: apps[index].status, activity: .connecting)
        }
    }

    public func restoreOnLaunch() {
        guard live != nil, isEnabled, serverState == .off else { return }
        startServer()
    }

    public func setEnabled(_ on: Bool) {
        guard !isTerminating else { return }
        isEnabled = on
        if let demo {
            serverState = demo.serverState(isEnabled: on)
            return
        }
        live?.preferences.agentAccessEnabled = on
        if on {
            switch serverState {
            case .off, .failed: startServer()
            case .starting, .running: break
            }
        } else {
            stopServer()
        }
    }

    /// Stop serving before the app enters the asynchronous quit cleanup. Preserve the saved switch.
    public func stopForTermination() {
        isTerminating = true
        appScan?.cancel()
        stopServer()
    }

    public func refreshApps() async {
        guard let live, !Task.isCancelled, !isTerminating else { return }
        if let appScan {
            await appScan.value
            return
        }
        isLoadingApps = true
        // A Settings task can be cancelled when the pane closes or the switch changes.
        // Keep the scan alive so the next pane task can await the same results.
        let scan = Task { [weak self] in
            guard let self else { return }
            defer {
                appScan = nil
                isLoadingApps = false
            }
            await scanApps(live)
        }
        appScan = scan
        await scan.value
    }

    private func scanApps(_ live: Live) async {
        let installed = await live.installedApps()
        await waitForStartup()
        guard !Task.isCancelled, !isTerminating else { return }
        apps = installed.map { app in apps.first { $0.id == app } ?? AppRow(id: app, status: .notConnected) }
        var url = registrationURL(live)
        while true {
            await scanAppStatuses(live, url: url)
            await waitForStartup()
            guard !Task.isCancelled, !isTerminating else { return }
            let currentURL = registrationURL(live)
            // Enabling during the scan can choose a different port on the first start.
            guard currentURL != url else { return }
            url = currentURL
        }
    }

    private func registrationURL(_ live: Live) -> URL {
        serverURL ?? Self.endpoint(port: live.preferences.agentAccessPort ?? Self.defaultPort)
    }

    private func scanAppStatuses(_ live: Live, url: URL) async {
        let homes = trackedHomes(live)
        let revisions = appRevisions
        let idleApps = apps.filter { $0.activity == .idle }
        await withTaskGroup(of: (AgentAppID, AgentAppStatus).self) { group in
            for row in idleApps {
                group.addTask {
                    let targets = AgentRegistrationTarget.make(app: row.id, homes: homes)
                    return (row.id, await live.registrar.status(app: row.id, targets: targets, url: url))
                }
            }
            for await (app, status) in group {
                guard !Task.isCancelled, !isTerminating,
                      revisions[app] == appRevisions[app], let index = rowIndex(app) else { continue }
                updateRow(index, status: status, activity: .idle)
            }
        }
    }

    public func connect(_ app: AgentAppID) async {
        guard let index = rowIndex(app), apps[index].activity == .idle, !isTerminating else { return }
        guard let url = serverURL else {
            apps[index].errorMessage = "Turn on agent access before connecting."
            return
        }
        await changeRegistration(app, action: .connect(url))
    }

    public func remove(_ app: AgentAppID) async {
        await changeRegistration(app, action: .remove)
    }

    public func refreshCommandStatus() async {
        guard let live, !isChangingCommand, !isTerminating else { return }
        let revision = commandRevision
        let status = await live.command.status()
        guard revision == commandRevision, !Task.isCancelled, !isTerminating else { return }
        commandStatus = status
    }

    public func installCommand() async {
        await changeCommand(install: true)
    }

    public func removeCommand() async {
        await changeCommand(install: false)
    }

    func waitForStartup() async {
        await startup?.value
    }

    private func startServer() {
        guard let live, !isTerminating else { return }
        serverGeneration += 1
        let generation = serverGeneration
        let previous = startup
        serverState = .starting
        let server = live.makeServer(Self.paceTool(read: live.readPace)) { [weak self] error in
            Task { @MainActor in self?.failServer(AgentAccessFailure(error), generation: generation) }
        }
        self.server = server
        startup = Task { [weak self] in
            // A rapid off/on can leave the previous start suspended in Network.framework.
            // Wait for its discarded listener to close before binding this generation.
            await previous?.value
            guard let self, serverGeneration == generation else { return }
            await bind(server, live: live, generation: generation)
        }
    }

    private func bind(_ server: any AgentAccessServing, live: Live, generation: Int) async {
        let saved = live.preferences.agentAccessPort
        let ports = saved.map { [$0] } ?? Array(Self.defaultPort...Self.defaultPort + 9)
        for port in ports {
            guard serverGeneration == generation else { return }
            let bound: UInt16
            do {
                bound = try await server.start(port: port)
            } catch {
                if saved == nil, port != ports.last, case .portInUse = error { continue }
                failServer(AgentAccessFailure(error), generation: generation)
                return
            }
            guard serverGeneration == generation else {
                server.stop()
                return
            }
            do {
                try live.runtimeFile.write(url: Self.endpoint(port: bound), pid: getpid())
            } catch {
                failServer(.other, generation: generation)
                return
            }
            if saved == nil { live.preferences.agentAccessPort = bound }
            serverState = .running(port: bound)
            startup = nil
            return
        }
    }

    private func failServer(_ failure: AgentAccessFailure, generation: Int) {
        guard serverGeneration == generation else { return }
        stopServer()
        serverState = .failed(failure)
    }

    private func stopServer() {
        serverGeneration += 1
        server?.stop()
        server = nil
        if let file = live?.runtimeFile, file.read()?.pid == getpid() { file.remove() }
        serverState = .off
    }

    private static func endpoint(port: UInt16) -> URL {
        URL(string: "http://127.0.0.1:\(port)/mcp")!
    }

    private enum RegistrationAction: Sendable {
        case connect(URL)
        case remove

        var activity: AppActivity {
            switch self {
            case .connect: .connecting
            case .remove: .removing
            }
        }
    }

    private func changeRegistration(_ app: AgentAppID, action: RegistrationAction) async {
        guard let index = rowIndex(app), apps[index].activity == .idle, !isTerminating else { return }
        appRevisions[app, default: 0] += 1
        apps[index].activity = action.activity
        apps[index].errorMessage = nil
        let status: AgentAppStatus
        if let live {
            let homes = trackedHomes(live)
            status = await Self.register(app, action: action, homes: homes, registrar: live.registrar)
        } else {
            status = DemoAgentAccess.registrationResult(for: apps[index].status, activity: action.activity)
        }
        guard let finishedIndex = rowIndex(app), !isTerminating else { return }
        updateRow(finishedIndex, status: status, activity: action.activity)
    }

    private func rowIndex(_ app: AgentAppID) -> Int? {
        apps.firstIndex { $0.id == app }
    }

    private func updateRow(_ index: Int, status: AgentAppStatus, activity: AppActivity) {
        let id = apps[index].id
        let errorMessage: String?
        switch status {
        case .conflict:
            errorMessage = "Another server named pacemark is set up in this app. Remove it there first."
        case .failed:
            errorMessage = Self.registrationError(app: id, activity: activity)
        default:
            errorMessage = nil
        }
        apps[index] = AppRow(id: id, status: status, errorMessage: errorMessage)
    }

    private static func registrationError(app: AgentAppID, activity: AppActivity) -> String {
        let title: String
        switch app {
        case .claudeCode: title = "Claude Code"
        case .codex: title = "Codex CLI"
        case .grokBuild: title = "Grok Build"
        case .antigravity: title = "Antigravity"
        case .geminiCLI: title = "Gemini CLI"
        case .copilotCLI: title = "Copilot CLI"
        }
        switch activity {
        case .connecting: return "Couldn’t connect. \(title) reported an error."
        case .removing: return "Couldn’t remove Pacemark. \(title) reported an error."
        case .idle: return "Couldn’t read the connection. \(title) reported an error."
        }
    }

    private func trackedHomes(_ live: Live) -> [AgentTrackedHomeRef] {
        live.readPace().trackedHomes.map {
            AgentTrackedHomeRef(provider: $0.provider, homeURL: $0.homeURL, isBuiltIn: $0.isBuiltIn)
        }
    }

    private nonisolated static func register(
        _ app: AgentAppID, action: RegistrationAction, homes: [AgentTrackedHomeRef],
        registrar: any AgentAppRegistrar
    ) async -> AgentAppStatus {
        let targets = AgentRegistrationTarget.make(app: app, homes: homes)
        switch action {
        case .connect(let url): return await registrar.connect(app: app, targets: targets, url: url)
        case .remove: return await registrar.remove(app: app, targets: targets)
        }
    }

    private func changeCommand(install: Bool) async {
        guard !isChangingCommand, !isTerminating else { return }
        commandRevision += 1
        commandError = nil
        if let live {
            isChangingCommand = true
            defer { isChangingCommand = false }
            do {
                commandStatus = try await (install ? live.command.install() : live.command.remove())
            } catch {
                commandError = install ? "Couldn’t install the pacemark command." : "Couldn’t remove the pacemark command."
                commandStatus = await live.command.status()
            }
        } else {
            commandStatus = DemoAgentAccess.commandResult(status: commandStatus, install: install)
        }
    }

    private nonisolated static func paceTool(
        read: @escaping @MainActor @Sendable () -> AgentPaceInput
    ) -> MCPToolHandler {
        MCPToolHandler(
            name: AgentPaceTool.name, description: AgentPaceTool.description,
            inputSchema: AgentPaceTool.inputSchemaJSON, outputSchema: AgentPaceTool.outputSchemaJSON
        ) { arguments in
            let provider: ProviderID?
            do {
                provider = try AgentPaceTool.provider(fromArguments: arguments)
            } catch {
                return MCPToolResult(text: error.localizedDescription, isError: true)
            }
            let input = await read()
            let entries = AgentPaceReport.entries(input, provider: provider)
            guard let json = try? AgentPaceReport.encodeAccounts(entries) else {
                return MCPToolResult(text: "Couldn’t encode the pace report.", isError: true)
            }
            return MCPToolResult(structuredContent: json, text: String(decoding: json, as: UTF8.self))
        }
    }
}
