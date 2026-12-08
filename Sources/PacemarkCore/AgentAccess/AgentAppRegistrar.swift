import Darwin
import Foundation
import os

extension AgentRegistrationTarget {
    static let claudeMetadataFileName = ".claude.json"

    func activeConfigFile() throws(FailureReason) -> URL {
        guard app == .claudeCode else { return configFile }
        let directory = environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? configFile.deletingLastPathComponent().appendingPathComponent(".claude", isDirectory: true)
        let legacy = directory.appendingPathComponent(".config.json")
        // Claude selects the legacy file if present, including when the modern file still exists.
        var info = stat()
        if lstat(legacy.path, &info) == 0 { return legacy }
        guard errno == ENOENT else { throw .transient("Couldn’t determine the Claude registration file.") }
        return configFile
    }
}

public protocol AgentAppRegistrar: Sendable {
    func status(app: AgentAppID, targets: [AgentRegistrationTarget], url: URL) async -> AgentAppStatus
    /// Check `mayWrite` on the process thread immediately before each Connect mutation.
    func connect(app: AgentAppID, targets: [AgentRegistrationTarget], url: URL,
                 mayWrite: @escaping @Sendable (AgentRegistrationTarget) -> Bool) async -> AgentAppStatus
    func remove(app: AgentAppID, targets: [AgentRegistrationTarget]) async -> AgentAppStatus
}

public extension AgentAppRegistrar {
    func connect(app: AgentAppID, targets: [AgentRegistrationTarget], url: URL) async -> AgentAppStatus {
        await connect(app: app, targets: targets, url: url, mayWrite: { _ in true })
    }
}

public protocol AgentCLIRunner: Sendable {
    func executable(for app: AgentAppID) async -> String?
    /// Runs on a dedicated process thread.
    func run(
        executable: String, arguments: [String], environment: [String: String], timeout: TimeInterval
    ) -> Result<AgentCLIResult, FailureReason>
}

public struct AgentCLIResult: Equatable, Sendable {
    public let exitCode: Int32
    public let output: Data
    public let codexEntryMissing: Bool

    public init(exitCode: Int32, output: Data = Data(), codexEntryMissing: Bool = false) {
        self.exitCode = exitCode
        self.output = output
        self.codexEntryMissing = codexEntryMissing
    }
}

struct SystemAgentCLIRunner: AgentCLIRunner {
    var resolve: @Sendable (AgentAppID) async -> String? = { await $0.resolveExecutable() }
    var loginPath: @Sendable () -> String = { CLIExecutableResolver.resolveLoginPath(fallback: "/usr/bin:/bin") }
    var baseEnvironment: @Sendable () -> [String: String] = { ProcessInfo.processInfo.environment }
    private let preparedLoginPath = OSAllocatedUnfairLock<String?>(initialState: nil)

    func executable(for app: AgentAppID) async -> String? {
        guard let executable = await resolve(app) else { return nil }
        // Resolve PATH before reading ownership so shell startup cannot delay a mutation.
        let path = await CLIProcessThread.run(loginPath)
        preparedLoginPath.withLock { $0 = path }
        return executable
    }

    func run(
        executable: String, arguments: [String], environment: [String: String], timeout: TimeInterval
    ) -> Result<AgentCLIResult, FailureReason> {
        let deadline = Date().addingTimeInterval(timeout)
        var childEnvironment = baseEnvironment()
        for key in ["CLAUDE_CONFIG_DIR", CodexCLI.homeVariable, "GROK_HOME", "COPILOT_HOME"] {
            childEnvironment.removeValue(forKey: key)
        }
        childEnvironment.merge(environment, uniquingKeysWith: { _, target in target })
        childEnvironment["PATH"] = preparedLoginPath.withLock { $0 } ?? loginPath()

        let readsCodex = arguments == ["mcp", "get", "pacemark", "--json"]
        let readsList = arguments == ["mcp", "list", "--json"]
        guard let process = StdioChildProcess.spawn(
            path: executable, arguments: [executable] + arguments, environment: childEnvironment,
            workingDirectory: "/", stdin: .nullDevice, stdout: readsCodex || readsList ? .pipe : .discard,
            stderr: readsCodex ? .watch : .discard
        ) else { return .failure(.transient("Couldn’t start the agent command.")) }
        defer { process.terminate() }

        var output = Data()
        var confirmsMissingEntry = false
        if readsCodex {
            var diagnostic = Data()
            var errorOpen = true
            let captureLimit = 1_048_576
            func captureError(_ data: Data) {
                diagnostic.append(data.prefix(max(0, captureLimit - diagnostic.count)))
            }
            while Date() < deadline, output.count < captureLimit,
                  process.readOutput(into: &output, errorOpen: &errorOpen, deadline: deadline, onError: captureError) {}
            if errorOpen {
                process.drainError(until: deadline) { data in
                    captureError(data)
                    return diagnostic.count < captureLimit
                }
            }
            guard output.count < captureLimit else {
                return .failure(.decode("The agent returned an unreadable registration status."))
            }
            // Codex also exits 1 for invalid configs. Only its absence diagnostic permits an add.
            confirmsMissingEntry = diagnostic.split(separator: 0x0A).contains {
                $0.elementsEqual("Error: No MCP server named 'pacemark' found.".utf8)
            }
        } else if readsList {
            let capture = process.collectOutput(within: max(0, deadline.timeIntervalSinceNow))
            guard !capture.timedOut else { return .failure(.transient("The agent command timed out.")) }
            output = capture.data
        }
        guard let exitCode = process.exitCode(within: max(0, deadline.timeIntervalSinceNow)) else {
            return .failure(.transient("The agent command didn’t finish."))
        }
        return .success(AgentCLIResult(exitCode: exitCode, output: output, codexEntryMissing: confirmsMissingEntry))
    }
}

