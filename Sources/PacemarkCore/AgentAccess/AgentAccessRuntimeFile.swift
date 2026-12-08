import Darwin
import Foundation

/// The running app publishes its endpoint here for the command line client.
public struct AgentAccessRuntimeFile: Sendable {
    private struct Record: Codable {
        let url: URL
        let pid: pid_t
    }

    private let directory: URL
    private let file: URL

    public init(directory: URL = URL.applicationSupportDirectory.appendingPathComponent("Pacemark", isDirectory: true)) {
        self.directory = directory
        file = directory.appendingPathComponent("agent-access.json")
    }

    public func write(url: URL, pid: pid_t) throws {
        let record = Record(url: url, pid: pid)
        guard Self.isValid(record) else { throw CocoaError(.fileWriteInvalidFileName) }
        let data = try JSONEncoder().encode(record)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )

        // Create the replacement with private permissions before writing any bytes.
        var template = Array((file.path + ".XXXXXX").utf8CString)
        let descriptor = mkstemp(&template)
        guard descriptor >= 0 else { throw Self.posixError() }
        let temporary = template.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        defer { _ = unlink(temporary) }

        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard fchmod(descriptor, 0o600) == 0 else { throw Self.posixError() }
        try handle.write(contentsOf: data)
        try handle.close()
        guard rename(temporary, file.path) == 0 else { throw Self.posixError() }
    }

    public func read() -> (url: URL, pid: pid_t)? {
        guard let data = try? Data(contentsOf: file),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              Self.isValid(record) else { return nil }
        return (record.url, record.pid)
    }

    public func remove() {
        _ = unlink(file.path)
    }

    private static func isValid(_ record: Record) -> Bool {
        guard record.pid > 0, let port = record.url.port, (1...65_535).contains(port) else { return false }
        let url = record.url.absoluteString
        return url == "http://127.0.0.1:\(port)/mcp" || url == "http://localhost:\(port)/mcp"
    }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
