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
                structuredContent: Data(#"{"accounts":[{"provider":"codex","used_pct":64}]}"#.utf8),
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
        #expect(accounts.first?["used_pct"] as? Int == 64)
    }

    @Test func missingRuntimeFileIsUnavailable() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        expectUnavailable(await fixture.run())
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

    @Test func invalidParamsIdentifiesAnExplicitBadProvider() {
        let reply = Data(#"{"jsonrpc":"2.0","id":"get_pace","error":{"code":-32602,"message":"Unknown provider"}}"#.utf8)
        #expect(throws: AgentCLIClient.ProtocolError.remote("Unknown provider", badProvider: true)) {
            try AgentCLIClient.result(from: reply, id: "get_pace", provider: "invalid")
        }
        #expect(throws: AgentCLIClient.ProtocolError.remote("Unknown provider", badProvider: false)) {
            try AgentCLIClient.result(from: reply, id: "get_pace")
        }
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

        func remove() {
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
