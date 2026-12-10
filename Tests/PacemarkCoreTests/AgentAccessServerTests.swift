import Darwin
import Foundation
import Network
import Testing
@testable import PacemarkCore

@Suite struct AgentAccessServerTests {
    private static let clientQueue = DispatchQueue(label: "Pacemark.AgentAccess.SocketTests", attributes: .concurrent)
    private static let ping = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#

    @Test func listensOnlyOnIPv4Loopback() async throws {
        let server = makeServer()
        defer { server.stop() }
        let port = try await server.start(port: 0)
        #expect(port > 0)
        #expect(try await request(port, body: Self.ping).status == 200)

        try await socketIO {
            if let address = try nonLoopbackAddress() {
                #expect(throws: POSIXError(.ECONNREFUSED)) {
                    let socket = try openSocket(port: port, address: address)
                    close(socket)
                }
            }
        }
    }

    @Test func hostOriginAndProtocolHeadersAreChecked() async throws {
        let server = makeServer()
        defer { server.stop() }
        let port = try await server.start(port: 0)
        #expect(try await request(port, headers: ["Host: rebinding.invalid:\(port)"], body: Self.ping).status == 403)
        #expect(try await request(port, headers: [], body: Self.ping).status == 403)
        #expect(try await request(port, headers: [
            "Host: localhost:\(port)", "Host: 127.0.0.1:\(port)",
        ], body: Self.ping).status == 403)

        for origin in ["https://example.invalid", "http://localhost", "null", "", "http://127.0.0.1:\(port)/"] {
            #expect(try await request(port, headers: [
                "Host: 127.0.0.1:\(port)", "Origin: \(origin)",
            ], body: Self.ping).status == 403)
        }
        let allowed = try await request(port, headers: [
            "hOsT: localhost:\(port)", "Origin: http://127.0.0.1:\(port)",
            "MCP-Protocol-Version: 2025-06-18",
        ], body: Self.ping)
        #expect(allowed.status == 200)
        #expect((try allowed.json["result"] as? [String: String])?.isEmpty == true)

        for version in ["2025-03-26", "2099-12-01"] {
            #expect(try await request(port, headers: [
                "Host: 127.0.0.1:\(port)", "MCP-Protocol-Version: \(version)",
            ], body: Self.ping).status == 400)
        }
    }

    @Test func rejectsOversizeAndAmbiguousFramingBeforeReadingBody() async throws {
        let server = makeServer()
        defer { server.stop() }
        let port = try await server.start(port: 0)
        let host = "Host: 127.0.0.1:\(port)"
        #expect(try await request(port, headers: [host, "Content-Length: 65537"]).status == 413)
        #expect(try await request(port, headers: [host, "Content-Length: 99999999999999999999"]).status == 413)
        #expect(try await request(port, headers: [host, "Content-Length: 10", "Content-Length: 11"]).status == 400)
        #expect(try await request(port, headers: [host, "Transfer-Encoding: chunked"]).status == 411)
        #expect(try await request(port, headers: [host]).status == 411)
        let oversized = String(repeating: "x", count: 16_384)
        #expect(try await request(port, headers: [host, "X-Test: \(oversized)"], body: Self.ping).status == 431)
    }

    @Test func limitsConcurrentConnectionsAndTimesOutIncompleteReads() async throws {
        let server = makeServer()
        defer { server.stop() }
        let port = try await server.start(port: 0)
        try await socketIO {
            var idle: [Int32] = []
            defer { for socket in idle { close(socket) } }
            for _ in 0..<8 { idle.append(try openSocket(port: port)) }

            let excess = try openSocket(port: port)
            defer { close(excess) }
            var byte: UInt8 = 0
            let count = recv(excess, &byte, 1, 0)
            #expect(count == 0 || (count < 0 && errno == ECONNRESET))
            #expect(try readResponse(from: idle[0]).status == 408)
        }
    }

    @Test func routesMethodsAndRejectsBatches() async throws {
        let server = makeServer()
        defer { server.stop() }
        let port = try await server.start(port: 0)
        for method in ["GET", "DELETE"] {
            let response = try await request(port, line: "\(method) /mcp HTTP/1.1")
            #expect(response.status == 405)
            #expect(response.headers.contains("Allow: POST"))
        }
        #expect(try await request(port, line: "POST /elsewhere HTTP/1.1").status == 404)
        let initialized = try await request(port, body: #"""
            {"jsonrpc":"2.0","id":1,"method":"initialize","params":{
                "protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"fixture","version":"1"}
            }}
            """#)
        #expect(initialized.status == 200)
        #expect((try initialized.json["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-11-25")

        let batch = try await request(port, headers: [
            "Host: 127.0.0.1:\(port)", "MCP-Protocol-Version: 2025-11-25",
        ], body: "[\(Self.ping)]")
        let error = try #require(try batch.json["error"] as? [String: Any])
        #expect(error["code"] as? Int == -32600)
    }

    @Test func portInUseIsTypedAndStopReleasesThePort() async throws {
        let owner = makeServer()
        let contender = makeServer()
        defer {
            owner.stop()
            contender.stop()
        }

        let port = try await owner.start(port: 0)
        await #expect(throws: AgentAccessServerError.portInUse(port)) {
            try await contender.start(port: port)
        }
        #expect(try await request(port, body: Self.ping).status == 200)
        owner.stop()
        #expect(try await contender.start(port: port) == port)
        #expect(try await request(port, body: Self.ping).status == 200)
    }

    @Test func waitingRecoversAndOnlyTerminalFailureNotifiesTheOwner() async throws {
        let (failures, updates) = AsyncStream.makeStream(of: AgentAccessServerError.self)
        let listener = FixtureListener(states: [
            .waiting(.posix(.EADDRNOTAVAIL)), .ready,
            .waiting(.posix(.ENETDOWN)), .ready,
            .failed(.posix(.EADDRINUSE)),
        ])
        let failureQueue = DispatchQueue(label: "Pacemark.AgentAccess.FixtureFailure")
        let server = AgentAccessServer(tools: [], serverVersion: "test", instructions: "", onFailure: { error in
            updates.yield(error)
        }, failureQueue: failureQueue, makeListener: { _ in listener })
        defer { server.stop() }

        #expect(try await server.start(port: 47_231) == 47_231)
        // Stop waits behind the listener's script. Drain the separate callback queue as well.
        server.stop()
        failureQueue.sync { updates.finish() }
        var reported: [AgentAccessServerError] = []
        for await error in failures { reported.append(error) }
        #expect(reported == [.portInUse(47_231)])
    }

    @Test func initializesListsAndCallsToolsOverHTTP() async throws {
        let tool = MCPToolHandler(
            name: "mirror",
            description: "Return the arguments",
            inputSchema: Data(#"{"type":"object"}"#.utf8),
            outputSchema: Data(#"{"type":"object"}"#.utf8)
        ) { arguments in
            MCPToolResult(structuredContent: arguments, text: String(decoding: arguments, as: UTF8.self))
        }
        let server = makeServer(tools: [tool])
        defer { server.stop() }
        let port = try await server.start(port: 0)

        let initialized = try await request(port, body: #"""
            {"jsonrpc":"2.0","id":1,"method":"initialize","params":{
                "protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"fixture","version":"1"}
            }}
            """#)
        #expect(initialized.status == 200)
        #expect((try initialized.json["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-06-18")

        let notification = try await request(port, body: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        #expect(notification.status == 202)
        #expect(notification.body.isEmpty)

        let listed = try await request(port, body: #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
        #expect(listed.status == 200)
        let tools = try #require((try listed.json["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.count == 1)
        #expect(tools.first?["name"] as? String == "mirror")
        #expect(tools.first?["description"] as? String == "Return the arguments")
        #expect(tools.first?["inputSchema"] as? [String: String] == ["type": "object"])
        #expect(tools.first?["outputSchema"] as? [String: String] == ["type": "object"])

        let called = try await request(port, body: #"""
            {"jsonrpc":"2.0","id":"call","method":"tools/call","params":{"name":"mirror","arguments":{"fixture":"yes"}}}
            """#)
        #expect(called.status == 200)
        let json = try called.json
        #expect(json["id"] as? String == "call")
        let result = try #require(json["result"] as? [String: Any])
        #expect(result["isError"] as? Bool == false)
        #expect(result["structuredContent"] as? [String: String] == ["fixture": "yes"])
        #expect(result["content"] as? [[String: String]] == [["type": "text", "text": #"{"fixture":"yes"}"#]])
    }

    private func makeServer(tools: [MCPToolHandler] = []) -> AgentAccessServer {
        AgentAccessServer(tools: tools, serverVersion: "test", instructions: "Fixture instructions")
    }

    private struct Response: Sendable {
        let status: Int
        let headers: [String]
        let body: Data
        var json: [String: Any] {
            get throws { try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any]) }
        }
    }

    private func socketIO<ResultValue: Sendable>(
        _ operation: @escaping @Sendable () throws -> ResultValue
    ) async throws -> ResultValue {
        try await withCheckedThrowingContinuation { continuation in
            Self.clientQueue.async {
                continuation.resume(with: Result(catching: operation))
            }
        }
    }

    private func request(
        _ port: UInt16, line: String = "POST /mcp HTTP/1.1", headers: [String]? = nil, body: String? = nil
    ) async throws -> Response {
        try await socketIO {
            var fields = headers ?? ["Host: 127.0.0.1:\(port)"]
            if let body { fields.append("Content-Length: \(body.utf8.count)") }
            let frame = ([line] + fields + ["", body ?? ""]).joined(separator: "\r\n")
            let socket = try openSocket(port: port)
            defer { close(socket) }
            let sent = frame.utf8CString.withUnsafeBufferPointer { bytes in
                send(socket, bytes.baseAddress, bytes.count - 1, 0)
            }
            try #require(sent == frame.utf8.count)
            return try readResponse(from: socket)
        }
    }

    private func readResponse(from socket: Int32) throws -> Response {
        var response = Data()
        var chunk = [UInt8](repeating: 0, count: 4_096)
        while true {
            let size = recv(socket, &chunk, chunk.count, 0)
            if size < 0 {
                let error = Self.posixError()
                // Early rejection can leave unread request bytes when the server closes.
                // Accept a reset only if the HTTP framing below proves the response is complete.
                guard error.code == .ECONNRESET, !response.isEmpty else { throw error }
                break
            }
            if size == 0 { break }
            response.append(contentsOf: chunk.prefix(size))
        }

        let delimiter = try #require(response.range(of: Data("\r\n\r\n".utf8)))
        let head = String(decoding: response[..<delimiter.lowerBound], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        let status = try #require(lines[0].split(separator: " ").dropFirst().first.flatMap { Int($0) })
        #expect(lines.contains("Content-Type: application/json"))
        #expect(lines.contains("Connection: close"))
        #expect(!lines.contains { $0.lowercased().hasPrefix("mcp-session-id:") })
        try #require(lines.contains("Content-Length: \(response.count - delimiter.upperBound)"))
        return Response(status: status, headers: Array(lines.dropFirst()), body: response[delimiter.upperBound...])
    }

    private func openSocket(port: UInt16, address: in_addr = in_addr(s_addr: inet_addr("127.0.0.1"))) throws -> Int32 {
        let descriptor = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard descriptor >= 0 else { throw Self.posixError() }
        do {
            var timeout = timeval(tv_sec: 15, tv_usec: 0)
            var noSignal: Int32 = 1
            try #require(setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0)
            try #require(setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)) == 0)
            var endpoint = sockaddr_in()
            endpoint.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            endpoint.sin_family = sa_family_t(AF_INET)
            endpoint.sin_port = port.bigEndian
            endpoint.sin_addr = address
            let status = withUnsafePointer(to: &endpoint) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard status == 0 else { throw Self.posixError() }
            return descriptor
        } catch {
            close(descriptor)
            throw error
        }
    }

    private func nonLoopbackAddress() throws -> in_addr? {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0 else { throw Self.posixError() }
        defer { freeifaddrs(interfaces) }

        var next = interfaces
        while let entry = next?.pointee {
            next = entry.ifa_next
            guard entry.ifa_flags & UInt32(IFF_UP) != 0, entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                  let address = entry.ifa_addr, address.pointee.sa_family == AF_INET else { continue }
            return address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
        }
        return nil
    }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

/// Emits scripted states on the supplied queue, like Network.framework.
private final class FixtureListener: AgentAccessListener, @unchecked Sendable {
    let port: NWEndpoint.Port? = 47_231
    private let states: [NWListener.State]
    var stateUpdateHandler: (@Sendable (NWListener.State) -> Void)?
    var newConnectionHandler: (@Sendable (NWConnection) -> Void)?

    init(states: [NWListener.State]) { self.states = states }

    func start(queue: DispatchQueue) {
        queue.async { [states, stateUpdateHandler] in
            for state in states { stateUpdateHandler?(state) }
        }
    }

    func cancel() { stateUpdateHandler?(.cancelled) }
}
