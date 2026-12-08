import Foundation

enum MCPHTTPStatus: String, Error {
    case ok = "200 OK"
    case accepted = "202 Accepted"
    case badRequest = "400 Bad Request"
    case forbidden = "403 Forbidden"
    case notFound = "404 Not Found"
    case methodNotAllowed = "405 Method Not Allowed"
    case requestTimeout = "408 Request Timeout"
    case lengthRequired = "411 Length Required"
    case contentTooLarge = "413 Content Too Large"
    case headersTooLarge = "431 Request Header Fields Too Large"

    func response(body: Data) -> Data {
        var headers = "HTTP/1.1 \(rawValue)\r\nContent-Type: application/json\r\n"
        headers += "Connection: close\r\nContent-Length: \(body.count)\r\n"
        if self == .methodNotAllowed { headers += "Allow: POST\r\n" }
        var response = Data((headers + "\r\n").utf8)
        response.append(body)
        return response
    }

    var rejectionBody: Data {
        // Status text is fixed by the cases above and contains no JSON escapes.
        Data(#"{"error":"\#(rawValue)"}"#.utf8)
    }
}

enum MCPRequestGate {
    static func check(host: String?, origin: String?, port: UInt16) -> MCPHTTPStatus? {
        guard let host, host == "127.0.0.1:\(port)" || host == "localhost:\(port)" else {
            return .forbidden
        }
        if let origin, origin != "http://127.0.0.1:\(port)", origin != "http://localhost:\(port)" {
            return .forbidden
        }
        return nil
    }
}

struct MCPHTTPRequest {
    enum Progress {
        case reading
        case message(Data)
        case rejected(MCPHTTPStatus)
    }

    private static let headerLimit = 16 * 1_024
    private static let bodyLimit = 64 * 1_024
    private static let headerEnd = Data([13, 10, 13, 10])
    private static let checkedHeaders: Set<String> = [
        "host", "origin", "content-length", "transfer-encoding", "mcp-protocol-version",
    ]

    private var buffer = Data()
    private var contentLength: Int?
    private let port: UInt16

    init(port: UInt16) {
        self.port = port
    }

    mutating func append(_ bytes: Data) -> Progress {
        let previousCount = buffer.count
        buffer.append(bytes)
        if contentLength == nil {
            let start = max(0, previousCount - (Self.headerEnd.count - 1))
            guard let end = buffer.range(of: Self.headerEnd, in: start..<buffer.count) else {
                return buffer.count >= Self.headerLimit ? .rejected(.headersTooLarge) : .reading
            }
            guard end.upperBound <= Self.headerLimit else { return .rejected(.headersTooLarge) }
            switch parseHead(buffer[..<end.lowerBound]) {
            case let .success(length):
                contentLength = length
                buffer.removeSubrange(..<end.upperBound)
            case let .failure(rejection):
                return .rejected(rejection)
            }
        }
        guard let contentLength, buffer.count >= contentLength else { return .reading }
        return .message(Data(buffer.prefix(contentLength)))
    }

    private func parseHead(_ bytes: Data) -> Result<Int, MCPHTTPStatus> {
        guard let head = String(data: bytes, encoding: .utf8) else {
            return .failure(.badRequest)
        }
        let lines = head.components(separatedBy: "\r\n")
        let request = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard request.count == 3, Self.isToken(request[0]), !request[1].isEmpty, request[2] == "HTTP/1.1" else {
            return .failure(.badRequest)
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), Self.isToken(line[..<colon]) else {
                return .failure(.badRequest)
            }
            let name = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...]
            guard value.utf8.allSatisfy({ $0 == 9 || ($0 >= 32 && $0 != 127) }) else {
                return .failure(.badRequest)
            }
            guard Self.checkedHeaders.contains(name) else { continue }
            guard headers[name] == nil else {
                return .failure(name == "host" || name == "origin" ? .forbidden : .badRequest)
            }
            headers[name] = value.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        }

        if let rejection = MCPRequestGate.check(host: headers["host"], origin: headers["origin"], port: port) {
            return .failure(rejection)
        }
        guard request[1] == "/mcp" else { return .failure(.notFound) }
        guard request[0] == "POST" else { return .failure(.methodNotAllowed) }
        if let version = headers["mcp-protocol-version"], !MCPVersion.supported.contains(version) {
            return .failure(.badRequest)
        }
        guard headers["transfer-encoding"] == nil, let length = headers["content-length"] else {
            return .failure(.lengthRequired)
        }
        guard !length.isEmpty, length.utf8.allSatisfy({ (48...57).contains($0) }) else {
            return .failure(.badRequest)
        }
        guard let count = Int(length), count <= Self.bodyLimit else {
            return .failure(.contentTooLarge)
        }
        return .success(count)
    }

    private static func isToken(_ value: Substring) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                || "!#$%\u{26}'*+-.^_`|~".utf8.contains(byte)
        }
    }
}