/// Only explicit callers run the registrar. A per-app queue keeps each preflight and mutation
/// together across overlapping Settings actions while allowing other apps to finish independently.
public actor DefaultAgentAppRegistrar: AgentAppRegistrar {
    private let runner: any AgentCLIRunner
    private var pending: [AgentAppID: Task<AgentAppStatus, Never>] = [:]

    public init() { runner = SystemAgentCLIRunner() }
    public init(runner: any AgentCLIRunner) { self.runner = runner }

    public func status(app: AgentAppID, targets: [AgentRegistrationTarget], url: URL) async -> AgentAppStatus {
        guard !Task.isCancelled else { return .notConnected }
        // Status reads run on a dedicated thread. Pass cancellation across that boundary.
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await perform(.status(url.absoluteString), app: app, targets: targets,
                          isCancelled: { cancelled.withLock { $0 } })
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    public func connect(app: AgentAppID, targets: [AgentRegistrationTarget], url: URL,
                        mayWrite: @escaping @Sendable (AgentRegistrationTarget) -> Bool) async -> AgentAppStatus {
        await perform(.connect(url.absoluteString, mayWrite), app: app, targets: targets)
    }

    public func remove(app: AgentAppID, targets: [AgentRegistrationTarget]) async -> AgentAppStatus {
        await perform(.remove, app: app, targets: targets)
    }

    private func perform(_ action: RegistrationAction, app: AgentAppID, targets: [AgentRegistrationTarget],
                         isCancelled: @escaping @Sendable () -> Bool = { false }) async -> AgentAppStatus {
        let previous = pending[app]
        let runner = self.runner
        let task = Task {
            _ = await previous?.value
            return await RegistrationOperation(runner: runner, app: app, action: action, isCancelled: isCancelled)
                .perform(on: targets)
        }
        pending[app] = task
        return await task.value
    }
}

private enum RegistrationAction: Sendable {
    case status(String)
    case connect(String, @Sendable (AgentRegistrationTarget) -> Bool)
    case remove

    var expectedURL: String? {
        switch self {
        case .status(let url), .connect(let url, _): url
        case .remove: nil
        }
    }
}

private enum RegistrationEntry: Equatable {
    case absent
    case owned(url: String, enabled: Bool)
    case conflict
    case antigravityManualSetup
    case aborted

    init(presentURL: String?, enabled: Bool = true) {
        if let url = presentURL, Self.isOwnedURL(url) {
            self = .owned(url: url, enabled: enabled)
        } else {
            self = .conflict
        }
    }

    static func isOwnedURL(_ url: String) -> Bool {
        url.wholeMatch(of: /http:\/\/127\.0\.0\.1:[0-9]+\/mcp/) != nil
    }
}

private struct RegistrationOperation: Sendable {
    let runner: any AgentCLIRunner
    let app: AgentAppID
    let action: RegistrationAction
    let isCancelled: @Sendable () -> Bool

    func perform(on targets: [AgentRegistrationTarget]) async -> AgentAppStatus {
        let targets = targets.filter { $0.app == app }
        guard !isCancelled(), !targets.isEmpty else { return .notConnected }
        if let url = action.expectedURL, !RegistrationEntry.isOwnedURL(url) {
            return .failed(message: "The Pacemark server address is invalid.")
        }
        guard let executable = await runner.executable(for: app) else {
            return .failed(message: "The agent command couldn’t be found.")
        }
        return await CLIProcessThread.run { perform(on: targets, executable: executable) }
    }

    private func perform(on targets: [AgentRegistrationTarget], executable: String) -> AgentAppStatus {
        var connected = 0
        var needsUpdate = false
        var conflict = false
        var failure: FailureReason?
        for target in targets {
            guard !isCancelled() else { return .notConnected }
            do {
                switch try apply(target: target, executable: executable) {
                case .absent: break
                case .conflict: conflict = true
                case .antigravityManualSetup: return .antigravityManualSetup
                case .aborted:
                    if target.requiresT3Setup { return .antigravityManualSetup }
                    return .failed(message: "The agent access settings changed. Try connecting again.")
                case .owned(let url, let enabled):
                    if enabled, url == action.expectedURL { connected += target.accountCount } else { needsUpdate = true }
                }
            } catch {
                failure = failure ?? error
            }
        }
        if conflict { return .conflict }
        if let failure { return .failed(message: failure.message) }
        if needsUpdate { return .needsUpdate }
        if connected > 0 {
            if targets.contains(where: \.requiresT3Setup) { return .antigravityManualSetup }
            return .connected(connected: connected, total: targets.reduce(0) { $0 + $1.accountCount })
        }
        return .notConnected
    }

    private func apply(target: AgentRegistrationTarget, executable: String) throws(FailureReason) -> RegistrationEntry {
        let entry = try read(target: target, executable: executable)
        switch (action, entry) {
        case (.status, _), (_, .conflict), (_, .antigravityManualSetup), (_, .aborted), (.remove, .absent): return entry
        case (.remove, .owned):
            return try removeOwnedEntry(target: target, executable: executable)
        case (.connect(let url, _), _):
            let desired = RegistrationEntry.owned(url: url, enabled: true)
            guard entry != desired else { return entry }
            if app == .claudeCode, case .owned = entry {
                // Claude rejects add when the name already exists in the selected scope.
                let result = try removeOwnedEntry(target: target, executable: executable, keeping: desired)
                guard result == .absent else { return result }
            }
            return try add(url: url, desired: desired, target: target, executable: executable)
        }
    }

    // The official clients provide no conditional mutation. Recheck immediately before each command,
    // but a concurrent edit by another client can still land between that read and the command.
    private func removeOwnedEntry(
        target: AgentRegistrationTarget, executable: String, keeping: RegistrationEntry? = nil
    ) throws(FailureReason) -> RegistrationEntry {
        let latest = try read(target: target, executable: executable)
        guard case .owned = latest, latest != keeping else { return latest }
        return try mutate(removeArguments, success: .absent, target: target, executable: executable)
    }

    private func add(
        url: String, desired: RegistrationEntry, target: AgentRegistrationTarget, executable: String
    ) throws(FailureReason) -> RegistrationEntry {
        let latest = try read(target: target, executable: executable)
        guard latest != .conflict, latest != .antigravityManualSetup, latest != desired else { return latest }
        if app == .claudeCode, latest != .absent {
            throw .transient("The Claude registration changed. Try connecting again.")
        }
        let result = try mutate(addArguments(url: url), success: desired, target: target, executable: executable)
        if result == desired, case .owned(_, false) = latest {
            let verified = try read(target: target, executable: executable)
            guard verified == desired else { throw .transient("Couldn’t re-enable the agent registration.") }
        }
        return result
    }

    private func read(target: AgentRegistrationTarget, executable: String) throws(FailureReason) -> RegistrationEntry {
        switch app {
        case .antigravity:
            guard !target.requiresT3Setup else { return .antigravityManualSetup }
            return try readConfig(regularConfigFile(target.openAntigravityConfig()))
        case .claudeCode, .geminiCLI:
            return try readConfig(target.activeConfigFile())
        case .codex:
            let reply = try run(["mcp", "get", "pacemark", "--json"], target: target, executable: executable)
            if reply.exitCode == 1, reply.codexEntryMissing { return .absent }
            guard reply.exitCode == 0 else { throw .transient("Couldn’t read the agent registration.") }
            guard let record = try? JSONDecoder().decode(CodexRegistration.self, from: reply.output),
                  record.name == "pacemark" else { throw unreadableStatus }
            return RegistrationEntry(presentURL: record.transport?.url, enabled: record.enabled ?? true)
        case .grokBuild, .copilotCLI:
            let reply = try run(["mcp", "list", "--json"], target: target, executable: executable)
            guard reply.exitCode == 0 else { throw .transient("Couldn’t read the agent registration.") }
            guard let records = try? JSONDecoder().decode([ListedRegistration].self, from: reply.output) else {
                throw unreadableStatus
            }
            let named = records.filter { $0.name == "pacemark" }
            let grokScopes = ["user", "project", "local"]
            if app == .grokBuild, named.contains(where: { !grokScopes.contains($0.scope ?? "") }) { return .conflict }
            let matches = named.filter { app != .grokBuild || $0.scope == "user" }
            guard let record = matches.first else { return .absent }
            guard matches.count == 1 else { return .conflict }
            return RegistrationEntry(presentURL: record.url, enabled: record.enabled ?? true)
        }
    }

    private var unreadableStatus: FailureReason { AgentRegistrationTarget.unreadableConfig }

    private func readConfig(_ configFile: URL) throws(FailureReason) -> RegistrationEntry {
        let resolved = configFile.resolvingSymlinksInPath()
        if app == .claudeCode {
            let allowed = configFile.deletingLastPathComponent().resolvingSymlinksInPath()
                .appendingPathComponent(configFile.lastPathComponent)
            guard resolved.path == allowed.path else { return .conflict }
        }
        let descriptor = open(resolved.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if descriptor < 0, errno == ENOENT { return .absent }
        if descriptor < 0, errno == ELOOP, app == .claudeCode { return .conflict }
        return try readConfig(regularConfigFile(descriptor))
    }

    private func regularConfigFile(_ descriptor: Int32?) throws(FailureReason) -> FileHandle? {
        guard let descriptor else { return nil }
        guard descriptor >= 0 else { throw unreadableStatus }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw unreadableStatus }
        return file
    }

    private func readConfig(_ file: FileHandle?) throws(FailureReason) -> RegistrationEntry {
        guard let file else { return .absent }
        do {
            guard let data = try file.readToEnd() else { throw unreadableStatus }
            let config = try JSONDecoder().decode(MCPConfig.self, from: data)
            guard config.hasPacemark else { return .absent }
            return RegistrationEntry(presentURL: config.server?.url(for: app))
        } catch {
            throw unreadableStatus
        }
    }

    private func mutate(_ arguments: [String], success: RegistrationEntry, target: AgentRegistrationTarget,
                        executable: String) throws(FailureReason) -> RegistrationEntry {
        if case .connect(_, let mayWrite) = action, !mayWrite(target) { return .aborted }
        if app == .antigravity {
            let latest = try read(target: target, executable: executable)
            if latest == .conflict || latest == .antigravityManualSetup || latest == success { return latest }
            // agy opens the path itself, so a concurrent edit can still land between this read and its open.
        }
        let result = try run(arguments, target: target, executable: executable)
        guard result.exitCode == 0 else { throw .transient("Couldn’t change the agent registration.") }
        return success
    }

    private func run(
        _ arguments: [String], target: AgentRegistrationTarget, executable: String
    ) throws(FailureReason) -> AgentCLIResult {
        try runner.run(executable: executable, arguments: arguments, environment: target.environment, timeout: 15).get()
    }

    private func addArguments(url: String) -> [String] {
        switch app {
        case .claudeCode, .grokBuild: ["mcp", "add", "--transport", "http", "--scope", "user", "pacemark", url]
        case .codex: ["mcp", "add", "pacemark", "--url", url]
        case .antigravity: ["mcp", "add", "pacemark", url]
        case .geminiCLI: ["mcp", "add", "--scope", "user", "--transport", "http", "pacemark", url]
        case .copilotCLI: ["mcp", "add", "--transport", "http", "pacemark", url]
        }
    }

    private var removeArguments: [String] {
        switch app {
        case .claudeCode, .grokBuild, .geminiCLI: ["mcp", "remove", "--scope", "user", "pacemark"]
        case .codex, .antigravity, .copilotCLI: ["mcp", "remove", "pacemark"]
        }
    }
}

private struct MCPConfig: Decodable {
    let hasPacemark: Bool
    let server: ServerAddress?

    private enum Root: String, CodingKey { case mcpServers }
    private enum Servers: String, CodingKey { case pacemark }

    init(from decoder: any Decoder) throws {
        let root = try decoder.container(keyedBy: Root.self)
        guard root.contains(.mcpServers) else {
            hasPacemark = false
            server = nil
            return
        }
        let servers = try root.nestedContainer(keyedBy: Servers.self, forKey: .mcpServers)
        hasPacemark = servers.contains(.pacemark)
        server = try? servers.decode(ServerAddress.self, forKey: .pacemark)
    }
}

private struct ServerAddress: Decodable {
    let url: String?
    let serverUrl: String?
    let httpUrl: String?

    func url(for app: AgentAppID) -> String? {
        switch app {
        case .antigravity: serverUrl
        case .geminiCLI: httpUrl ?? url
        default: url
        }
    }
}

private struct CodexRegistration: Decodable {
    let name: String
    let transport: ServerAddress?
    let enabled: Bool?
}

private struct ListedRegistration: Decodable {
    let name: String
    let scope: String?
    let url: String?
    let enabled: Bool?
}
