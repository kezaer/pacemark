import Foundation
import Synchronization
import Testing
@testable import PacemarkCore

@Suite struct AgentUpdateToolTests {
    private static let url = URL(string: "https://appcast.example.invalid/appcast.xml")!
    private static let current = AgentUpdateTool.Release(version: "1.5.10", build: 110)
    private static let date = Date(timeIntervalSince1970: 0)

    @Test(arguments: [109, 110, 111])
    func comparesPublishedBuildsAndReportsExactJSON(build: Int) async throws {
        let version = "1.5.\(build - 100)"
        let appcast = Self.feed(Self.item(version: version, build: build) + Self.item(version: "1.5.1", build: 101))
        let update = AgentUpdateTool(feedURL: Self.url, current: Self.current, now: { Self.date }) { url in
            #expect(url == Self.url)
            return appcast
        }
        let result = await update.handler.call(Data("{}".utf8))
        let json = try Self.json(result)
        #expect(!result.isError)
        #expect(Set(json.keys) == ["current", "latest", "update_available", "checked_at", "message"])
        #expect(json["current"] as? [String: String] == ["version": "1.5.10", "build": "110"])
        #expect(json["latest"] as? [String: String] == ["version": version, "build": String(build)])
        #expect(json["update_available"] as? Bool == (build > 110))
        #expect(json["checked_at"] as? String == "1970-01-01T00:00:00Z")
        #expect((json["message"] as? String)?.isEmpty == false)
        #expect(Data(result.text.utf8) == result.structuredContent)
    }

    @Test func cacheKeepsTheOriginalCheckTimeForTenMinutes() async throws {
        let date = Mutex(Self.date)
        let reads = Mutex(0)
        let update = AgentUpdateTool(feedURL: Self.url, current: Self.current, now: { date.withLock { $0 } }) { _ in
            reads.withLock { $0 += 1 }
            return Self.feed("")
        }
        let arguments = Data("{}".utf8)
        let initial = await update.handler.call(arguments)
        #expect(try Self.json(initial)["latest"] is NSNull)
        date.withLock { $0 = Self.date.addingTimeInterval(599) }
        let cached = await update.handler.call(arguments)
        #expect(initial.structuredContent == cached.structuredContent)
        #expect(reads.withLock { $0 } == 1)
        date.withLock { $0 = Self.date.addingTimeInterval(600) }
        let expired = await update.handler.call(arguments)
        #expect(expired.structuredContent != initial.structuredContent)
        #expect(reads.withLock { $0 } == 2)
    }

    @Test func rejectsArgumentsAndReportsAnUnreadableFeed() async throws {
        let reads = Mutex(0)
        let update = AgentUpdateTool(feedURL: Self.url, current: Self.current) { _ in
            reads.withLock { $0 += 1 }
            return Data("<html>Unavailable</html>".utf8)
        }
        let rejected = await update.handler.call(Data(#"{"install":true}"#.utf8))
        #expect(rejected.isError)
        #expect(reads.withLock { $0 } == 0)
        let result = await update.handler.call(Data("{}".utf8))
        #expect(result.isError)
        let json = try Self.json(result)
        #expect(json["error"] as? String == "check_failed")
        #expect(json["reason"] as? String == "The update feed could not be parsed.")
    }

    @Test func demoDoesNotReadTheFeed() async throws {
        let update = AgentUpdateTool(feedURL: Self.url, current: Self.current, isDemo: true) { _ in
            Issue.record("A demo check tried to fetch the feed")
            return Self.feed("")
        }
        let result = await update.handler.call(Data("{}".utf8))
        #expect(result.isError)
        #expect(try Self.json(result) as? [String: String] == ["error": "demo_mode"])
    }

    @Test func stalledGETReturnsCheckFailedBeforeTheFeedResponds() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StalledFeed.self]
        let update = AgentUpdateTool(feedURL: Self.url, current: Self.current) { url in
            try await AgentUpdateTool.fetchAppcast(url, timeout: 0.15, configuration: configuration)
        }
        let result = await update.handler.call(Data("{}".utf8))
        #expect(result.isError)
        let json = try Self.json(result)
        #expect(json["error"] as? String == "check_failed")
        #expect(json["reason"] as? String == "The update feed did not respond in time.")
    }

    private static func json(_ result: MCPToolResult) throws -> [String: Any] {
        let data = try #require(result.structuredContent)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func feed(_ items: String) -> Data {
        Data("""
        <rss version="2.0" xmlns:s="http://www.andymatuschak.org/xml-namespaces/sparkle">
          <channel>\(items)</channel>
        </rss>
        """.utf8)
    }

    private static func item(version: String, build: Int) -> String {
        "<item><s:shortVersionString>\(version)</s:shortVersionString><s:version>\(build)</s:version></item>"
    }

    private final class StalledFeed: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            #expect(request.httpMethod == "GET")
            // Only break a hang. The session timeout is the behavior under test.
            DispatchQueue.global().asyncAfter(deadline: .now() + 120) { [weak self] in
                guard let self else { return }
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            }
        }

        override func stopLoading() {}
    }
}
