import Foundation
import Observation
import os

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

    public enum AppAction: Equatable, Sendable {
        case connect, remove
    }

    public struct AppRow: Identifiable, Equatable, Sendable {
        public let id: AgentAppID
        /// The first registration check is pending while this is nil.
        public var status: AgentAppStatus?
        public var activity: AppActivity = .idle
        public var errorMessage: String?
        public var failedAction: AppAction?
    }

    public private(set) var isEnabled: Bool
    public private(set) var serverState: ServerState
    public var serverURL: URL? {
        guard case .running(let port) = serverState else { return nil }
        return Self.endpoint(port: port)
    }
    public private(set) var apps: [AppRow] = []
    public private(set) var isLoadingApps = false
    public private(set) var hasDiscoveredApps = false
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
        let userHome: URL
        let makeServer: ServerFactory
    }

    private struct AppScan: Sendable {
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
        // Cancellation must reach the registrar even if the main actor has work queued.
        private let waiterCount = OSAllocatedUnfairLock(initialState: 1)

        func retainWaiter() -> Bool {
            waiterCount.withLock { count in
                guard count > 0 else { return false }
                count += 1
                return true
            }
        }

        func cancelWaiter() {
            let isLast = waiterCount.withLock { count in
                count -= 1
                return count == 0
            }
            if isLast { task.cancel() }
        }
    }

    private let live: Live?
    private let demo: DemoAgentAccess?
    @ObservationIgnored private var server: (any AgentAccessServing)?
    @ObservationIgnored private var startup: Task<Void, Never>?
    @ObservationIgnored private var serverGeneration = 0
    @ObservationIgnored private var appScan: AppScan?
    @ObservationIgnored private var appRevisions: [AgentAppID: Int] = [:]
    @ObservationIgnored private var commandRevision = 0
    @ObservationIgnored private var isChangingCommand = false
    @ObservationIgnored private var isTerminating = false

    public convenience init(preferences: Preferences, source: any AgentPaceSource,
                            executableURL: URL, serverVersion: String,
                            openUpdatePrompt: (@MainActor @Sendable () -> Bool)? = nil) {
        let update = AgentUpdateTool()
        self.init(
            preferences: preferences, source: source, runtimeFile: AgentAccessRuntimeFile(),
            installedApps: AgentAppCatalog.installed, registrar: DefaultAgentAppRegistrar(),
            command: PacemarkCommandInstaller(executableURL: executableURL)
        ) { tool, onFailure in
            AgentAccessServer(
                tools: [tool, update.handler], serverVersion: serverVersion,
                instructions: "Read Pacemark’s cached quota pace and check for published updates.",
                openUpdatePrompt: openUpdatePrompt, onFailure: onFailure
            )
        }
    }

    init(preferences: Preferences, source: any AgentPaceSource, runtimeFile: AgentAccessRuntimeFile,
         installedApps: @escaping @Sendable () async -> [AgentAppID], registrar: any AgentAppRegistrar,
         command: any AgentCommandInstalling, userHome: URL = FileManager.default.homeDirectoryForCurrentUser,
         makeServer: @escaping ServerFactory) {
        live = Live(preferences: preferences, readPace: { source.agentPaceInput(now: Date()) },
                    runtimeFile: runtimeFile, installedApps: installedApps,
                    registrar: registrar, command: command, userHome: userHome, makeServer: makeServer)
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
        hasDiscoveredApps = true
        commandStatus = demo.commandStatus
        for index in apps.indices {
            if let status = apps[index].status {
                updateRow(index, status: status, action: apps[index].failedAction ?? .connect)
            }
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
        if let scan = appScan {
            scan.task.cancel()
            finishAppScan(scan.id)
        }
        stopServer()
    }

    public func refreshApps() async {
        guard let live, !Task.isCancelled, !isTerminating else { return }
        let waiter = UUID()
        let scan: AppScan
        if let pending = appScan, pending.retainWaiter() {
            scan = pending
        } else {
            if let previous = appScan { finishAppScan(previous.id) }
            isLoadingApps = true
            hasDiscoveredApps = false
            let task = Task { [weak self] in
                guard let self else { return }
                await scanApps(live)
                finishAppScan(waiter)
            }
            scan = AppScan(id: waiter, task: task)
            appScan = scan
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard appScan?.id == scan.id else { return continuation.resume() }
                appScan?.waiters[waiter] = continuation
            }
        } onCancel: {
            scan.cancelWaiter()
            Task { @MainActor [weak self] in self?.cancelAppScanWaiter(waiter) }
        }
    }

    private func cancelAppScanWaiter(_ waiter: UUID) {
        guard let continuation = appScan?.waiters.removeValue(forKey: waiter) else { return }
        if let scan = appScan, scan.waiters.isEmpty {
            finishAppScan(scan.id)
        }
        continuation.resume()
    }

    private func finishAppScan(_ id: UUID) {
        guard let scan = appScan, scan.id == id else { return }
        appScan = nil
        isLoadingApps = false
        for waiter in scan.waiters.values { waiter.resume() }
    }

    private func scanApps(_ live: Live) async {
        guard !Task.isCancelled else { return }
        let installed = await live.installedApps()
        guard !Task.isCancelled, !isTerminating else { return }
        apps = installed.map { app in apps.first { $0.id == app } ?? AppRow(id: app, status: nil) }
        hasDiscoveredApps = true
        while !Task.isCancelled {
            await waitForStartup()
            guard !Task.isCancelled, !isTerminating else { return }
            let homes = live.readPace().trackedHomes
            let url = registrationURL(live)
            let revisions = appRevisions
            let idleApps = apps.filter { $0.activity == .idle }.map(\.id)
            let shouldRepeat = await withTaskGroup(of: (AgentAppID, AgentAppStatus)?.self) { group in
                for app in idleApps {
                    _ = group.addTaskUnlessCancelled {
                        guard !Task.isCancelled else { return nil }
                        let targets = Self.registrationTargets(for: app, homes: homes, userHome: live.userHome)
                        guard !Task.isCancelled else { return nil }
                        return (app, await live.registrar.status(app: app, targets: targets, url: url))
                    }
                }
                for await result in group {
                    guard let (app, status) = result else { continue }
                    guard !Task.isCancelled, !isTerminating else { return false }
                    await waitForStartup()
                    guard !Task.isCancelled, !isTerminating else { return false }
                    // Homes may change during a check, and first startup may choose a new port.
                    guard homes == live.readPace().trackedHomes, url == registrationURL(live) else {
                        group.cancelAll()
                        return true
                    }
                    guard revisions[app] == appRevisions[app], let index = rowIndex(app) else { continue }
                    updateRow(index, status: status)
                }
                return false
            }
            if !shouldRepeat { return }
        }
    }

    private func registrationURL(_ live: Live) -> URL {
        serverURL ?? Self.endpoint(port: live.preferences.agentAccessPort ?? Self.defaultPort)
    }

    public func connect(_ app: AgentAppID) async {
        guard let index = rowIndex(app), apps[index].status != nil, apps[index].activity == .idle,
              !isTerminating else { return }
        guard let url = serverURL else {
            apps[index].errorMessage = "Turn on agent access before connecting."
            return
        }
        await changeRegistration(app, action: .connect(url, generation: serverGeneration))
    }

    public func remove(_ app: AgentAppID) async {
        await changeRegistration(app, action: .remove)
    }

    public func refreshCommandStatus() async {
        guard let live, !Task.isCancelled, !isChangingCommand, !isTerminating else { return }
        commandRevision += 1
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
        case connect(URL, generation: Int)
        case remove

        var activity: AppActivity {
            switch self {
            case .connect: .connecting
            case .remove: .removing
            }
        }

        var kind: AppAction {
            switch self {
            case .connect: .connect
            case .remove: .remove
            }
        }
    }

    private func changeRegistration(_ app: AgentAppID, action: RegistrationAction) async {
        guard let index = rowIndex(app), let currentStatus = apps[index].status, apps[index].activity == .idle,
              !isTerminating else { return }
        appRevisions[app, default: 0] += 1
        let revision = appRevisions[app]
        apps[index].activity = action.activity
        apps[index].errorMessage = nil
        let status: AgentAppStatus
        var errorMessage: String?
        if let live {
            let homes = live.readPace().trackedHomes
            let targets = await CLIProcessThread.run {
                Self.registrationTargets(for: app, homes: homes, userHome: live.userHome)
            }
            switch action {
            case .connect(let url, let generation):
                if !isCurrentServer(generation) {
                    status = .notConnected
                } else if targets.isEmpty {
                    status = .notConnected
                    if homes.contains(where: { app.tracks($0.provider) }) {
                        errorMessage = "Pacemark couldn’t find a supported configuration for \(Self.appTitle(app)). See Other agent apps… to connect manually."
                    } else {
                        errorMessage = "Pacemark doesn’t track an account for \(Self.appTitle(app)) yet. Add one in Accounts, then connect."
                    }
                } else {
                    status = await live.registrar.connect(app: app, targets: targets, url: url,
                                                          mayWrite: registrationWriteGuard(live, generation: generation))
                }
            case .remove:
                status = await live.registrar.remove(app: app, targets: targets)
            }
        } else {
            status = DemoAgentAccess.registrationResult(for: currentStatus, activity: action.activity)
        }
        guard let finishedIndex = rowIndex(app), appRevisions[app] == revision, !isTerminating else { return }
        if live != nil, case .connect(_, let generation) = action, !isCurrentServer(generation) {
            updateRow(finishedIndex, status: .notConnected, action: .connect,
                      errorMessage: "Agent access changed. Try connecting again.")
            return
        }
        updateRow(finishedIndex, status: status, action: action.kind, errorMessage: errorMessage)
    }

    private func rowIndex(_ app: AgentAppID) -> Int? {
        apps.firstIndex { $0.id == app }
    }

    private func updateRow(_ index: Int, status: AgentAppStatus, action: AppAction? = nil, errorMessage: String? = nil) {
        let id = apps[index].id
        let message: String?
        let failedAction: AppAction?
        // A recheck after partial removal can still report a registered home. Keep Remove as the retry.
        let removalPending = action == nil && apps[index].failedAction == .remove
        switch status {
        case .conflict:
            message = "Another server named pacemark is set up in this app. Remove it there first."
            failedAction = nil
        case .failed:
            failedAction = removalPending ? .remove : action
            message = Self.registrationError(app: id, action: failedAction)
        case .connected where removalPending, .needsUpdate where removalPending:
            failedAction = .remove
            message = Self.registrationError(app: id, action: .remove)
        default:
            message = nil
            failedAction = nil
        }
        apps[index] = AppRow(id: id, status: status, errorMessage: errorMessage ?? message, failedAction: failedAction)
    }

    private static func appTitle(_ app: AgentAppID) -> String {
        switch app {
        case .claudeCode: "Claude Code"
        case .codex: "Codex CLI"
        case .grokBuild: "Grok Build"
        case .antigravity: "Antigravity"
        case .geminiCLI: "Gemini CLI"
        case .copilotCLI: "Copilot CLI"
        }
    }

    private static func registrationError(app: AgentAppID, action: AppAction?) -> String {
        let title = appTitle(app)
        switch action {
        case .connect: return "Couldn’t connect. \(title) reported an error."
        case .remove: return "Couldn’t remove Pacemark. \(title) reported an error."
        case nil: return "Couldn’t read the connection. \(title) reported an error."
        }
    }

    private nonisolated static func registrationTargets(
        for app: AgentAppID, homes: [AgentTrackedHome], userHome: URL
    ) -> [AgentRegistrationTarget] {
        let references = homes.map {
            AgentTrackedHomeRef(provider: $0.provider, homeURL: $0.homeURL, isBuiltIn: $0.isBuiltIn)
        }
        return AgentRegistrationTarget.make(app: app, homes: references, userHome: userHome)
    }

    private func isCurrentServer(_ generation: Int) -> Bool {
        !isTerminating && serverGeneration == generation && serverURL != nil
    }

    private func registrationWriteGuard(_ live: Live, generation: Int) -> @Sendable (AgentRegistrationTarget) -> Bool {
        { [weak self] target in
            // The registrar calls this on its process thread. Resolve symlinks there and
            // recheck the main actor state again immediately before releasing the write.
            let homes = DispatchQueue.main.sync { () -> [AgentTrackedHome]? in
                guard let self, self.isCurrentServer(generation) else { return nil }
                return live.readPace().trackedHomes
            }
            guard let homes, Self.registrationTargets(for: target.app, homes: homes, userHome: live.userHome)
                .contains(target) else { return false }
            return DispatchQueue.main.sync {
                guard let self, self.isCurrentServer(generation) else { return false }
                return homes == live.readPace().trackedHomes
            }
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
