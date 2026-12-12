import Foundation
import os

public enum GrokUsageTransport: String, Sendable, Equatable {
    case stdio
    case cli
    case http
}

public enum GrokUsageSourceResult: Sendable, Equatable {
    case payload(Data, transport: GrokUsageTransport)
    case methodUnavailable
    case cliNotFound
    case failure(FailureReason)
}

public protocol GrokUsageSource: Sendable {
    func fetchUsage() async -> GrokUsageSourceResult
}

/// Calls the official CLI's JSON-RPC extension. A missing billing method lets
/// the fallback source try the official CLI's usage subcommand.
public struct GrokACPUsageSource: GrokUsageSource {
    public let grokPath: String?
    public let workingDirectory: String
    public let environmentOverrides: [String: String]
    public let timeout: TimeInterval

    public init(
        grokPath: String? = GrokACPUsageSource.resolveGrokPath(),
        workingDirectory: String = FileManager.default.currentDirectoryPath,
        environmentOverrides: [String: String] = [:],
        timeout: TimeInterval = 8
    ) {
        self.grokPath = grokPath
        self.workingDirectory = workingDirectory
        self.environmentOverrides = environmentOverrides
        self.timeout = timeout
    }

    public static func resolveGrokPath() -> String? {
        CLIExecutableResolver.resolve(
            named: "grok",
            fallbackPaths: fallbackPaths
        )
    }

    static var fallbackPaths: [String] {
        [
            "\(NSHomeDirectory())/.local/bin/grok",
            "\(NSHomeDirectory())/.grok/bin/grok",
            "/opt/homebrew/bin/grok",
            "/usr/local/bin/grok",
        ]
    }

    public func fetchUsage() async -> GrokUsageSourceResult {
        guard let grokPath, FileManager.default.isExecutableFile(atPath: grokPath) else {
            return .cliNotFound
        }
        return await withCheckedContinuation { continuation in
            Thread.detachNewThread { [environmentOverrides] in
                continuation.resume(returning: Self.runBlocking(
                    grokPath: grokPath,
                    workingDirectory: workingDirectory,
                    environmentOverrides: environmentOverrides,
                    timeout: timeout
                ))
            }
        }
    }

    private static func runBlocking(
        grokPath: String,
        workingDirectory: String,
        environmentOverrides: [String: String],
        timeout: TimeInterval
    ) -> GrokUsageSourceResult {
        let environment = environment(
            inherited: ProcessInfo.processInfo.environment,
            overrides: environmentOverrides,
            loginPath: CLIExecutableResolver.resolveLoginPath(
                fallback: "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
            )
        )
        guard let process = StdioChildProcess.spawn(
            path: grokPath,
            arguments: [grokPath, "agent", "stdio"],
            environment: environment,
            workingDirectory: workingDirectory
        ) else { return .failure(.transient("Couldn’t start Grok usage probe")) }
        defer { process.terminate() }

        let deadline = Date().addingTimeInterval(timeout)
        var buffer = Data()
        let initialize: [String: Any] = [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": [
                "protocolVersion": 1,
                "clientCapabilities": [
                    "fs": ["readTextFile": false, "writeTextFile": false],
                    "terminal": false,
                ],
                "_meta": [
                    "startupHints": [
                        "nonInteractive": true,
                        "skipGitStatus": true,
                        "skipProjectLayout": true,
                    ],
                    "clientType": "pacemark",
                    "clientVersion": "1",
                ],
            ],
        ]
        guard writeJSONLine(initialize, to: process),
              let initializeResponse = readResponse(id: 1, from: process, buffer: &buffer, deadline: deadline),
              initializeResponse["result"] != nil
        else { return .failure(.transient("Couldn’t initialize Grok usage probe")) }

        let billing: [String: Any] = [
            "jsonrpc": "2.0", "id": 2, "method": "x.ai/billing", "params": [:],
        ]
        guard writeJSONLine(billing, to: process),
              let response = readResponse(id: 2, from: process, buffer: &buffer, deadline: deadline)
        else { return .failure(.transient("Couldn’t read Grok usage")) }

