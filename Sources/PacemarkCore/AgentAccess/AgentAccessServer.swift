import Foundation
import Network

public enum AgentAccessServerError: Error, Equatable, Sendable {
    case portInUse(UInt16)
    case other(String)
}

protocol AgentAccessListener: AnyObject, Sendable {
    var port: NWEndpoint.Port? { get }
    var newConnectionHandler: (@Sendable (NWConnection) -> Void)? { get set }
    var stateUpdateHandler: (@Sendable (NWListener.State) -> Void)? { get set }
    func start(queue: DispatchQueue)
    func cancel()
}

extension NWListener: AgentAccessListener {}

/// A stateless MCP endpoint. Construction does not open a socket.
public final class AgentAccessServer: @unchecked Sendable {
    private let messages: MCPMessages
    private let onFailure: @Sendable (AgentAccessServerError) -> Void
    private let makeListener: @Sendable (NWParameters) throws -> any AgentAccessListener
    private let queue = DispatchQueue(label: "Pacemark.AgentAccess")
    private let failureQueue: DispatchQueue
    // All mutable state and all Network.framework callbacks are confined to queue.
    private var listener: (any AgentAccessListener)?
    private var listenerRelease: DispatchGroup?
    private var boundPort: UInt16?
    private var starting: CheckedContinuation<Result<UInt16, AgentAccessServerError>, Never>?
    private var connections: [ObjectIdentifier: MCPConnection] = [:]

    /// Reports a terminal failure after start succeeds, on a separate serial queue.
    /// Startup failures are thrown by start(port:). Explicit stop does not call onFailure.
    public convenience init(
        tools: [MCPToolHandler],
        serverVersion: String,
        instructions: String,
        openUpdatePrompt: (@MainActor @Sendable () -> Bool)? = nil,
        onFailure: @escaping @Sendable (AgentAccessServerError) -> Void = { _ in }
    ) {
        self.init(tools: tools, serverVersion: serverVersion, instructions: instructions,
                  openUpdatePrompt: openUpdatePrompt, onFailure: onFailure) {
            try NWListener(using: $0)
        }
    }

    init(
        tools: [MCPToolHandler],
        serverVersion: String,
        instructions: String,
        openUpdatePrompt: (@MainActor @Sendable () -> Bool)? = nil,
        onFailure: @escaping @Sendable (AgentAccessServerError) -> Void,
        failureQueue: DispatchQueue = DispatchQueue(label: "Pacemark.AgentAccess.Failure"),
        makeListener: @escaping @Sendable (NWParameters) throws -> any AgentAccessListener
    ) {
        messages = MCPMessages(tools: tools, serverVersion: serverVersion, instructions: instructions,
                               openUpdatePrompt: openUpdatePrompt)
        self.onFailure = onFailure
        self.failureQueue = failureQueue
        self.makeListener = makeListener
    }

    public func start(port: UInt16) async throws(AgentAccessServerError) -> UInt16 {
        let result = await withCheckedContinuation { continuation in
            queue.async { self.start(port: port, continuation: continuation) }
        }
        return try result.get()
    }

    public func stop() {
        let release = queue.sync {
            close(.other("Listener stopped"))
            return listenerRelease
        }
        // The cancellation callback runs on queue, after Network has closed the listening socket.
        release?.wait()
    }

    deinit {
        listener?.cancel()
        starting?.resume(returning: .failure(.other("Listener stopped")))
        let clients = Array(connections.values)
        queue.async {
            for client in clients { client.finish() }
        }
    }

    private func start(
        port: UInt16, continuation: CheckedContinuation<Result<UInt16, AgentAccessServerError>, Never>
    ) {
        if listener != nil {
            if let boundPort, port == 0 || port == boundPort {
                continuation.resume(returning: .success(boundPort))
            } else {
                continuation.resume(returning: .failure(.other("Listener already started")))
            }
            return
        }

        let parameters = NWParameters.tcp
        let endpointPort = NWEndpoint.Port(integerLiteral: port)
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: endpointPort)
        parameters.allowLocalEndpointReuse = false

