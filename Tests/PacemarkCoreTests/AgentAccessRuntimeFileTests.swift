import Foundation
import Testing
@testable import PacemarkCore

@Suite struct AgentAccessRuntimeFileTests {
    @Test func createsAndAtomicallyReplacesOwnerOnlyJSON() throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let runtime = AgentAccessRuntimeFile(directory: directory)
        let file = directory.appendingPathComponent("agent-access.json")
        let first = try #require(URL(string: "http://127.0.0.1:47231/mcp"))
        let second = try #require(URL(string: "http://127.0.0.1:47232/mcp"))

        #expect(runtime.read() == nil)
        runtime.remove()
        try runtime.write(url: first, pid: 111)
        let record = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(Set(record.keys) == ["url", "pid"])
        #expect(record["url"] as? String == first.absoluteString)
        #expect(record["pid"] as? Int == 111)
        #expect(try permissions(of: file) == 0o600)

        // An open reader can still see the first record after the path has been replaced.
        let original = try FileHandle(forReadingFrom: file)
        defer { try? original.close() }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        try runtime.write(url: second, pid: 222)
        #expect(runtime.read()?.url == second)
        #expect(runtime.read()?.pid == 222)
        #expect(try permissions(of: file) == 0o600)
        let originalData = try #require(try original.readToEnd())
        let previousRecord = try #require(try JSONSerialization.jsonObject(with: originalData) as? [String: Any])
        #expect(previousRecord["pid"] as? Int == 111)

        runtime.remove()
        #expect(runtime.read() == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func rejectsMissingMalformedAndNonLocalRecords() throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let runtime = AgentAccessRuntimeFile(directory: directory)
        let file = directory.appendingPathComponent("agent-access.json")
        #expect(runtime.read() == nil)
        for record in [
            #"{bad"#,
            #"{"url":"http://127.0.0.1:47231/mcp"}"#,
            #"{"url":"http://127.0.0.1:47231/mcp","pid":0}"#,
            #"{"url":"https://example.com:47231/mcp","pid":22}"#,
            #"{"url":"http://127.0.0.1:47231/not-mcp","pid":22}"#,
            #"{"url":"http://127.0.0.1:47231@example.com:47231/mcp","pid":22}"#,
        ] {
            try Data(record.utf8).write(to: file)
            #expect(runtime.read() == nil)
        }
    }

    private func testDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pacemark-agent-access-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func permissions(of file: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
    }
}
