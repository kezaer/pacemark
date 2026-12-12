import CoreFoundation
import Foundation

public struct MCPToolHandler: Sendable {
    public let name: String
    public let description: String
    public let inputSchema: Data
    public let outputSchema: Data?
    public let call: @Sendable (_ arguments: Data) async -> MCPToolResult

    public init(
        name: String,
        description: String,
        inputSchema: Data,
        outputSchema: Data? = nil,
        call: @escaping @Sendable (_ arguments: Data) async -> MCPToolResult
    ) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
        self.outputSchema = outputSchema
        self.call = call
    }
}

public struct MCPToolResult: Sendable {
    public let structuredContent: Data?
    public let text: String
    public let isError: Bool

    public init(structuredContent: Data? = nil, text: String, isError: Bool = false) {
        self.structuredContent = structuredContent
        self.text = text
        self.isError = isError
    }
}

/// Keeps decimal numbers intact when structured content passes through JSONSerialization.
struct MCPJSONValue: Decodable {
    let value: Any

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = NSNull()
        } else if let boolean = try? container.decode(Bool.self) {
            value = boolean
        } else if let string = try? container.decode(String.self) {
            value = string
        } else if let decimal = try? container.decode(Decimal.self) {
            value = NSDecimalNumber(decimal: decimal)
        } else if let object = try? container.decode([String: Self].self) {
            value = object.mapValues(\.value)
        } else if let array = try? container.decode([Self].self) {
            value = array.map(\.value)
        } else {
            value = try container.decode(Double.self)
        }
    }
}

enum MCPVersion {
    static let supported = ["2025-11-25", "2025-06-18"]

    static func negotiate(_ requested: String) -> String {
        supported.contains(requested) ? requested : supported[0]
    }
}

struct MCPMessages: Sendable {
    let tools: [MCPToolHandler]
    let serverVersion: String
    let instructions: String
    var openUpdatePrompt: (@MainActor @Sendable () -> Bool)?

    /// A nil response acknowledges a notification.
    func response(to body: Data) async -> Data? {
        guard let json = try? JSONSerialization.jsonObject(with: body, options: .fragmentsAllowed) else {
            return Self.error(-32700, "Parse error")
        }
        guard let request = json as? [String: Any],
              request["jsonrpc"] as? String == "2.0",
              let method = request["method"] as? String else {
            return Self.error(-32600, "Invalid request")
        }
        guard let rawID = request["id"] else { return nil }
        guard let id = Self.requestID(rawID, from: body) else {
            return Self.error(-32600, "Invalid request")
        }
        let params = request["params"] as? [String: Any]
        guard request["params"] == nil || params != nil || request["params"] is [Any] else {
            return Self.error(-32602, "Invalid params", id: id)
        }

        switch method {
        case "initialize":
            guard let version = params?["protocolVersion"] as? String,
                  params?["capabilities"] is [String: Any],
                  let client = params?["clientInfo"] as? [String: Any],
                  client["name"] is String, client["version"] is String else {
                return Self.error(-32602, "Invalid params", id: id)
            }
            return Self.result([
                "protocolVersion": MCPVersion.negotiate(version),
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "pacemark", "version": serverVersion],
                "instructions": instructions,
            ], id: id)
        case "ping":
            return Self.result([:], id: id)
        case AgentUpdateTool.openPromptMethod:
            guard let openUpdatePrompt else { return Self.error(-32601, "Method not found", id: id) }
            guard request["params"] == nil || params?.isEmpty == true else {
                return Self.error(-32602, "Invalid params", id: id)
            }
            let opened = await MainActor.run { !Task.isCancelled && openUpdatePrompt() }
            guard opened else {
                return Self.error(-32000, "Pacemark’s update window is unavailable right now.", id: id)
            }
            return Self.result([
                "opened": true,
                "message": "Pacemark's update window is open; the user confirms the install.",
            ], id: id)
        case "tools/list":
            let definitions = tools.compactMap(Self.definition)
            guard definitions.count == tools.count else {
                return Self.error(-32603, "Invalid tool schema", id: id)
            }
            return Self.result(["tools": definitions], id: id)
        case "tools/call":
            guard let params, let name = params["name"] as? String,
                  let arguments = (params["arguments"] ?? [:]) as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: arguments) else {
                return Self.error(-32602, "Invalid params", id: id)
            }
            guard let tool = tools.first(where: { $0.name == name }) else {
                return Self.error(-32602, "Unknown tool", id: id)
            }
            let result = await tool.call(data)
            var content = Self.content(result)
            if let structuredContent = result.structuredContent {
                guard let object = try? JSONDecoder().decode([String: MCPJSONValue].self, from: structuredContent) else {
                    return Self.error(-32603, "Invalid structured content", id: id)
                }
                content["structuredContent"] = object.mapValues(\.value)
            }
            return Self.result(content, id: id)
        default:
            return Self.error(-32601, "Method not found", id: id)
        }
    }

    private struct NumericID: Decodable {
        var id: Decimal
    }

    private static func requestID(_ id: Any, from body: Data) -> Any? {
        if let text = id as? String { return text }
        // JSONSerialization bridges numbers and booleans to NSNumber.
        guard let number = id as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              var value = (try? JSONDecoder().decode(NumericID.self, from: body))?.id else { return nil }
        // Decode the source number as Decimal so a Double cannot round away a fractional part.
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 0, .down)
        guard !value.isNaN, value == rounded else { return nil }
        return NSDecimalNumber(decimal: value)
    }

    private static func definition(_ tool: MCPToolHandler) -> [String: Any]? {
        guard let input = object(from: tool.inputSchema) else { return nil }
        var definition: [String: Any] = [
            "name": tool.name,
            "description": tool.description,
            "inputSchema": input,
        ]
        if let data = tool.outputSchema {
            guard let output = object(from: data) else { return nil }
            definition["outputSchema"] = output
        }
        return definition
    }

    private static func object(from data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func content(_ result: MCPToolResult) -> [String: Any] {
        ["content": [["type": "text", "text": result.text]], "isError": result.isError]
    }

    private static func result(_ result: [String: Any], id: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": result]))
            ?? error(-32603, "Internal error")
    }

    private static func error(_ code: Int, _ message: String, id: Any = NSNull()) -> Data {
        let response: [String: Any] = ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
        return (try? JSONSerialization.data(withJSONObject: response))
            ?? Data(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Internal error"}}"#.utf8)
    }
}
