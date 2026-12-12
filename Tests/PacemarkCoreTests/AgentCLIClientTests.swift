import Darwin
import Foundation
import Testing
@testable import PacemarkCore

@Suite struct AgentCLIClientTests {
    @Test(arguments: [nil, "codex"] as [String?])
    func printsStructuredContentAndForwardsProvider(_ provider: String?) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let server = makeServer { arguments in
            let expected = provider.map { ["provider": $0] } ?? [:]
            let decoded = try? JSONDecoder().decode([String: String].self, from: arguments)
            #expect(decoded == expected)
            return MCPToolResult(
                structuredContent: Data(#"{"accounts":[{"provider":"codex","main":{"pace":1.16,"used_pct":64}}]}"#.utf8),
                text: "Text fallback"
            )
        }
        defer { server.stop() }
        try await fixture.publish(server)

        let flags = provider.map { ["--provider", $0, "--json"] } ?? ["--json"]
        let output = await fixture.run(flags)
        #expect(output.exitCode == 0)
        #expect(output.stderr == nil)
        let data = try #require(output.stdout)
        #expect(data.last == 0x0a)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let accounts = try #require(json["accounts"] as? [[String: Any]])
        #expect(accounts.count == 1)
        #expect(accounts.first?["provider"] as? String == "codex")
        let main = try #require(accounts.first?["main"] as? [String: Any])
        #expect(main["used_pct"] as? Int == 64)
        #expect(String(decoding: data, as: UTF8.self).contains(#""pace" : 1.16,"#))
    }

