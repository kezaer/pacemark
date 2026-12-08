import Foundation
import Testing
@testable import PacemarkCore

@Suite struct MCPProtocolTests {
    @Test(arguments: [
        ("2025-11-25", "2025-11-25"), ("2025-06-18", "2025-06-18"),
        ("2025-03-26", "2025-11-25"), ("2099-12-01", "2025-11-25"),
    ])
    func initializeNegotiatesVersionAndDescribesServer(_ version: String, _ expected: String) async throws {
        let response = try await send(#"""
            {"jsonrpc":"2.0","id":"init","method":"initialize","params":{
                "protocolVersion":"\#(version)","capabilities":{},"clientInfo":{"name":"fixture","version":"1"}
            }}
            """#)
        #expect(response["jsonrpc"] as? String == "2.0")
        #expect(response["id"] as? String == "init")
        let result = try #require(response["result"] as? [String: Any])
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

    @Test func handlerErrorsAreToolResults() async throws {
        let tool = MCPToolHandler(name: "fixture", description: "", inputSchema: Data(#"{"type":"object"}"#.utf8)) {
            _ in MCPToolResult(text: "Fixture failure", isError: true)
        }
        let messages = MCPMessages(tools: [tool], serverVersion: "test", instructions: "")
        let call = try await send(#"""
            {"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"fixture"}}
            """#, through: messages)
        let result = try #require(call["result"] as? [String: Any])
        #expect(result["isError"] as? Bool == true)
        #expect(result["content"] as? [[String: String]] == [["type": "text", "text": "Fixture failure"]])
    }

    @Test func structuredContentPreservesDecimalNumbers() async throws {
        let tool = MCPToolHandler(name: "fixture", description: "", inputSchema: Data(#"{"type":"object"}"#.utf8)) {
            _ in MCPToolResult(structuredContent: Data(#"{"accounts":[{"main":{"pace":1.16}}]}"#.utf8), text: "Fixture")
        }
        let messages = MCPMessages(tools: [tool], serverVersion: "test", instructions: "")
        let request = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"fixture"}}"#.utf8)
        let response = try #require(await messages.response(to: request))
        #expect(String(decoding: response, as: UTF8.self).contains(#""structuredContent":{"accounts":[{"main":{"pace":1.16}}]}"#))
    }

    @Test func unknownToolIsAnInvalidParamsErrorWithTheRequestID() async throws {
        let response = try await send(#"""
            {"jsonrpc":"2.0","id":"missing-call","method":"tools/call","params":{"name":"missing"}}
            """#)
        let error = try #require(response["error"] as? [String: Any])
        #expect(error["code"] as? Int == -32602)
        #expect(response["id"] as? String == "missing-call")
        #expect(response["result"] == nil)
    }

    @Test(arguments: [
        "",
        #","params":[]"#,
        #","params":{"protocolVersion":"2025-06-18","capabilities":{}}"#,
        #","params":{"protocolVersion":"2025-06-18","clientInfo":{"name":"fixture","version":"1"}}"#,
        #","params":{"capabilities":{},"clientInfo":{"name":"fixture","version":"1"}}"#,
        #","params":{"protocolVersion":"2025-06-18","capabilities":[],"clientInfo":{"name":"fixture","version":"1"}}"#,
        #","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"fixture"}}"#,
    ])
    func initializeRequiresClientHandshakeFields(_ params: String) async throws {
        let response = try await send(#"{"jsonrpc":"2.0","id":42,"method":"initialize"\#(params)}"#)
        let error = try #require(response["error"] as? [String: Any])
        #expect(error["code"] as? Int == -32602)
        #expect(response["id"] as? Int == 42)
    }

    @Test(arguments: [
        ("[", -32700),
        ("[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}]", -32600),
        (#"{"jsonrpc":"1.0","id":1,"method":"ping"}"#, -32600),
        (#"{"jsonrpc":"2.0","id":true,"method":"ping"}"#, -32600),
        (#"{"jsonrpc":"2.0","id":null,"method":"ping"}"#, -32600),
        (#"{"jsonrpc":"2.0","id":1.5,"method":"ping"}"#, -32600),
        (#"{"jsonrpc":"2.0","id":9007199254740992.5,"method":"ping"}"#, -32600),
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

    @Test func largeIntegerIDIsPreserved() async throws {
        let response = try await send(#"{"jsonrpc":"2.0","id":18446744073709551615,"method":"ping"}"#)
        #expect(response["id"] as? UInt64 == UInt64.max)
        #expect((response["result"] as? [String: String])?.isEmpty == true)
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
