import Foundation
import Synchronization
import Testing
@testable import PacemarkCore

struct CodexAppServerProviderTests {
    @Test func subscriptionWindowsAndCreditsMatchTheAppServerSchema() async throws {
        let home = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let path = try #require(CanonicalHomePath(trustedCanonical: home.path))
        for plan in ["prolite", "pro"] {
            let fixture = CodexConversationFixture(transcript(plan: plan), details: transcript(
                plan: plan, credits: #"[{"expiresAt":2000000000,"grantedAt":1990000000},{}]"#
            ))
            let provider = CodexAppServerProvider(
                accountID: .borrowedHome(path), home: .init(path: path, source: .manual),
                resolveExecutable: { _ in "/fixture/bin/codex" }, conversation: fixture, now: { .distantPast }
            )
            let result = await provider.fetchResult()
            #expect(provider.pollingLane == .serial("codex-app-server"))
            #expect(result.snapshot.freshness == .live)
            #expect(result.snapshot.planLabel == plan)
            #expect(result.cliVersion == "v0.171.0")
            #expect(result.snapshot.accountEmail == "pacemark@example.com")
            #expect(result.snapshot.bankedResets == 2)
            #expect(result.snapshot.codexResetCreditsField == .count(2))
            #expect(result.snapshot.identity == AccountIdentity.codex(accountID: "workspace-test").map(AccountIdentityOutcome.known))
            #expect(result.snapshot.windows.map(\.kind) == (
                plan == "pro"
                    ? [.fiveHour, .weekly, .other("GPT-5.3-Codex-Spark 5h")]
                    : [.weekly, .other("GPT-5.3-Codex-Spark 5h")]
            ))
            #expect(result.snapshot.windows.last?.resetSchedule == .scheduled(Date(timeIntervalSince1970: 2_000_000_000)))
            #expect(result.snapshot.bankedCreditDetails?.credits.first?.expiresAt?.timeIntervalSince1970 == 2_000_000_000)
            #expect(result.snapshot.bankedCreditDetails?.credits.last?.expiresAt == nil)
            _ = await provider.fetchResult()
            let launches = await fixture.launches
            #expect(launches.map(\.includeCreditDetails) == [false, true, false])
            let launched = try #require(launches.first)
            #expect(launched.environment["CODEX_HOME"] == path.rawPath)
            #expect(launched.home == path)
            #expect(launched.executable == "/fixture/bin/codex")
            #expect(CodexAppServerLaunch.strippedEnvironment.allSatisfy { launched.environment[$0] == nil })
        }
    }

    @Test func accountChangesAcrossTheUsageReadAreRefused() async throws {
        let home = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let path = try #require(CanonicalHomePath(trustedCanonical: home.path))
        let fixture = CodexConversationFixture(transcript(plan: "pro", afterID: "other-account"))
        let provider = CodexAppServerProvider(
            accountID: .borrowedHome(path), home: .init(path: path, source: .manual),
            resolveExecutable: { _ in "/fixture/bin/codex" }, conversation: fixture, now: { .distantPast }
        )
        let result = await provider.fetchResult()
        #expect(result == .identityUnreadable(for: .codex))
        #expect(result.snapshot.windows.isEmpty)
    }

    @Test func legacyPollingUsesInlineCreditsWithoutAnotherLaunch() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = try #require(CanonicalHomePath(trustedCanonical: directory.path))
        var reading = transcript(plan: "pro", credits: #"[{"expiresAt":2000000000},{"expiresAt":2000000600}]"#)
        reading.replies[.initialize] = reply(#"{"userAgent":"pacemark/0.153.0"}"#)
        let fixture = CodexConversationFixture(reading)
        let provider = CodexAppServerProvider(
            accountID: .borrowedHome(path), home: .init(path: path, source: .manual),
            resolveExecutable: { _ in "/fixture/bin/codex" }, conversation: fixture, now: { .distantPast }
        )
        let result = await provider.fetchResult()
        #expect(result.cliVersion == "v0.153.0")
        #expect(result.snapshot.bankedCreditDetails?.credits.map { $0.expiresAt?.timeIntervalSince1970 } == [2_000_000_000, 2_000_000_600])
        #expect(await fixture.launches.map(\.includeCreditDetails) == [false])
    }

    @Test func classifierDistinguishesSignedOutAPIKeyUnsupportedAndTransient() {
        var capture = transcript(plan: "pro")
        capture.replies[.accountBefore] = reply(#"{"account":null,"requiresOpenaiAuth":true}"#)
        #expect(CodexAppServerClassifier.classify(capture) == .failed(.signedOut))
        #expect(CodexAppServerFailure.signedOut.outcome(for: .manual) == .codexSignedOutInFolder)
        #expect(CodexAppServerFailure.signedOut.outcome(for: .t3Instance(instanceID: "codex", displayName: nil)) == .codexSignedOutInT3)

        capture.replies[.accountBefore] = reply(#"{"account":{"type":"apiKey"},"requiresOpenaiAuth":false}"#)
        #expect(CodexAppServerClassifier.classify(capture) == .failed(.nonSubscriptionLogin))

        capture = transcript(plan: "pro")
        capture.replies[.rateLimits] = Data(#"{"error":{"code":-32601}}"#.utf8)
        #expect(CodexAppServerClassifier.classify(capture) == .failed(.unsupportedServer))
        capture.replies[.rateLimits] = reply("{}")
        #expect(CodexAppServerClassifier.classify(capture) == .failed(.unsupportedServer))
        capture.replies.removeValue(forKey: .rateLimits)
        capture.timedOut = true
        #expect(CodexAppServerClassifier.classify(capture) == .failed(.transient(.deadline)))
        capture.overflowed = true
        #expect(CodexAppServerClassifier.classify(capture) == .failed(.transient(.overflow)))
    }

    enum RateLimitsRead: CaseIterable {
        case legacy, prerelease, background, buildMetadata, newerPrerelease, details, unknownVersion

        var initializeResult: String {
            switch self {
            case .legacy: #"{"userAgent":"pacemark/0.153.0"}"#
            case .prerelease: #"{"userAgent":"pacemark/0.154.0-alpha.1"}"#
            case .background, .details: #"{"userAgent":"pacemark/0.154.0"}"#
            case .buildMetadata: #"{"userAgent":"pacemark/0.154.0+build.01 (macOS)"}"#
            case .newerPrerelease: #"{"userAgent":"pacemark/0.154.1-alpha.1"}"#
            case .unknownVersion: "{}"
            }
        }

        var expectedParams: String {
            switch self {
            case .background, .buildMetadata, .newerPrerelease: #""excludeResetCreditDetails":true"#
            default: #""params":null"#
            }
        }
    }

    @Test(arguments: RateLimitsRead.allCases)
    func processSendsOnlyTheReadOnlyExchangeAndRefusesServerRequests(read: RateLimitsRead) async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // /bin/sh reads this fixture as the app-server argument. No executable fixture,
        // network, installed Codex or credential file is needed.
        let script = #"""
        IFS= read -r request || exit 1
        case "$request" in *'"method":"initialize"'*) ;; *) exit 2 ;; esac
        printf '%s\n' '{"method":"account/login/start","id":"server-request"}'
        IFS= read -r refusal || exit 3
        case "$refusal" in *'"code":-32601'*) ;; *) exit 4 ;; esac
        printf '%s\n' '{"id":1,"result":\#(read.initializeResult)}'
        IFS= read -r notification || exit 5
        case "$notification" in *'"method":"initialized"'*) ;; *) exit 6 ;; esac
        IFS= read -r before || exit 7
        case "$before" in *'"method":"account/read"'*) ;; *) exit 8 ;; esac
        case "$before" in *'"refreshToken":false'*) ;; *) exit 9 ;; esac
        printf '%s\n' '{"id":2,"result":{}}'
        IFS= read -r limits || exit 10
        case "$limits" in *'"method":"account/rateLimits/read"'*) ;; *) exit 11 ;; esac
        case "$limits" in *'\#(read.expectedParams)'*) ;; *) exit 12 ;; esac
        printf '%s\n' '{"id":3,"result":{}}'
        IFS= read -r after || exit 13
        case "$after" in *'"method":"account/read"'*) ;; *) exit 14 ;; esac
        case "$after" in *'"refreshToken":false'*) ;; *) exit 15 ;; esac
        printf '%s\n' '{"id":4,"result":{}}'
        """#
        try Data(script.utf8).write(to: directory.appendingPathComponent("app-server"))
        let path = try #require(CanonicalHomePath(trustedCanonical: directory.path))
        let capture = await CodexAppServerProcessConversation().converse(.init(
            executable: "/bin/sh", home: path, environment: ["PATH": "/usr/bin:/bin"],
            workingDirectory: directory.path, includeCreditDetails: read == .details, deadline: 30
        ))
        #expect(Set(capture.replies.keys) == Set(CodexAppServerStep.allCases))
        #expect(!capture.spawnFailed && !capture.timedOut && !capture.overflowed)
    }

    @Test func redemptionInventoryRequiresMatchingIdentityAndKeepsUnavailableRowsForConfirmation() throws {
        let owner = try #require(AccountIdentity.codex(accountID: "workspace-test"))
        let expiry = Date(timeIntervalSince1970: 2_000_000_000)
        let operation = CodexResetOperation(event: .init(owner: owner, expiry: expiry)) { _, _ in .resolved(.declined) }
        let credits = #"[{"id":"unknown-date","status":"available"},{"id":"gone","status":"redeemed","expiresAt":2000000000},{"id":"available-credit","status":"available","expiresAt":2000000000}]"#
        let changed = transcript(plan: "pro", afterID: "other-account", credits: credits)
        let live = transcript(plan: "pro", credits: credits)
        #expect(throws: ExpiringResetResult.stopped(.identityChanged)) { try operation.inventory(from: changed).get() }
        let inventory = try operation.inventory(from: live).get()
        #expect(inventory.available.map(\.id) == ["unknown-date", "available-credit"])
        #expect(inventory.rows.first { $0.id == "gone" }?.status == "redeemed")
        #expect(inventory.available.first?.expiry == nil)
        #expect(inventory.available.last?.expiry == expiry)
    }

    @Test func aCountOnlyZeroBalanceIsNotACompleteInventory() throws {
        let owner = try #require(AccountIdentity.codex(accountID: "workspace-test"))
        let operation = CodexResetOperation(event: .init(owner: owner, expiry: .distantPast), selectsCreditOnServer: true) {
            _, _ in .resolved(.declined)
        }
        var reading = transcript(plan: "pro")
        reading.replies[.rateLimits] = reply(#"{"accountId":"workspace-test","rateLimits":{},"rateLimitResetCredits":{"availableCount":0,"credits":null}}"#)
        let inventory = try operation.inventory(from: reading).get()
        #expect(inventory.count == 0 && inventory.rows.isEmpty && !inventory.isComplete)
    }

    enum WireResponse: String, CaseIterable {
        case reset, alreadyRedeemed, nothingToReset, noCredit, unknown, methodMissing, invalidParams
        case busy, throttled, serverError, badGateway, unavailable, auth, timeout, lost

        var reply: String {
            switch self {
            case .methodMissing: #"{"id":5,"error":{"code":-32601}}"#
            case .invalidParams: #"{"id":5,"error":{"code":-32602}}"#
            case .busy: #"{"id":5,"error":{"code":-32001}}"#
            case .throttled: #"{"id":5,"error":{"code":-32603,"data":{"httpStatusCode":429}}}"#
            case .serverError: #"{"id":5,"error":{"code":-32603,"data":{"httpStatusCode":500}}}"#
            case .badGateway: #"{"id":5,"error":{"code":-32603,"data":{"httpStatusCode":502}}}"#
            case .unavailable: #"{"id":5,"error":{"code":-32603,"data":{"httpStatusCode":503}}}"#
            case .auth: #"{"id":5,"error":{"code":-32603,"data":{"httpStatusCode":401}}}"#
            case .timeout: #"{"id":5,"error":{"code":-32603,"data":{"httpStatusCode":408}}}"#
            case .lost: ""
            default: #"{"id":5,"result":{"outcome":"\#(rawValue)"}}"#
            }
        }

        var expected: ExpiringResetResult {
            switch self {
            case .reset, .alreadyRedeemed: .used
            case .nothingToReset: .waitingForEligibleLimit
            case .noCredit: .stopped(.noCredit)
            case .unknown: .unconfirmed(.transient("Couldn’t use the reset. Try again."))
            case .methodMissing, .invalidParams: .stopped(.updateCodex)
            case .busy: .retry(.transient("Codex app-server is busy"))
            case .throttled, .serverError, .badGateway, .unavailable:
                .retry(.transient("Codex reset service is temporarily unavailable"))
            case .auth: .stopped(.signIn)
            case .timeout: .unconfirmed(.transient("Codex reset service is temporarily unavailable"))
            case .lost: .unconfirmed(.transient("Codex reset reply was interrupted"))
            }
        }
    }

    @Test(arguments: [nil, "pacemark/0.172.0+", "pacemark/0.142.0", "pacemark/0.143.0-alpha",
                      "pacemark/0.143.0", "pacemark/0.143.0+fixture", "codex-cli 0.172.0"] as [String?])
    func stdioRedemptionRequiresCompatibleCLI(banner: String?) async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owner = try #require(AccountIdentity.codex(accountID: "workspace-test"))
        let supportsCreditID = ["pacemark/0.143.0", "pacemark/0.143.0+fixture", "codex-cli 0.172.0"].contains(banner)
        let key = UUID()
        let launch = try redemptionFixture(in: directory, response: WireResponse.reset.reply, key: key, banner: banner)
        let operation = CodexResetOperation(event: .init(owner: owner, expiry: .distantFuture)) { inventory, send in
            #expect(supportsCreditID)
            return send(inventory.available.first?.id ?? "", key)
        }
        let result = await CodexAppServerProcessConversation().converse(launch, redeeming: operation)
        #expect(operation.outcome(from: result) == (supportsCreditID ? .used : .stopped(.updateCodex)))
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("mutations").path) == supportsCreditID)
    }

    @Test(arguments: ["{}", #"{"userAgent":"codex-cli unknown"}"#])
    func missingOrOddVersionDoesNotHideAuthOrTimeout(initialize: String) throws {
        let owner = try #require(AccountIdentity.codex(accountID: "workspace-test"))
        let operation = CodexResetOperation(event: .init(owner: owner, expiry: .distantFuture)) { _, _ in .resolved(.declined) }
        var reading = transcript(plan: "pro")
        reading.replies[.initialize] = reply(initialize)
        reading.replies[.accountBefore] = reply(#"{"account":null,"requiresOpenaiAuth":true}"#)
        #expect(operation.outcome(from: reading) == .stopped(.signIn))
        reading = .init(replies: [.initialize: reply(initialize)], timedOut: true)
        #expect(operation.outcome(from: reading) == .retry(.transient("Couldn’t read Codex reset details")))
    }

    @Test(arguments: WireResponse.allCases)
    func stdioRedemptionUsesFreshDetailsAndOneExactRPC(response: WireResponse) async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owner = try #require(AccountIdentity.codex(accountID: "workspace-test"))
        let expiry = Date(timeIntervalSince1970: 2_000_000_000)
        let key = UUID()
        let launch = try redemptionFixture(in: directory, response: response.reply, key: key)
        let operation = CodexResetOperation(event: .init(owner: owner, expiry: expiry)) { inventory, send in
            guard let credit = inventory.available.first, credit.expiry == expiry else { return .resolved(.declined) }
            return send(credit.id, key)
        }
        let result = await CodexAppServerProcessConversation().converse(launch, redeeming: operation)
        #expect(operation.outcome(from: result) == response.expected)
        let writes = try String(contentsOf: directory.appendingPathComponent("mutations"), encoding: .utf8)
        #expect(writes.split(separator: "\n").count == 1)
    }

    @Test(arguments: [nil, "codex-cli unknown", "pacemark/0.140.9", "pacemark/0.141.0-rc.1",
                      "pacemark/0.141.0", "pacemark/0.142.0", "pacemark/0.143.0"] as [String?])
    func stdioManualRedemptionOmitsCreditIDWhenCodexOnlyReportsABalance(banner: String?) async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owner = try #require(AccountIdentity.codex(accountID: "workspace-test"))
        let key = UUID()
        let supported = ["pacemark/0.141.0", "pacemark/0.142.0", "pacemark/0.143.0"].contains(banner)
        let launch = try redemptionFixture(in: directory, response: WireResponse.reset.reply, key: key,
                                           banner: banner, countOnly: true)
        let operation = CodexResetOperation(event: .init(owner: owner, expiry: .distantPast), selectsCreditOnServer: true) {
            inventory, send in
            #expect(supported)
            #expect(inventory.count == 1 && inventory.rows.isEmpty)
            return send(nil, key)
        }
        let result = await CodexAppServerProcessConversation().converse(launch, redeeming: operation)
        #expect(operation.outcome(from: result) == (supported ? .used : .stopped(.updateCodex)))
        let mutations = directory.appendingPathComponent("mutations")
        guard supported else {
            #expect(!FileManager.default.fileExists(atPath: mutations.path))
            return
        }
        let writes = try String(contentsOf: mutations, encoding: .utf8)
        #expect(writes.split(separator: "\n").count == 1)
        #expect(!writes.contains("creditId"))
    }

    @Test func stdioCountOnlyInventoryAllowsAnExactTargetedReplay() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owner = try #require(AccountIdentity.codex(accountID: "workspace-test"))
        let key = UUID()
        let launch = try redemptionFixture(in: directory, response: WireResponse.alreadyRedeemed.reply, key: key,
                                           countOnly: true, targeted: true)
        let operation = CodexResetOperation(event: .init(owner: owner, expiry: .distantFuture)) { inventory, send in
            #expect(inventory.count == 1 && !inventory.isComplete)
            return send("fixture-credit", key)
        }
        let result = await CodexAppServerProcessConversation().converse(launch, redeeming: operation)
        #expect(operation.outcome(from: result) == .used)
        let writes = try String(contentsOf: directory.appendingPathComponent("mutations"), encoding: .utf8)
        #expect(writes.split(separator: "\n").count == 1)
    }

    enum Cutoff: CaseIterable { case expiry, probeDeadline, both }

    @Test(arguments: Cutoff.allCases)
    func stdioRedemptionNeverWritesPastExpiryOrProbeDeadline(cutoff: Cutoff) async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owner = try #require(AccountIdentity.codex(accountID: "workspace-test"))
        let expired = cutoff != .probeDeadline
        let expiry = Date().addingTimeInterval(expired ? -1 : 600)
        let key = UUID()
        let launch = try redemptionFixture(in: directory, response: WireResponse.reset.reply, key: key)
        let clock = ProbeClock()
        let operation = CodexResetOperation(event: .init(owner: owner, expiry: expiry)) { inventory, send in
            if cutoff != .expiry { clock.advance(past: launch.deadline) }
            return send(inventory.available.first?.id ?? "", key)
        }
        let conversation = CodexAppServerProcessConversation(monotonicNow: { clock.now })
        let result = await conversation.converse(launch, redeeming: operation)
        #expect(operation.outcome(from: result) == (expired ? .declined : .retry(.transient("Codex reset check timed out"))))
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("mutations").path))
    }

    @Test func signedOutAPIKeyAndUnrelatedHomesCannotRedeem() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = try #require(CanonicalHomePath(trustedCanonical: directory.path))
        let owner = try #require(AccountIdentity.codex(accountID: "workspace-test"))
        let operation = CodexResetOperation(event: .init(owner: owner, expiry: .distantFuture)) { _, _ in
            Issue.record("Unauthorized home reached the consume gate")
            return .resolved(.declined)
        }
        let fixture = CodexConversationFixture(transcript(plan: "pro"))
        let transport = CodexExpiringResetTransport(conversation: fixture) { _ in
            Issue.record("Unauthorized home resolved a real executable")
            return nil
        }
        let attached = ProviderAccount(borrowing: .init(path: path, source: .manual), providerID: .codex, label: "Fixture")
        #expect(await transport.attempt(operation, account: attached) == .declined)
        #expect(await transport.attempt(operation, account: .builtIn(for: .claude)) == .declined)
        #expect(await fixture.launches.isEmpty)

        var reading = transcript(plan: "pro")
        reading.replies[.accountBefore] = reply(#"{"account":null,"requiresOpenaiAuth":true}"#)
        #expect(operation.outcome(from: reading) == .stopped(.signIn))
        reading.replies[.accountBefore] = reply(#"{"account":{"type":"apiKey"},"requiresOpenaiAuth":false}"#)
        #expect(operation.outcome(from: reading) == .stopped(.subscriptionRequired))
        reading = transcript(plan: "pro")
        reading.replies[.accountAfter] = reply(#"{"account":null,"requiresOpenaiAuth":true}"#)
        #expect(operation.outcome(from: reading) == .stopped(.signIn))
        #expect(operation.outcome(from: .init()) == .stopped(.couldNotStart))
        #expect(operation.outcome(from: .init(timedOut: true)) == .retry(.transient("Couldn’t read Codex reset details")))
    }

    private func redemptionFixture(
        in directory: URL, response: String, key: UUID, banner: String? = "pacemark/0.172.0", countOnly: Bool = false,
        targeted: Bool = false
    ) throws -> CodexAppServerLaunch {
        let initialize = banner.map { #"{"userAgent":"\#($0)"}"# } ?? "{}"
        let credits = countOnly ? "" : #","credits":[{"id":"fixture-credit","status":"available","expiresAt":2000000000}]"#
        let creditCheck = countOnly && !targeted
            ? #"case "$consume" in *'"creditId"'*) exit 13 ;; esac"#
            : #"case "$consume" in *'"creditId":"fixture-credit"'*) ;; *) exit 13 ;; esac"#
        let script = #"""
        IFS= read -r request || exit 1
        case "$request" in *'"method":"initialize"'*) ;; *) exit 2 ;; esac
        printf '%s\n' '{"id":1,"result":\#(initialize)}'
        IFS= read -r notification || exit 3
        case "$notification" in *'"method":"initialized"'*) ;; *) exit 4 ;; esac
        account='{"account":{"type":"chatgpt"},"requiresOpenaiAuth":true,"userId":"user-test","workspaceRouting":{"chatgptAccountId":"workspace-test"}}'
        IFS= read -r before || exit 5
        case "$before" in *'"method":"account/read"'*) ;; *) exit 6 ;; esac
        printf '{"id":2,"result":%s}\n' "$account"
        IFS= read -r limits || exit 7
        case "$limits" in *'"params":null'*) ;; *) exit 8 ;; esac
        printf '%s\n' '{"id":3,"result":{"accountId":"workspace-test","rateLimits":{},"rateLimitResetCredits":{"availableCount":1\#(credits)}}}'
        IFS= read -r after || exit 9
        case "$after" in *'"method":"account/read"'*) ;; *) exit 10 ;; esac
        printf '{"id":4,"result":%s}\n' "$account"
        IFS= read -r consume || exit 0
        case "$consume" in *'"method":"account/rateLimitResetCredit/consume"'*) ;; *) exit 11 ;; esac
        case "$consume" in *'"id":5'*) ;; *) exit 12 ;; esac
        \#(creditCheck)
        case "$consume" in *'"idempotencyKey":"\#(key.uuidString)"'*) ;; *) exit 14 ;; esac
        printf '%s\n' "$consume" >> mutations
        if [ -n '\#(response)' ]; then printf '%s\n' '\#(response)'; fi
        """#
        try Data(script.utf8).write(to: directory.appendingPathComponent("app-server"))
        let home = try #require(CanonicalHomePath(trustedCanonical: directory.path))
        return .init(executable: "/bin/sh", home: home, environment: ["PATH": "/usr/bin:/bin"],
                     workingDirectory: directory.path, includeCreditDetails: true, deadline: 30)
    }

    private final class ProbeClock: Sendable {
        private let offset = Mutex(Duration.zero)
        var now: ContinuousClock.Instant { ContinuousClock.now.advanced(by: offset.withLock { $0 }) }
        func advance(past seconds: TimeInterval) { offset.withLock { $0 += .seconds(seconds + 1) } }
    }

    private func transcript(plan: String, afterID: String = "workspace-test", credits: String = "null") -> CodexAppServerTranscript {
        let weekly = #"{"usedPercent":15,"windowDurationMins":10080,"resetsAt":2000000000}"#
        let fiveHour = #"{"usedPercent":44,"windowDurationMins":300,"resetsAt":2000000000}"#
        let main = """
        {"limitId":"codex","limitName":null,"normalModelSlug":null,"planType":"\(plan)",
         "primary":\(plan == "prolite" ? weekly : fiveHour),"secondary":\(plan == "prolite" ? "null" : weekly),
         "credits":{"hasCredits":false,"unlimited":false,"balance":null}}
        """
        let rates = """
        {"ordinaryUsageAllowed":true,"accountId":"workspace-test","rateLimits":\(main),
         "rateLimitsByLimitId":{"codex":\(main),"spark":{"limitId":"spark","limitName":"GPT-5.3-Codex-Spark",
         "primary":\(fiveHour),"secondary":null}},"rateLimitResetCredits":{"availableCount":2,"credits":\(credits)}}
        """
        func account(_ id: String) -> String {
            """
            {"account":{"type":"chatgpt","email":" Pacemark@Example.com ","planType":"\(plan)","workspaceName":null},
             "requiresOpenaiAuth":true,"userId":"user-test","workspaceRouting":{"chatgptAccountId":"\(id)"}}
            """
        }
        return .init(replies: [
            .initialize: reply(#"{"platformFamily":"unix","platformOs":"macos","userAgent":"pacemark/0.171.0 (Mac OS 27.0; arm64) fixture"}"#),
            .accountBefore: reply(account("workspace-test")), .rateLimits: reply(rates),
            .accountAfter: reply(account(afterID)),
        ])
    }

    private func reply(_ result: String) -> Data { Data("{\"result\":\(result)}".utf8) }
}

private actor CodexConversationFixture: CodexAppServerConversing {
    let fixture: CodexAppServerTranscript
    private(set) var launches: [CodexAppServerLaunch] = []
    let details: CodexAppServerTranscript?
    init(_ fixture: CodexAppServerTranscript, details: CodexAppServerTranscript? = nil) {
        self.fixture = fixture
        self.details = details
    }

    func converse(_ launch: CodexAppServerLaunch) -> CodexAppServerTranscript {
        launches.append(launch)
        return launch.includeCreditDetails ? details ?? fixture : fixture
    }
}
