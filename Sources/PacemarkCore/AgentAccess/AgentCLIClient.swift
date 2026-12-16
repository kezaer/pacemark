import Darwin
import Foundation

/// Runs agent commands against the local app’s published endpoint.
public enum AgentCLIClient {
    public enum Command: String, Sendable { case pace, update }

    public struct Output: Sendable {
        public let exitCode: Int32
        public let stdout: Data?
        public let stderr: String?

        fileprivate init(_ exitCode: Int32, stdout: Data? = nil, stderr: String? = nil) {
            self.exitCode = exitCode
            self.stdout = stdout
            self.stderr = stderr
        }
    }

    private static let paceUsage = "Run pacemark pace --json [--provider <id>] or pacemark pace --help."
    private static let updateUsage = "Run pacemark update or pacemark update --check [--json]."
    private static let unavailable = "Pacemark isn’t running, or agent access is off. Turn it on in Pacemark Settings › Agents."
    private static let protocolError = "Pacemark returned an invalid agent access response."
    private static let protocolVersion = MCPVersion.supported[0]

    /// Takes the arguments after the subcommand. Does not start the app.
    public static func run(
        command: Command = .pace, arguments: [String], runtimeFile: AgentAccessRuntimeFile, clientVersion: String,
        isolated: Bool = false
    ) async -> Output {
        await run(command: command, arguments: arguments, runtimeFile: runtimeFile, clientVersion: clientVersion,
                  isolated: isolated, configuration: .ephemeral)
    }

