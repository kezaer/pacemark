import Foundation
import Testing
@testable import PacemarkCore

@Suite struct MCPProtocolTests {
    @Test(arguments: ["2025-11-25", "2025-06-18", "2025-03-26", "2099-12-01"])
    func initializeNegotiatesVersionAndDescribesServer(_ version: String) async throws {
        let response = try await send(#"""
            {"jsonrpc":"2.0","id":"init","method":"initialize","params":{"protocolVersion":"\#(version)"}}
            """#)
        #expect(response["jsonrpc"] as? String == "2.0")
        #expect(response["id"] as? String == "init")
        let result = try #require(response["result"] as? [String: Any])
        let expected = version == "2099-12-01" ? "2025-11-25" : version
        #expect(result["protocolVersion"] as? String == expected)
        #expect(result["serverInfo"] as? [String: String] == ["name": "pacemark", "version": "1.5.8"])
        #expect(result["capabilities"] as? [String: [String: Bool]] == ["tools": ["listChanged": false]])
        #expect(result["instructions"] as? String == "Fixture instructions")
    }

    @Test func absentArgumentsAreAnEmptyObjectAndOptionalSchemasAreOmitted() async throws {
        let tool = MCPToolHandler(name: "fixture", description: "Fixture tool", inputSchema: Data(#"{"type":"object"}"#.utf8)) {
            arguments in MCPToolResult(text: String(decoding: arguments, as: UTF8.self))
        }
        let messages = MCPMessages(tools: [tool], serverVersion: "test", instructions: "")
        let list = try await send(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#, through: messages)
        let listed = try #require((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(listed.first?["name"] as? String == "fixture")
        #expect(listed.first?["outputSchema"] == nil)

        let call = try await send(#"""
            {"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"fixture"}}
            """#, through: messages)
        let result = try #require(call["result"] as? [String: Any])
        #expect(result["isError"] as? Bool == false)
        #expect(result["content"] as? [[String: String]] == [["type": "text", "text": "{}"]])
        #expect(result["structuredContent"] == nil)
    }

    @Test func handlerErrorsAndUnknownToolsAreToolResults() async throws {
        let tool = MCPToolHandler(name: "fixture", description: "", inputSchema: Data(#"{"type":"object"}"#.utf8)) {
            _ in MCPToolResult(text: "Fixture failure", isError: true)
        }
        let messages = MCPMessages(tools: [tool], serverVersion: "test", instructions: "")
        for (name, text) in [("fixture", "Fixture failure"), ("missing", "Unknown tool")] {
            let call = try await send(#"""
                {"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"\#(name)"}}
                """#, through: messages)
            let result = try #require(call["result"] as? [String: Any])
            #expect(result["isError"] as? Bool == true)
            #expect(result["content"] as? [[String: String]] == [["type": "text", "text": text]])
        }
    }

    @Test(arguments: [
        ("[", -32700),
        ("[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}]", -32600),
        (#"{"jsonrpc":"1.0","id":1,"method":"ping"}"#, -32600),
        (#"{"jsonrpc":"2.0","id":true,"method":"ping"}"#, -32600),
        (#"{"jsonrpc":"2.0","id":15,"method":"unknown"}"#, -32601),
        (#"{"jsonrpc":"2.0","id":15,"method":"tools/call","params":{"name":"fixture","arguments":[]}}"#, -32602),
    ])
    func jsonRPCErrors(_ request: String, _ code: Int) async throws {
        let response = try await send(request)
        let error = try #require(response["error"] as? [String: Any])
        #expect(error["code"] as? Int == code)
        if code == -32601 || code == -32602 {
            #expect(response["id"] as? Int == 15)
        } else {
            #expect(response["id"] is NSNull)
        }
    }

    @Test func toolNotificationsNeverRunHandlers() async {
        let tool = MCPToolHandler(name: "fixture", description: "", inputSchema: Data(#"{"type":"object"}"#.utf8)) {
            _ in
            Issue.record("A notification ran a tool")
            return MCPToolResult(text: "unexpected")
        }
        let messages = MCPMessages(tools: [tool], serverVersion: "test", instructions: "")
        let body = Data(#"{"jsonrpc":"2.0","method":"tools/call","params":{"name":"fixture"}}"#.utf8)
        #expect(await messages.response(to: body) == nil)
    }

    private func send(
        _ request: String,
        through messages: MCPMessages = MCPMessages(tools: [], serverVersion: "1.5.8", instructions: "Fixture instructions")
    ) async throws -> [String: Any] {
        let result = await messages.response(to: Data(request.utf8))
        let body = try #require(result)
        return try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }
}
