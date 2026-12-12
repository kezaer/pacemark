import Foundation

/// Reads the published release without involving Sparkle's updater or scheduler.
actor AgentUpdateTool {
    static let name = "update"
    static let openPromptMethod = "pacemark/openUpdatePrompt"
    static let demoError = #"{"error":"demo_mode"}"#

    struct Release: Equatable, Sendable {
        let version: String
        let build: Int

        var json: [String: String] { ["version": version, "build": String(build)] }
    }

    private let feedURL: URL?
    private let current: Release?
    private let isDemo: Bool
    private let fetch: @Sendable (URL) async throws -> Data
    private let now: @Sendable () -> Date
    private typealias Check = (checkedAt: Date, result: MCPToolResult)
    private var cached: Check?
    private var pending: Task<Check, Never>?

    init(bundle: Bundle = .main) {
        let feedURL = (bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String).flatMap(URL.init(string:))
        let current: Release?
        if let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           let rawBuild = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
           let build = Int(rawBuild), build > 0 {
            current = Release(version: version, build: build)
        } else {
            current = nil
        }
        self.init(feedURL: feedURL, current: current, isDemo: DemoFixture.isEnabled) {
            try await Self.fetchAppcast($0)
        }
    }

    init(feedURL: URL?, current: Release?, isDemo: Bool = false, now: @escaping @Sendable () -> Date = { Date() },
         fetch: @escaping @Sendable (URL) async throws -> Data) {
        self.feedURL = feedURL
        self.current = current
        self.isDemo = isDemo
        self.fetch = fetch
        self.now = now
    }

    nonisolated var handler: MCPToolHandler {
        MCPToolHandler(
            name: Self.name,
            description: "Check for a published Pacemark update. Run pacemark update to open Pacemark’s update prompt for the user.",
            inputSchema: Data(#"{"type":"object","properties":{},"additionalProperties":false}"#.utf8)
        ) { arguments in
            guard let fields = try? JSONSerialization.jsonObject(with: arguments) as? [String: Any],
                  fields.isEmpty else {
                return MCPToolResult(text: "update takes no arguments.", isError: true)
            }
            return await self.check()
        }
    }

    private func check() async -> MCPToolResult {
        guard !isDemo else {
            return MCPToolResult(structuredContent: Data(Self.demoError.utf8), text: Self.demoError, isError: true)
        }
        if let cached, (0..<600).contains(now().timeIntervalSince(cached.checkedAt)) {
            return cached.result
        }
        if let pending { return await pending.value.result }
        guard let feedURL, ["https", "http"].contains(feedURL.scheme), feedURL.host != nil, let current else {
            return Self.failure("The app bundle is missing its update feed or version.")
        }
        let task = Task<Check, Never> { [fetch, now] in
            do {
                let latest = try Appcast.latest(in: await fetch(feedURL))
                let checkedAt = now()
                let newer: Release? = latest.flatMap { $0.build > current.build ? $0 : nil }
                let message = newer.map { "Pacemark \($0.version) is available." } ?? "No newer Pacemark release was found."
                let report: [String: Any] = [
                    "current": current.json, "latest": latest.map { $0.json as Any } ?? NSNull(),
                    "update_available": newer != nil, "checked_at": checkedAt.ISO8601Format(), "message": message,
                ]
                let json = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
                return (checkedAt, MCPToolResult(structuredContent: json, text: String(decoding: json, as: UTF8.self)))
            } catch {
                let reason = switch error {
                case let networkError as URLError where networkError.code == .timedOut:
                    "The update feed did not respond in time."
                case FeedError.http: "The update feed returned an HTTP error."
                case FeedError.invalid: "The update feed could not be parsed."
                default: "The update feed could not be read."
                }
                return (now(), Self.failure(reason))
            }
        }
        pending = task
        let result = await task.value
        pending = nil
        if !result.result.isError { cached = result }
        return result.result
    }

    private static func failure(_ reason: String) -> MCPToolResult {
        let data = try? JSONEncoder().encode(["error": "check_failed", "reason": reason])
        return MCPToolResult(structuredContent: data, text: data.map { String(decoding: $0, as: UTF8.self) } ?? reason,
                             isError: true)
    }

    static func fetchAppcast(
        _ url: URL, timeout: TimeInterval = 10, configuration: URLSessionConfiguration = .ephemeral
    ) async throws -> Data {
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: timeout))
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
            throw FeedError.http
        }
        return data
    }

    private enum FeedError: Error { case http, invalid }

    private final class Appcast: NSObject, XMLParserDelegate {
        private let sparkle = "http://www.andymatuschak.org/xml-namespaces/sparkle"
        private var path: [String] = []
        private var text = ""
        private var fields: [String: String] = [:]
        private var releases: [Release] = []
        private var sawChannel = false

        static func latest(in data: Data) throws -> Release? {
            let appcast = Appcast()
            let parser = XMLParser(data: data)
            parser.shouldProcessNamespaces = true
            parser.delegate = appcast
            guard parser.parse(), appcast.sawChannel else { throw FeedError.invalid }
            return appcast.releases.max { $0.build < $1.build }
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            path.append(name)
            text = ""
            if path == ["rss", "channel"] { sawChannel = true }
            if path == ["rss", "channel", "item"] { fields = [:] }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            defer { path.removeLast() }
            if path == ["rss", "channel", "item", name], namespaceURI == sparkle {
                fields[name] = text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if path == ["rss", "channel", "item"] {
                guard let version = fields["shortVersionString"], !version.isEmpty,
                      let rawBuild = fields["version"], let build = Int(rawBuild), build > 0 else {
                    parser.abortParsing()
                    return
                }
                releases.append(Release(version: version, build: build))
            }
        }
    }
}