    static func run(
        command: Command = .pace, arguments: [String], runtimeFile: AgentAccessRuntimeFile, clientVersion: String,
        isolated: Bool = false, configuration: URLSessionConfiguration,
        exchange: (@Sendable (Data) async -> Data?)? = nil
    ) async -> Output {
        let usage = command == .pace ? paceUsage : updateUsage
        if arguments == ["--help"] {
            return Output(EX_OK, stdout: Data((usage + "\n").utf8))
        }
        guard !isolated else { return Output(EX_SOFTWARE, stderr: AgentUpdateTool.demoError) }
        let method: String
        let id: String
        let parameters: [String: Any]
        switch command {
        case .pace:
            guard let options = Options(arguments) else { return Output(EX_USAGE, stderr: usage) }
            method = "tools/call"
            id = AgentPaceTool.name
            parameters = ["name": id, "arguments": options.provider.map { ["provider": $0] } ?? [:]]
        case .update:
            switch arguments {
            case []:
                method = AgentUpdateTool.openPromptMethod
                id = method
                parameters = [:]
            case ["--check"], ["--check", "--json"], ["--json", "--check"]:
                method = "tools/call"
                id = AgentUpdateTool.name
                parameters = ["name": id, "arguments": [String: String]()]
            default:
                return Output(EX_USAGE, stderr: usage)
            }
        }
        guard let endpoint = runtimeFile.read(), kill(endpoint.pid, 0) == 0 || errno == EPERM else {
            return Output(EX_UNAVAILABLE, stderr: unavailable)
        }

        // Leave enough time for the app to report its own bounded feed timeout.
        let timeout: TimeInterval = id == AgentUpdateTool.name ? 15 : 5
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.connectionProxyDictionary = [:]
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration, delegate: RedirectBlocker(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        do {
            let initialized = try await post([
                "jsonrpc": "2.0", "id": "initialize", "method": "initialize",
                "params": [
                    "protocolVersion": protocolVersion,
                    "capabilities": [String: String](),
                    "clientInfo": ["name": "pacemark-cli", "version": clientVersion],
                ],
            ], to: endpoint.url, using: session, exchange: exchange)
            let info = try result(from: initialized, id: "initialize")
            let serverInfo = info["serverInfo"] as? [String: Any]
            guard serverInfo?["name"] as? String == "pacemark" else {
                return Output(EX_UNAVAILABLE, stderr: unavailable)
            }
            guard let version = info["protocolVersion"] as? String, MCPVersion.supported.contains(version) else {
                throw ProtocolError.invalidResponse
            }

            _ = try await post(["jsonrpc": "2.0", "method": "notifications/initialized"],
                               to: endpoint.url, using: session, exchange: exchange, version: version)

            let called = try await post([
                "jsonrpc": "2.0", "id": id, "method": method, "params": parameters,
            ], to: endpoint.url, using: session, exchange: exchange, version: version, timeout: timeout)
            let reply = try result(from: called, id: id)
            if reply["isError"] as? Bool == true {
                let content = reply["content"] as? [[String: Any]] ?? []
                let message = content.filter { $0["type"] as? String == "text" }
                    .compactMap { $0["text"] as? String }.filter { !$0.isEmpty }.joined(separator: "\n")
                return Output(EX_SOFTWARE, stderr: message.isEmpty ? protocolError : message)
            }
            let response: [String: Any]
            if method == "tools/call" {
                response = try JSONDecoder().decode(ToolReply.self, from: called).result.structuredContent.mapValues(\.value)
                if command == .update, !arguments.contains("--json"), let message = response["message"] as? String {
                    return Output(EX_OK, stdout: Data((message + "\n").utf8))
                }
            } else {
                response = reply
            }
            var json = try JSONSerialization.data(withJSONObject: response, options: [.prettyPrinted, .sortedKeys])
            json.append(0x0a)
            return Output(EX_OK, stdout: json)
        } catch let error as URLError where error.code == .cannotConnectToHost {
            return Output(EX_UNAVAILABLE, stderr: unavailable)
        } catch let ProtocolError.remote(message) {
            return Output(EX_SOFTWARE, stderr: message)
        } catch {
            return Output(EX_SOFTWARE, stderr: protocolError)
        }
    }

    private static func post(
        _ message: [String: Any], to url: URL, using session: URLSession,
        exchange: (@Sendable (Data) async -> Data?)?, version: String? = nil,
        timeout: TimeInterval = 5
    ) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        let body = try JSONSerialization.data(withJSONObject: message)
        if let exchange {
            let reply = await exchange(body)
            guard (reply == nil) == (message["id"] == nil) else { throw ProtocolError.invalidResponse }
            return reply ?? Data()
        }
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        if message["id"] == nil {
            guard status == 202, data.isEmpty else { throw ProtocolError.invalidResponse }
        } else {
            guard status == 200 else { throw ProtocolError.invalidResponse }
        }
        return data
    }

    private enum ProtocolError: Error {
        case invalidResponse
        case remote(String)
    }

    private struct ToolReply: Decodable {
        struct Result: Decodable {
            let structuredContent: [String: MCPJSONValue]
        }

        let result: Result
    }

    private static func result(from data: Data, id: String) throws -> [String: Any] {
        guard let response = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              response["jsonrpc"] as? String == "2.0", response["id"] as? String == id else {
            throw ProtocolError.invalidResponse
        }
        if let error = response["error"] as? [String: Any], response["result"] == nil,
           error["code"] is Int, let message = error["message"] as? String, !message.isEmpty {
            throw ProtocolError.remote(message)
        }
        guard response["error"] == nil, let result = response["result"] as? [String: Any] else {
            throw ProtocolError.invalidResponse
        }
        return result
    }

    private struct Options {
        var provider: String?

        init?(_ arguments: [String]) {
            var hasJSON = false
            var flags = arguments.makeIterator()
            while let flag = flags.next() {
                switch flag {
                case "--json" where !hasJSON:
                    hasJSON = true
                case "--provider" where provider == nil:
                    guard let value = flags.next(), AgentPaceTool.supportedProviders.contains(ProviderID(value)) else {
                        return nil
                    }
                    provider = value
                default:
                    return nil
                }
            }
            guard hasJSON else { return nil }
        }
    }
}