        do {
            let pending = try makeListener(parameters)
            let release = DispatchGroup()
            release.enter()
            listener = pending
            listenerRelease = release
            starting = continuation
            pending.stateUpdateHandler = { [weak self, weak pending] state in
                if state == .cancelled {
                    if self?.listenerRelease === release { self?.listenerRelease = nil }
                    release.leave()
                }
                guard let self, let pending, self.listener === pending else { return }
                switch state {
                case .ready:
                    guard let boundPort = pending.port?.rawValue, boundPort != 0 else {
                        self.fail(.other("Listener did not report a port"))
                        return
                    }
                    if let previous = self.boundPort, previous != boundPort {
                        self.fail(.other("Listener changed ports"))
                        return
                    }
                    self.boundPort = boundPort
                    self.starting?.resume(returning: .success(boundPort))
                    self.starting = nil
                case let .waiting(error):
                    // A bind conflict at startup lets the caller try another port.
                    // Other waiting states can recover on the same listener.
                    if self.starting != nil, case .posix(.EADDRINUSE) = error {
                        self.fail(.portInUse(port))
                    }
                case let .failed(error):
                    self.fail(Self.listenerError(error, port: self.boundPort ?? port, running: self.boundPort != nil))
                case .cancelled:
                    self.fail(.other("Listener cancelled"))
                default:
                    break
                }
            }
            pending.newConnectionHandler = { [weak self, weak pending] connection in
                guard let self, let pending, self.listener === pending,
                      let boundPort = self.boundPort else {
                    connection.cancel()
                    return
                }
                self.accept(connection, port: boundPort)
            }
            pending.start(queue: queue)
        } catch {
            continuation.resume(returning: .failure(Self.listenerError(error, port: port)))
        }
    }

    private static func listenerError(_ error: Error, port: UInt16, running: Bool = false) -> AgentAccessServerError {
        if case NWError.posix(.EADDRINUSE) = error { return .portInUse(port) }
        return .other(running ? "Local listener stopped unexpectedly" : "Couldn’t start the local listener")
    }

    private func accept(_ connection: NWConnection, port: UInt16) {
        guard connections.count < 8,
              case let .hostPort(host, _) = connection.endpoint,
              case let .ipv4(address) = host, address.isLoopback else {
            connection.cancel()
            return
        }
        let id = ObjectIdentifier(connection)
        let client = MCPConnection(connection: connection, port: port, messages: messages, queue: queue) {
            [weak self] in self?.connections[id] = nil
        }
        connections[id] = client
        client.start()
    }

    private func close(_ error: AgentAccessServerError) {
        let listener = self.listener
        self.listener = nil
        boundPort = nil
        listener?.cancel()
        for client in Array(connections.values) { client.finish() }
        starting?.resume(returning: .failure(error))
        starting = nil
    }

    private func fail(_ error: AgentAccessServerError) {
        let wasRunning = boundPort != nil
        close(error)
        if wasRunning {
            failureQueue.async { [onFailure] in onFailure(error) }
        }
    }
}

private final class MCPConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let messages: MCPMessages
    private let queue: DispatchQueue
    private let didFinish: @Sendable () -> Void
    // Accessed only on the listener's serial queue.
    private var request: MCPHTTPRequest
    private var deadline: DispatchWorkItem?
    private var handler: Task<Void, Never>?
    private var finishing = false
    private var finished = false

    init(connection: NWConnection, port: UInt16, messages: MCPMessages, queue: DispatchQueue,
         didFinish: @escaping @Sendable () -> Void) {
        self.connection = connection
        request = MCPHTTPRequest(port: port)
        self.messages = messages
        self.queue = queue
        self.didFinish = didFinish
    }

    func start() {
        let deadline = DispatchWorkItem { [weak self] in self?.reject(.requestTimeout) }
        self.deadline = deadline
        queue.asyncAfter(deadline: .now() + .seconds(10), execute: deadline)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.finish()
            default: break
            }
        }
        connection.start(queue: queue)
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) { [weak self] bytes, _, complete, error in
            guard let self, !self.finishing, !self.finished else { return }
            if error != nil {
                self.finish()
                return
            }

            switch self.request.append(bytes ?? Data()) {
            case .reading:
                if complete {
                    self.reject(.badRequest)
                } else {
                    self.receive()
                }
            case let .message(body):
                self.handle(body)
            case let .rejected(status):
                self.reject(status)
            }
        }
    }

    private func handle(_ body: Data) {
        deadline?.cancel()
        deadline = nil
        handler = Task.detached { [weak self, messages, queue] in
            let response = await messages.response(to: body)
            guard !Task.isCancelled else { return }
            queue.async { [weak self] in
                if let response {
                    self?.reply(.ok, body: response)
                } else {
                    self?.reply(.accepted, body: Data())
                }
            }
        }
    }

    private func reject(_ status: MCPHTTPStatus) {
        reply(status, body: status.rejectionBody)
    }

    private func reply(_ status: MCPHTTPStatus, body: Data) {
        guard !finishing, !finished else { return }
        finishing = true
        deadline?.cancel()
        deadline = nil
        connection.send(content: status.response(body: body), contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [weak self] _ in self?.finish() })
    }

    func finish() {
        guard !finished else { return }
        finished = true
        deadline?.cancel()
        handler?.cancel()
        connection.cancel()
        didFinish()
    }
}