        if let error = response["error"] as? [String: Any],
           (error["code"] as? NSNumber)?.intValue == -32601 {
            return .methodUnavailable
        }
        guard let rawResult = response["result"], !(rawResult is NSNull),
              JSONSerialization.isValidJSONObject(rawResult),
              let data = try? JSONSerialization.data(withJSONObject: rawResult)
        else { return .failure(.transient("Couldn’t read Grok usage")) }
        return .payload(data, transport: .stdio)
    }

    private static func writeJSONLine(_ object: [String: Any], to process: StdioChildProcess) -> Bool {
        guard var data = try? JSONSerialization.data(withJSONObject: object) else { return false }
        data.append(0x0A)
        return process.writeWithoutBlocking(data)
    }

    private static func readResponse(
        id: Int,
        from process: StdioChildProcess,
        buffer: inout Data,
        deadline: Date
    ) -> [String: Any]? {
        while Date() < deadline {
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[..<newline]
                buffer.removeSubrange(...newline)
                guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
                else { continue }
                if (object["id"] as? NSNumber)?.intValue == id { return object }
            }
            guard process.readOutput(into: &buffer, deadline: deadline) else { return nil }
        }
        return nil
    }

    static func environment(
        inherited: [String: String],
        overrides: [String: String],
        loginPath: String
    ) -> [String: String] {
        var result = inherited
        // The built-in account always means the official CLI default. A custom value
        // inherited from a Terminal launch must not silently select another account.
        if overrides["GROK_HOME"] == nil { result.removeValue(forKey: "GROK_HOME") }
        overrides.forEach { result[$0.key] = $0.value }
        result.removeValue(forKey: "CURSOR_API_KEY")
        result.removeValue(forKey: "CURSOR_API_ENDPOINT")
        result.removeValue(forKey: "GROK_API_KEY")
        result.removeValue(forKey: "XAI_API_KEY")
        result["PATH"] = loginPath
        return result
    }
}

/// Unified Grok Build exposes its own plan usage command even when ACP billing is absent.
public struct GrokCLIUsageSource: GrokUsageSource, GrokAccountStatusReading {
    /// `grok usage` asks Grok's background service for the plan limit, which starts
    /// that service when it isn't running. Measured at 5–10 s on Grok Build 2.0.5, so
    /// it gets a longer limit than the quick `help` and `whoami` checks.
    public static let defaultUsageTimeout: TimeInterval = 30

    private let configuration: GrokACPUsageSource
    private let usageTimeout: TimeInterval
    private let legacyBilling: (any GrokUsageSource)?

    public init(configuration: GrokACPUsageSource, usageTimeout: TimeInterval = Self.defaultUsageTimeout) {
        self.init(configuration: configuration, usageTimeout: usageTimeout, legacyBilling: nil)
    }

    init(
        configuration: GrokACPUsageSource, usageTimeout: TimeInterval = Self.defaultUsageTimeout,
        legacyBilling: (any GrokUsageSource)?
    ) {
        self.configuration = configuration
        self.usageTimeout = usageTimeout
        self.legacyBilling = legacyBilling
    }

    public static func resolveAgentPath() -> String? {
        CLIExecutableResolver.resolve(named: "agent", fallbackPaths: [
            "\(NSHomeDirectory())/.local/bin/agent", "/opt/homebrew/bin/agent", "/usr/local/bin/agent",
        ])
    }

    public func fetchUsage() async -> GrokUsageSourceResult {
        guard let path = configuration.grokPath, FileManager.default.isExecutableFile(atPath: path) else {
            return .cliNotFound
        }
        if let result = await CLIProcessThread.run({ fetchBlocking(path: path) }) { return result }
        return await legacyBilling?.fetchUsage() ?? .failure(.providerSetup(.grokTransientCapture))
    }

    /// Nil means the configured legacy read may run following a known diagnostic.
    private func fetchBlocking(path: String) -> GrokUsageSourceResult? {
        let environment = commandEnvironment()
        let failed = GrokUsageSourceResult.failure(.providerSetup(.grokTransientCapture))
        // Prove the subcommand and flag exist before running anything that an older
        // Grok CLI might interpret as a prompt. `help` itself cannot start a turn.
        let watchError = legacyBilling != nil
        guard let help = run(path, ["help", "usage"], environment: environment, watchError: watchError)
        else { return failed }
        if help.exitCode == 2 {
            if watchError, [help.data, help.diagnostic].contains(where: Self.usageCommandUnrecognized) { return nil }
            return .methodUnavailable
        }
        guard help.exitCode == 0 else { return failed }
        guard String(decoding: help.data, as: UTF8.self).split(whereSeparator: \.isNewline).contains(where: {
            $0.split(whereSeparator: \.isWhitespace).first == "--json"
        }) else { return .methodUnavailable }

        guard let usage = run(path, ["usage", "--json"], environment: environment,
                              within: usageTimeout, watchError: watchError) else { return failed }
        if usage.exitCode == 0 { return .payload(usage.data, transport: .cli) }
        if watchError, usage.exitCode == 1, Self.normalizedDiagnostic(usage.diagnostic).contains(
            "grok usage can't show your plan's usage here yet. Run /usage inside grok instead."
        ) { return nil }

        return failed
    }

