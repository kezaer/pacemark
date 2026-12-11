import Foundation
import Testing
@testable import PacemarkCore

struct GrokHTTPUsageTests {
    // P15
    @Test func theSelectedHomeBearerGoesOnlyToTheLegacyBillingRead() async throws {
        let home = try fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let http = CapturingBilling(status: 200)
        let source = GrokHTTPUsageSource(authReader: GrokAuthFileReader(home: home), http: http)

        #expect(await source.fetchUsage() == .payload(Data(), transport: .http))
        let request = try #require(await http.request)
        #expect(request.url.absoluteString == "https://cli-chat-proxy.grok.com/v1/billing?format=credits")
        #expect(request.headers["Authorization"] == "Bearer fixture-value")
        #expect(request.headers["x-userid"] == "fixture-user")
    }

    @Test func billingRequiresTheOfficialIDToMatchWhenAvailable() async throws {
        let home = try fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let http = CapturingBilling(status: 200)
        let reader = GrokAuthFileReader(home: home)
        let mismatch = GrokHTTPUsageSource(authReader: reader, officialUserID: "different-user", http: http)
        #expect(await mismatch.fetchUsage() == .failure(.providerSetup(.grokBillingAccountMismatch)))
        #expect(await http.request == nil)
        let match = GrokHTTPUsageSource(authReader: reader, officialUserID: "fixture-user", http: http)
        #expect(await match.fetchUsage() == .payload(Data(), transport: .http))
        #expect(await http.request != nil)
    }

    @Test func noRequestUsesAReadableByOthersOrSymlinkedCredential() async throws {
        let home = try fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent("auth.json")
        let http = CapturingBilling(status: 200)
        let source = GrokHTTPUsageSource(authReader: GrokAuthFileReader(home: home), http: http)

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        #expect(await source.fetchUsage() == .failure(.providerSetup(.grokUnsafePermissions)))
        #expect(await http.request == nil)

        let target = home.appendingPathComponent("unrelated")
        try FileManager.default.moveItem(at: file, to: target)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        #expect(await source.fetchUsage() == .failure(.providerSetup(.grokUnsafePermissions)))
        #expect(await http.request == nil)
    }

    private func fixtureHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("grok-auth-fixture-\(UUID())")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        let auth = Data(#"{"https://auth.x.ai::fixture":{"key":"fixture-value","user_id":"fixture-user"}}"#.utf8)
        let file = home.appendingPathComponent("auth.json")
        try auth.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return home
    }
}

private actor CapturingBilling: UsageFetching {
    struct Request: Equatable {
        let url: URL
        let headers: [String: String]
    }

    let status: Int
    private(set) var request: Request?

    init(status: Int) { self.status = status }

    func get(url: URL, headers: [String: String]) async -> Result<HTTPResult, FailureReason> {
        request = Request(url: url, headers: headers)
        return .success(HTTPResult(status: status, body: Data()))
    }
}