    @Test func missingRuntimeFileIsUnavailable() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        expectUnavailable(await fixture.run())
    }

    @Test func printsUnreadableDiagnosticsAndAppVersion() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let server = makeServer { _ in
            let report = #"{"accounts":[{"provider":"grok","account":"default","home":"~/.grok","unreadable":"unavailable","detail":{"code":"grok_update_required","message":"Update the Grok Build CLI.","last_attempt_at":"2027-01-15T08:00:00Z"}}],"pacemark":{"version":"1.5.16","build":"161"}}"#
            return MCPToolResult(structuredContent: Data(report.utf8), text: "Text fallback")
        }
        defer { server.stop() }
        try await fixture.publish(server)

        let output = await fixture.run()
        #expect(output.exitCode == 0)
        let data = try #require(output.stdout)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["pacemark"] as? [String: String] == ["version": "1.5.16", "build": "161"])
        let accounts = try #require(json["accounts"] as? [[String: Any]])
        #expect(accounts.first?["unreadable"] as? String == "unavailable")
        #expect(accounts.first?["detail"] as? [String: String] == [
            "code": "grok_update_required", "message": "Update the Grok Build CLI.",
            "last_attempt_at": "2027-01-15T08:00:00Z",
        ])
    }

    @Test func invalidRuntimeFileIsUnavailable() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try Data("{}".utf8).write(to: fixture.directory.appendingPathComponent("agent-access.json"))
        expectUnavailable(await fixture.run())
    }

    @Test func deadPIDIsUnavailableEvenWithAListener() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let server = makeServer { _ in
            Issue.record("Called a listener from a stale runtime record")
            return MCPToolResult(structuredContent: Data(#"{"accounts":[]}"#.utf8), text: "")
        }
        defer { server.stop() }
        try await fixture.publish(server, pid: .max)
        expectUnavailable(await fixture.run())
    }

    @Test func refusedConnectionIsUnavailableWithALivePID() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let server = AgentAccessServer(tools: [], serverVersion: "test", instructions: "")
        try await fixture.publish(server)
        server.stop()
        expectUnavailable(await fixture.run())
    }

    @Test func refusesAnEndpointIdentifyingAsAnotherMCPServer() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let endpoint = try #require(URL(string: "http://127.0.0.1:47231/mcp"))
        try fixture.runtimeFile.write(url: endpoint, pid: getpid())
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UnrelatedMCPServer.self]

        let output = await AgentCLIClient.run(
            arguments: ["--json"], runtimeFile: fixture.runtimeFile, clientVersion: "fixture",
            configuration: configuration
        )
        expectUnavailable(output)
    }

    @Test func toolErrorPrintsTextAndExits70() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let server = makeServer { _ in
            MCPToolResult(text: "Usage readings are unavailable.", isError: true)
        }
        defer { server.stop() }
        try await fixture.publish(server)

        let output = await fixture.run(["--json", "--provider", "codex"])
        #expect(output.exitCode == 70)
        #expect(output.stdout == nil)
        #expect(output.stderr == "Usage readings are unavailable.")
    }

    @Test func missingToolIsAProtocolErrorEvenWithAProviderFlag() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let server = AgentAccessServer(tools: [], serverVersion: "test", instructions: "")
        defer { server.stop() }
        try await fixture.publish(server)

        let output = await fixture.run(["--json", "--provider", "codex"])
        #expect(output.exitCode == 70)
        #expect(output.stdout == nil)
        #expect(output.stderr == "Unknown tool")
    }

    @Test(arguments: [false, true])
    func unknownProviderExits64WhetherOrNotTheAppIsRunning(_ appIsRunning: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let server = makeServer { _ in
            Issue.record("The CLI sent an invalid provider to the server")
            return MCPToolResult(text: "Unknown provider", isError: true)
        }
        defer { server.stop() }
        if appIsRunning { try await fixture.publish(server) }

        let output = await fixture.run(["--json", "--provider", "typo"])
        #expect(output.exitCode == 64)
        #expect(output.stdout == nil)
        #expect(output.stderr?.contains("pacemark pace --json") == true)
    }

    @Test(arguments: [[], ["--provider", "codex"], ["--json", "--provider"], ["--json", "--bogus"],
                      ["--json", "--json"], ["--provider", "--json"],
                      ["--json", "--provider", "codex", "--provider", "claude"]])
    func badUsageExits64(_ arguments: [String]) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let output = await fixture.run(arguments)
        #expect(output.exitCode == 64)
        #expect(output.stdout == nil)
        #expect(output.stderr?.contains("pacemark pace --json") == true)
    }

    @Test func helpPrintsUsageWithoutAListener() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let output = await fixture.run(["--help"])
        #expect(output.exitCode == 0)
        #expect(output.stderr == nil)
        let data = try #require(output.stdout)
        #expect(String(decoding: data, as: UTF8.self).contains("pacemark pace --json [--provider <id>]"))
    }

    @Test func updateCheckAndPromptUseSeparateRequests() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.runtimeFile.write(url: #require(URL(string: "http://127.0.0.1:47231/mcp")), pid: getpid())
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UpdateEndpoint.self]

        let check = await fixture.update(["--check", "--json"], configuration: configuration)
        #expect(check.exitCode == EX_OK)
        let checkBody = try #require(check.stdout)
        #expect(NSDictionary(dictionary: try Self.object(checkBody)) ==
                NSDictionary(dictionary: try Self.object(UpdateEndpoint.report)))
        let text = await fixture.update(["--check"], configuration: configuration)
        #expect(text.exitCode == EX_OK)
        #expect(text.stdout == Data("Pacemark 1.5.11 is available.\n".utf8))

        let prompt = await fixture.update([], configuration: configuration)
        #expect(prompt.exitCode == EX_OK)
        let promptBody = try Self.object(#require(prompt.stdout))
        #expect(promptBody.count == 2)
        #expect(promptBody["opened"] as? Bool == true)
        #expect(promptBody["message"] as? String == "Pacemark's update window is open; the user confirms the install.")

        try fixture.runtimeFile.write(url: #require(URL(string: "http://127.0.0.1:47232/mcp")), pid: getpid())
        let failure = await fixture.update(["--check", "--json"], configuration: configuration)
        #expect(failure.exitCode == EX_SOFTWARE)
        #expect(failure.stdout == nil)
        #expect(failure.stderr == UpdateEndpoint.failure)
    }

    @Test func updateUsageUnavailableAndDemoExitCodes() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        #expect(await fixture.update(["--install"]).exitCode == EX_USAGE)
        #expect(await fixture.update(["--json"]).exitCode == EX_USAGE)
        #expect(await fixture.update(["--help"]).exitCode == EX_OK)
        expectUnavailable(await fixture.update([]))
        expectUnavailable(await fixture.update(["--check"]))
        let demo = await fixture.update(["--check", "--json"], isolated: true)
        #expect(demo.exitCode == EX_SOFTWARE)
        #expect(demo.stderr == #"{"error":"demo_mode"}"#)
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func makeServer(call: @escaping @Sendable (Data) async -> MCPToolResult) -> AgentAccessServer {
        let tool = MCPToolHandler(name: "get_pace", description: "Fixture pace",
                                  inputSchema: Data(#"{"type":"object"}"#.utf8), call: call)
        return AgentAccessServer(tools: [tool], serverVersion: "test", instructions: "")
    }

    private func expectUnavailable(_ output: AgentCLIClient.Output) {
        #expect(output.exitCode == 69)
        #expect(output.stdout == nil)
        #expect(output.stderr == "Pacemark isn’t running, or agent access is off. Turn it on in Pacemark Settings › Agents.")
    }

    private struct Fixture {
        let directory: URL
        let runtimeFile: AgentAccessRuntimeFile

        init() throws {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("pacemark-agent-cli-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            runtimeFile = AgentAccessRuntimeFile(directory: directory)
        }

        func publish(_ server: AgentAccessServer, pid: pid_t = getpid()) async throws {
            let port = try await server.start(port: 0)
            let url = try #require(URL(string: "http://127.0.0.1:\(port)/mcp"))
            try runtimeFile.write(url: url, pid: pid)
        }

        func run(_ arguments: [String] = ["--json"]) async -> AgentCLIClient.Output {
            await AgentCLIClient.run(arguments: arguments, runtimeFile: runtimeFile, clientVersion: "fixture")
        }

        func update(
            _ arguments: [String], isolated: Bool = false, configuration: URLSessionConfiguration = .ephemeral
        ) async -> AgentCLIClient.Output {
            await AgentCLIClient.run(command: .update, arguments: arguments, runtimeFile: runtimeFile,
                                     clientVersion: "fixture", isolated: isolated, configuration: configuration)
        }

        func remove() {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private final class UpdateEndpoint: URLProtocol, @unchecked Sendable {
        static let report = Data(#"{"current":{"version":"1.5.10","build":"110"},"latest":{"version":"1.5.11","build":"111"},"update_available":true,"checked_at":"2026-12-12T00:00:00Z","message":"Pacemark 1.5.11 is available."}"#.utf8)
        static let failure = #"{"error":"check_failed","reason":"Feed unavailable."}"#

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url, let data = request.httpBody ?? readBodyStream() else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let tool = MCPToolHandler(name: "update", description: "", inputSchema: Data("{}".utf8)) { arguments in
                #expect(arguments == Data("{}".utf8))
                if url.port == 47232 { return MCPToolResult(text: Self.failure, isError: true) }
                return MCPToolResult(structuredContent: Self.report, text: "")
            }
            let messages = MCPMessages(tools: [tool], serverVersion: "test", instructions: "",
                                       openUpdatePrompt: { true })
            Task {
                let body = await messages.response(to: data)
                guard let response = HTTPURLResponse(url: url, statusCode: body == nil ? 202 : 200,
                                                     httpVersion: nil, headerFields: nil) else { return }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                if let body { client?.urlProtocol(self, didLoad: body) }
                client?.urlProtocolDidFinishLoading(self)
            }
        }

        private func readBodyStream() -> Data? {
            guard let stream = request.httpBodyStream else { return nil }
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 1024)
            var count = stream.read(&buffer, maxLength: buffer.count)
            while count > 0 {
                data.append(contentsOf: buffer.prefix(count))
                count = stream.read(&buffer, maxLength: buffer.count)
            }
            return count == 0 ? data : nil
        }

        override func stopLoading() {}
    }

    private final class UnrelatedMCPServer: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            #expect(request.value(forHTTPHeaderField: "MCP-Protocol-Version") == nil,
                    "A request after initialize reached the unrelated MCP server")
            guard let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                 headerFields: ["Content-Type": "application/json"]) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            let body = Data(#"{"jsonrpc":"2.0","id":"initialize","result":{"protocolVersion":"2025-11-25","capabilities":{},"serverInfo":{"name":"another-server","version":"1"}}}"#.utf8)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }
}