    private static func normalizedDiagnostic(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self).replacingOccurrences(of: "`", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func usageCommandUnrecognized(_ data: Data) -> Bool {
        String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).contains { line in
            normalizedDiagnostic(Data(line.utf8)).wholeMatch(
                of: /(?i)(?:error: )?unrecognized subcommand (?:'usage'|"usage"|usage)/
            ) != nil
        }
    }

    public func readAccountStatus() async -> GrokAccountStatus {
        guard let path = configuration.grokPath, FileManager.default.isExecutableFile(atPath: path) else {
            return .unavailable
        }
        return await CLIProcessThread.run {
            let environment = commandEnvironment()
            // Gate account status too: an unknown command can become a prompt.
            guard let help = run(path, ["help", "whoami"], environment: environment) else { return .unreadable }
            if help.exitCode == 2 { return .unavailable }
            guard help.exitCode == 0 else { return .unreadable }
            guard String(decoding: help.data, as: UTF8.self).split(whereSeparator: \.isNewline).contains(where: {
                $0.split(whereSeparator: \.isWhitespace).first == "--format"
            }) else { return .unavailable }

            guard let reply = run(path, ["whoami", "--format", "json"], environment: environment),
                  let account = try? JSONDecoder().decode(GrokCLIAuthStatusDTO.self, from: reply.data)
            else { return .unreadable }
            switch (account.status, account.isAuthenticated) {
            case ("unauthenticated", false) where reply.exitCode == 0 || reply.exitCode == 1:
                return .signedOut
            case ("authenticated", true) where reply.exitCode == 0:
                return .signedIn(email: account.email, userID: account.userID)
            default: return .unreadable
            }
        }
    }

    private func commandEnvironment() -> [String: String] {
        GrokACPUsageSource.environment(
            inherited: ProcessInfo.processInfo.environment,
            overrides: configuration.environmentOverrides,
            loginPath: CLIExecutableResolver.resolveLoginPath(
                fallback: "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
            )
        )
    }

    private func run(
        _ path: String, _ arguments: [String], environment: [String: String],
        within timeout: TimeInterval? = nil, watchError: Bool = false
    ) -> (data: Data, exitCode: Int32, diagnostic: Data)? {
        guard let process = StdioChildProcess.spawn(
            path: path, arguments: [path] + arguments, environment: environment,
            workingDirectory: configuration.workingDirectory, stdin: .nullDevice,
            stderr: watchError ? .watch : .discard
        ) else { return nil }
        defer { process.terminate() }
        let seconds = timeout ?? configuration.timeout
        let stderr = OSAllocatedUnfairLock(initialState: Data())
        let reader = DispatchGroup()
        if watchError {
            // Drain concurrently so diagnostics can't block the existing stdout capture.
            let deadline = Date().addingTimeInterval(seconds)
            DispatchQueue.global().async(group: reader) {
                process.drainError(until: deadline) { chunk in
                    stderr.withLock { $0.append(chunk.prefix(16_384 - $0.count)) }
                    return true
                }
            }
        }
        let output = process.collectOutput(within: seconds)
        reader.wait()
        guard !output.timedOut, let exitCode = process.exitCode(within: 0) else { return nil }
        return (output.data, exitCode, stderr.withLock { $0 })
    }
}

/// Tries the official-client ACP extension first and falls back only when the released
/// CLI reports that the method does not exist. Other failures stay visible instead of
/// silently changing transport and obscuring a broken primary path.
public struct GrokFallbackUsageSource: GrokUsageSource {
    private let primary: any GrokUsageSource
    private let fallback: any GrokUsageSource

    public init(primary: any GrokUsageSource, fallback: any GrokUsageSource) {
        self.primary = primary
        self.fallback = fallback
    }

    public func fetchUsage() async -> GrokUsageSourceResult {
        let result = await primary.fetchUsage()
        if result == .methodUnavailable { return await fallback.fetchUsage() }
        return result
    }
}
