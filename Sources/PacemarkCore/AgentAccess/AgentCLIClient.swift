import Darwin
import Foundation

/// Implements `pacemark pace` using only the local app’s published MCP endpoint.
public enum AgentCLIClient {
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

    private static let usage = "Run pacemark pace --json [--provider <id>] or pacemark pace --help."
    private static let unavailable = "Pacemark isn’t running, or agent access is off. Turn it on in Pacemark Settings › Agents."
    private static let protocolError = "Pacemark returned an invalid agent access response."
    private static let protocolVersion = MCPVersion.supported[0]

    /// Takes the arguments after `pace`. Does not start the app.
    public static func run(arguments: [String], runtimeFile: AgentAccessRuntimeFile, clientVersion: String) async -> Output {
        if arguments == ["--help"] {
            return Output(EX_OK, stdout: Data((usage + "\n").utf8))
        }
        guard let options = Options(arguments) else { return Output(EX_USAGE, stderr: usage) }
        guard let endpoint = runtimeFile.read(), kill(endpoint.pid, 0) == 0 || errno == EPERM else {
            return Output(EX_UNAVAILABLE, stderr: unavailable)
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 5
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
            ], to: endpoint.url, using: session)
            let info = try result(from: initialized, id: "initialize")
            guard let version = info["protocolVersion"] as? String, MCPVersion.supported.contains(version) else {
                throw ProtocolError.invalidResponse
            }

            _ = try await post(["jsonrpc": "2.0", "method": "notifications/initialized"],
                               to: endpoint.url, using: session, version: version)

            let providerArguments = options.provider.map { ["provider": $0] } ?? [:]
            let called = try await post([
                "jsonrpc": "2.0", "id": "get_pace", "method": "tools/call",
                "params": ["name": "get_pace", "arguments": providerArguments],
            ], to: endpoint.url, using: session, version: version)
            let tool = try result(from: called, id: "get_pace", provider: options.provider)
            if tool["isError"] as? Bool == true {
                let content = tool["content"] as? [[String: Any]] ?? []
                let message = content.filter { $0["type"] as? String == "text" }
                    .compactMap { $0["text"] as? String }.filter { !$0.isEmpty }.joined(separator: "\n")
                return Output(EX_SOFTWARE, stderr: message.isEmpty ? protocolError : message)
            }
            guard let structured = tool["structuredContent"] as? [String: Any] else {
                throw ProtocolError.invalidResponse
            }
            var json = try JSONSerialization.data(withJSONObject: structured, options: [.prettyPrinted, .sortedKeys])
            json.append(0x0a)
            return Output(EX_OK, stdout: json)
        } catch let error as URLError where error.code == .cannotConnectToHost {
            return Output(EX_UNAVAILABLE, stderr: unavailable)
        } catch let ProtocolError.remote(message, badProvider) {
            return Output(badProvider ? EX_USAGE : EX_SOFTWARE, stderr: message)
        } catch {
            return Output(EX_SOFTWARE, stderr: protocolError)
        }
    }

    private static func post(
        _ message: [String: Any], to url: URL, using session: URLSession, version: String? = nil
    ) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: message)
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

    enum ProtocolError: Error, Equatable {
        case invalidResponse
        case remote(String, badProvider: Bool)
    }

    static func result(from data: Data, id: String, provider: String? = nil) throws -> [String: Any] {
        guard let response = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              response["jsonrpc"] as? String == "2.0", response["id"] as? String == id else {
            throw ProtocolError.invalidResponse
        }
        if let error = response["error"] as? [String: Any], response["result"] == nil,
           let code = error["code"] as? Int, let message = error["message"] as? String, !message.isEmpty {
            let badProvider = provider != nil && code == -32602 && message.lowercased().contains("provider")
            throw ProtocolError.remote(message, badProvider: badProvider)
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
                    guard let value = flags.next(), !value.isEmpty, !value.hasPrefix("-") else { return nil }
                    provider = value
                default:
                    return nil
                }
            }
            guard hasJSON else { return nil }
        }
    }
}
