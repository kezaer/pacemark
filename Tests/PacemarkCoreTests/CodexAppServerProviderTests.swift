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

    // P15
    @Test(arguments: [AccountID.primary, AccountID("owned-codex")])
    func codexUsageDoesNotReadAStoredCredential(accountID: AccountID) async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let home = directory.appendingPathComponent("account", isDirectory: true)
        // An installed client can use its own store without any local sign-in file.
        let fixture = CodexConversationFixture(transcript(plan: "pro"))
        let provider = CodexAppServerProvider(
            accountID: accountID, home: .local(home),
            resolveExecutable: { _ in "/fixture/bin/codex" }, conversation: fixture, now: { .distantPast }
        )
        let snapshot = await provider.fetchSnapshot()
        #expect(snapshot.freshness == .live)
        #expect(snapshot.accountEmail == "pacemark@example.com")
        #expect(snapshot.planLabel == "pro")
        #expect(snapshot.bankedResets == 2)
        #expect(snapshot.windows.count == 3)
        #expect(await fixture.launches.first?.environment["CODEX_HOME"] == home.path)
        #expect(!FileManager.default.fileExists(atPath: home.path))
    }

    @Test func missingCodexCLIUsesTheInstallStateEvenBeforeTheDefaultHomeExists() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = CodexConversationFixture(.init())
        let provider = CodexAppServerProvider(
            accountID: .primary, home: .local(directory.appendingPathComponent("missing-home")),
            resolveExecutable: { _ in nil }, conversation: fixture, now: { .distantPast }
        )
        let snapshot = await provider.fetchSnapshot()
        #expect(snapshot.freshness == .stale(.providerSetup(.codexCLIMissing)))
        #expect(!snapshot.accountHealth.needsSignIn)
        #expect(await fixture.launches.isEmpty)
    }

    @Test func appServerFailureRetriesUntilTheOfficialClientConfirmsSignOut() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var failed = transcript(plan: "pro")
        failed.replies[.rateLimits] = Data(#"{"error":{"code":-32603,"data":{"status":401}}}"#.utf8)
        let fixture = CodexConversationFixture(failed)
        let provider = CodexAppServerProvider(
            accountID: .primary, home: .local(directory),
            resolveExecutable: { _ in "/fixture/bin/codex" }, conversation: fixture, now: { .distantPast }
        )

        let unavailable = await provider.fetchSnapshot()
        #expect(unavailable.freshness == .stale(.providerSetup(.codexAppServerUnavailable)))
        #expect(!unavailable.accountHealth.needsSignIn)
        await fixture.replace(with: transcript(plan: "pro"))
        #expect(await provider.fetchSnapshot().freshness == .live)

        failed.replies[.accountBefore] = reply(#"{"account":null,"requiresOpenaiAuth":true}"#)
        await fixture.replace(with: failed)
        let signedOut = await provider.fetchSnapshot()
        #expect(signedOut.freshness == .stale(.providerSetup(.codexAuthAbsent)))
        #expect(signedOut.accountHealth.needsSignIn)
    }

    @Test func olderServerWithNoWorkspaceIDKeepsValidPartialUsage() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var reading = transcript(plan: "pro")
        let account = reply(#"{"account":{"type":"chatgpt","email":" Person@EXAMPLE.COM ","planType":"pro"},"requiresOpenaiAuth":true}"#)
        reading.replies[.accountBefore] = account
        reading.replies[.accountAfter] = account
        reading.replies[.rateLimits] = reply(#"""
        {"rateLimits":{"planType":"plus","primary":{"usedPercent":"invalid"},
         "secondary":{"usedPercent":15,"windowDurationMins":10080,"resetsAt":2000000000}}}
        """#)
        let provider = CodexAppServerProvider(
            accountID: .primary, home: .local(directory), resolveExecutable: { _ in "/fixture/bin/codex" },
            conversation: CodexConversationFixture(reading), now: { .distantPast }
        )
        let snapshot = await provider.fetchSnapshot()
        #expect(snapshot.freshness == .live)
        #expect(snapshot.identity == .absent)
        #expect(snapshot.accountEmail == "person@example.com")
        #expect(snapshot.planLabel == "pro")
        #expect(snapshot.windows.map(\.kind) == [.weekly])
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
        #expect(CodexAppServerClassifier.classify(capture) == .failed(.unrecognizedResponse))
        capture.replies.removeValue(forKey: .rateLimits)
        capture.timedOut = true
        #expect(CodexAppServerClassifier.classify(capture) == .failed(.transient(.deadline)))
        capture.overflowed = true
        #expect(CodexAppServerClassifier.classify(capture) == .failed(.transient(.overflow)))
    }

    @Test func usageReportDistinguishesCodexResponseShapeFromUnsupportedRPC() async throws {
        let home = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        var capture = transcript(plan: "pro")
        capture.replies[.rateLimits] = reply(#"{"usage":{"windows":[]}}"#)
        let conversation = CodexConversationFixture(capture)
        let provider = CodexAppServerProvider(
            accountID: .primary, home: .local(home),
            resolveExecutable: { _ in "/fixture/bin/codex" }, conversation: conversation, now: { .distantPast }
        )
        func report(_ result: UsageProviderFetchResult) throws -> AgentPaceEntry {
            let account = AgentPaceAccountInput(
                account: .builtIn(for: .codex), userLabel: "", ordinal: 1,
                homeURL: home, userHome: home.deletingLastPathComponent(), snapshot: result.snapshot
            )
            return try #require(AgentPaceReport.entries(.init(accounts: [account], now: .distantPast), provider: .codex).first)
        }

        let changed = await provider.fetchResult()
        #expect(changed.cliVersion == "v0.171.0")
        #expect(changed.snapshot.freshness == .stale(.providerSetup(.codexAppServerResponseUnrecognized)))
        #expect(ProviderSetupOutcome.codexAppServerResponseUnrecognized.message == ProviderSetupOutcome.codexAppServerUnsupported.message)
        let malformed = try report(changed)
        #expect(malformed.unreadable == .unavailable)
        #expect(malformed.detail?.code == "codex_app_server_response_unrecognized")
        #expect(malformed.detail?.message.contains("Pacemark's decoder could not interpret the response") == true)
        #expect(malformed.detail?.message.contains("report this as a Pacemark bug and include the Codex CLI version") == true)

        capture.replies[.rateLimits] = Data(#"{"error":{"code":-32601}}"#.utf8)
        await conversation.replace(with: capture)
        let rejected = await provider.fetchResult()
        #expect(rejected.snapshot.freshness == .stale(.providerSetup(.codexAppServerUnsupported)))
        let unsupported = try report(rejected)
        #expect(unsupported.unreadable == .unavailable)
        #expect(unsupported.detail?.code == "codex_app_server_unsupported")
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

    // P15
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

    enum WireResponse: String, CaseIterable {
        case reset, alreadyRedeemed, nothingToReset, noCredit, unknown, methodMissing, invalidParams, busy, auth, timeout, lost

        var reply: String {
            switch self {
            case .methodMissing: #"{"id":5,"error":{"code":-32601}}"#
            case .invalidParams: #"{"id":5,"error":{"code":-32602}}"#
            case .busy: #"{"id":5,"error":{"code":-32001}}"#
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
            case .unknown: .stopped(.unexpectedReply)
            case .methodMissing, .invalidParams: .stopped(.updateCodex)
            case .busy: .retry(.transient("Codex app-server is busy"))
            case .auth: .retry(.transient("Codex reset service is temporarily unavailable"))
            case .timeout: .unconfirmed(.transient("Codex reset service is temporarily unavailable"))
            case .lost: .unconfirmed(.transient("Codex reset reply was interrupted"))
            }
        }
    }

    @Test(arguments: ["0.140.9", "0.141.0-alpha.1", "0.141.0", "0.141.0+fixture", "0.141.1-alpha.1"])
    func manualResetUsesTheVersionGateAndSendsOnlyTheIdempotencyKey(version: String) async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let launch = try manualResetFixture(in: directory, version: version)
        let key = UUID()
        let clock = ProbeClock()
        let transcript = await CodexAppServerProcessConversation(monotonicNow: { clock.now })
            .consume(launch, idempotencyKey: key)
        let request = directory.appendingPathComponent("request")
        if ["0.140.9", "0.141.0-alpha.1"].contains(version) {
            #expect(CodexManualResetTransport.result(from: transcript) == .failure(.providerSetup(.codexAppServerUnsupported)))
            #expect(!FileManager.default.fileExists(atPath: request.path))
        } else {
            let envelope = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: request)) as? [String: Any])
            #expect(envelope["method"] as? String == "account/rateLimitResetCredit/consume")
            #expect(envelope["params"] as? [String: String] == ["idempotencyKey": key.uuidString])
            #expect(CodexManualResetTransport.result(from: transcript) == .success(.reset))
        }
    }

    @Test(arguments: WireResponse.allCases)
    func manualResetTranslatesProtocolOutcomes(response: WireResponse) {
        typealias Outcome = CodexManualResetTransport.Outcome
        let transcript = CodexAppServerTranscript(replies: [.initialize: reply(#"{"userAgent":"codex-cli/0.141.0"}"#)],
                                                  consumeSent: true,
                                                  consumeReply: response == .lost ? nil : Data(response.reply.utf8))
        let result = CodexManualResetTransport.result(from: transcript)
        if let outcome = Outcome(rawValue: response.rawValue) {
            #expect(result == .success(outcome))
        } else {
            switch response {
            case .methodMissing, .invalidParams:
                #expect(result == .failure(.providerSetup(.codexAppServerUnsupported)))
            default:
                guard case .failure(let reason) = result else { Issue.record("Expected a failure"); return }
                #expect(!reason.isPermanent)
            }
        }
    }

    @Test(arguments: [.manual, .t3Instance(instanceID: "100", displayName: "100")] as [BorrowedHomeSource])
    func resetTransportsUseTheAttachedHomeFromUsageReads(source: BorrowedHomeSource) async throws {
        struct Conversation: CodexResetConsuming {
            let usageLaunch: CodexAppServerLaunch
            let key: UUID

            func consume(_ launch: CodexAppServerLaunch, idempotencyKey: UUID) async -> CodexAppServerTranscript {
                #expect(launch.home == usageLaunch.home)
                #expect(launch.environment["CODEX_HOME"] == usageLaunch.environment["CODEX_HOME"])
                #expect(launch.environment["PATH"] == usageLaunch.environment["PATH"])
                #expect(CodexAppServerLaunch.strippedEnvironment.allSatisfy { launch.environment[$0] == nil })
                #expect(launch.executable == usageLaunch.executable)
                #expect(launch.workingDirectory == usageLaunch.workingDirectory)
                #expect(idempotencyKey == key)
                return .init(consumeReply: Data(WireResponse.reset.reply.utf8))
            }
        }
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = try #require(BorrowedHomePaths.existingDirectory(directory))
        let home = BorrowedHome(path: path, source: source, preferredExecutable: "/fixture/bin/codex")
        let account = ProviderAccount(borrowing: home, providerID: .codex, label: "100")
        let fixture = CodexConversationFixture(transcript(plan: "pro"))
        let loginPath: @Sendable (String) -> String = { _ in "/fixture/bin:/usr/bin:/bin" }
        let provider = CodexAppServerProvider(
            accountID: account.id, home: home, resolveExecutable: { $0.preferredExecutable },
            conversation: fixture, now: { .distantPast }, loginPath: loginPath
        )
        _ = await provider.fetchResult()
        let usageLaunch = try #require(await fixture.launches.first)
        #expect(usageLaunch.environment["CODEX_HOME"] == path.rawPath)
        let key = UUID()
        let transport = CodexManualResetTransport(
            conversation: Conversation(usageLaunch: usageLaunch, key: key), loginPath: loginPath,
            resolveExecutable: {
                #expect($0 == home)
                return $0.preferredExecutable
            }
        )
        #expect(await transport.consume(account: account, key: key) == .success(.reset))

        let automatic = CodexConversationFixture(.init(redemptionResult: .declined))
        let expiring = CodexExpiringResetTransport(conversation: automatic, loginPath: loginPath, resolveExecutable: {
            #expect($0 == home)
            return $0.preferredExecutable
        })
        let owner = try #require(AccountIdentity.codex(accountID: "workspace-test"))
        let operation = CodexResetOperation(event: .init(owner: owner, expiry: .distantFuture)) { _, _ in .resolved(.declined) }
        #expect(await expiring.attempt(operation, account: account) == .declined)
        let launch = try #require(await automatic.launches.first)
        #expect(launch.home == usageLaunch.home)
        #expect(launch.environment == usageLaunch.environment)
        #expect(launch.executable == usageLaunch.executable)
        #expect(launch.workingDirectory == usageLaunch.workingDirectory)
        #expect(launch.includeCreditDetails)
    }

    private struct UnexpectedManualConversation: CodexResetConsuming {
        func consume(_ launch: CodexAppServerLaunch, idempotencyKey: UUID) async -> CodexAppServerTranscript {
            Issue.record("Ineligible account reached the manual reset conversation")
            return .init()
        }
    }

    @Test func manualTransportRefusesOtherProvidersBeforeResolvingCodex() async {
        let transport = CodexManualResetTransport(conversation: UnexpectedManualConversation(), resolveExecutable: { _ in
            Issue.record("Non-Codex account reached executable resolution")
            return nil
        })
        #expect(await transport.consume(account: .builtIn(for: .claude), key: UUID()) == .failure(.transient("Codex app-server is unavailable")))
    }

    enum HomeChange: CaseIterable {
        case deleted, replacedWithSymlink
    }

    @Test(arguments: [.manual, .t3Instance(instanceID: "100", displayName: "100")] as [BorrowedHomeSource], HomeChange.allCases)
    func manualTransportRefusesAnInvalidAttachedHomeBeforeResolvingCodex(source: BorrowedHomeSource, change: HomeChange) async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let selected = directory.appendingPathComponent("selected")
        try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: false)
        let path = try #require(BorrowedHomePaths.existingDirectory(selected))
        let account = ProviderAccount(borrowing: .init(path: path, source: source), providerID: .codex, label: "Fixture")
        try FileManager.default.removeItem(at: selected)
        if change == .replacedWithSymlink {
            let otherHome = directory.appendingPathComponent("other")
            try FileManager.default.createDirectory(at: otherHome, withIntermediateDirectories: false)
            try FileManager.default.createSymbolicLink(at: selected, withDestinationURL: otherHome)
        }
        let transport = CodexManualResetTransport(conversation: UnexpectedManualConversation(), resolveExecutable: { _ in
            Issue.record("An invalid attached home reached executable resolution")
            return nil
        })
        #expect(await transport.consume(account: account, key: UUID()) == .failure(.transient("Codex app-server is unavailable")))
    }

    @Test(arguments: [true, false])
    func resetTransportsRecheckTheAttachedHomeAfterResolvingTheLoginPath(automatic: Bool) async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let selected = directory.appendingPathComponent("selected")
        try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: false)
        let path = try #require(BorrowedHomePaths.existingDirectory(selected))
        let source = BorrowedHomeSource.t3Instance(instanceID: "100", displayName: "100")
        let account = ProviderAccount(borrowing: .init(path: path, source: source), providerID: .codex, label: "100")
        let loginPath: @Sendable (String) -> String = { fallback in
            do {
                try FileManager.default.removeItem(at: selected)
                try FileManager.default.createSymbolicLink(at: selected, withDestinationURL: directory)
            } catch {
                Issue.record("Could not replace the fixture home: \(error)")
            }
            return fallback
        }
        if automatic {
            let fixture = CodexConversationFixture(.init())
            let transport = CodexExpiringResetTransport(
                conversation: fixture, loginPath: loginPath, resolveExecutable: { _ in "/fixture/bin/codex" }
            )
            let owner = try #require(AccountIdentity.codex(accountID: "workspace-test"))
            let operation = CodexResetOperation(event: .init(owner: owner, expiry: .distantFuture)) { _, _ in .resolved(.declined) }
            #expect(await transport.attempt(operation, account: account) == .stopped(.couldNotStart))
            #expect(await transport.attempt(operation, account: account) == .stopped(.couldNotStart))
            #expect(await fixture.launches.isEmpty)
        } else {
            let transport = CodexManualResetTransport(
                conversation: UnexpectedManualConversation(), loginPath: loginPath, resolveExecutable: { _ in "/fixture/bin/codex" }
            )
            #expect(await transport.consume(account: account, key: UUID()) == .failure(.transient("Codex app-server is unavailable")))
        }
    }

    @Test func automaticConversationRefusesRetargetedHomeAtSpawn() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let selected = directory.appendingPathComponent("selected")
        try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: false)
        let path = try #require(BorrowedHomePaths.existingDirectory(selected))
        let launch = CodexAppServerLaunch(executable: "/usr/bin/true", home: path, environment: [:],
                                         workingDirectory: directory.path, deadline: 1)
        try FileManager.default.removeItem(at: selected)
        try FileManager.default.createSymbolicLink(at: selected, withDestinationURL: directory)
        let owner = try #require(AccountIdentity.codex(accountID: "workspace-test"))
        let operation = CodexResetOperation(event: .init(owner: owner, expiry: .distantFuture)) { _, _ in .resolved(.declined) }
        let transcript = await CodexAppServerProcessConversation().converse(launch, redeeming: operation)
        #expect(transcript.spawnFailed)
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
        let clock = ProbeClock()
        let result = await CodexAppServerProcessConversation(monotonicNow: { clock.now }).converse(launch, redeeming: operation)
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
        let clock = ProbeClock()
        let result = await CodexAppServerProcessConversation(monotonicNow: { clock.now }).converse(launch, redeeming: operation)
        #expect(operation.outcome(from: result) == response.expected)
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

    @Test func signedOutAPIKeyAndOtherProvidersCannotRedeem() async throws {
        let owner = try #require(AccountIdentity.codex(accountID: "workspace-test"))
        let operation = CodexResetOperation(event: .init(owner: owner, expiry: .distantFuture)) { _, _ in
            Issue.record("Unauthorized home reached the consume gate")
            return .resolved(.declined)
        }
        let fixture = CodexConversationFixture(transcript(plan: "pro"))
        let transport = CodexExpiringResetTransport(conversation: fixture, resolveExecutable: { _ in
            Issue.record("Unauthorized home resolved a real executable")
            return nil
        })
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

    @Test(.enabled(if: ProcessInfo.processInfo.environment["PACEMARK_CODEX_SCHEMA"] != nil))
    func installedCodexSchemaMatchesPacemark() async throws {
        let schemaPath = try #require(ProcessInfo.processInfo.environment["PACEMARK_CODEX_SCHEMA"])
        let schema = URL(fileURLWithPath: schemaPath)
        func object(_ data: Data) throws -> [String: Any] {
            try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let client = try object(Data(contentsOf: schema.appendingPathComponent("ClientRequest.json")))
        let requests = try #require(client["oneOf"] as? [[String: Any]])
        let definitions = try #require(client["definitions"] as? [String: [String: Any]])
        func accepts(_ request: [String: Any], params: [String: Any], definition: String?) throws {
            let method = try #require(request["method"] as? String)
            let entry = try #require(requests.first { entry in
                let properties = entry["properties"] as? [String: [String: Any]]
                return properties?["method"]?["enum"] as? [String] == [method]
            })
            let properties = try #require(entry["properties"] as? [String: [String: Any]])
            let required = try #require(entry["required"] as? [String])
            #expect(Set(required).isSubset(of: request.keys))
            #expect(Set(request.keys).isSubset(of: properties.keys))
            #expect(request["id"] is Int)
            let alternatives = try #require(definitions["RequestId"]?["anyOf"] as? [[String: Any]])
            #expect(alternatives.contains { $0["type"] as? String == "integer" })
            let paramsSchema = try #require(properties["params"])
            let choices = paramsSchema["anyOf"] as? [[String: Any]] ?? [paramsSchema]
            guard let definition else {
                #expect(request["params"] is NSNull)
                #expect(choices.contains { $0["type"] as? String == "null" })
                return
            }
            #expect(choices.contains { $0["$ref"] as? String == "#/definitions/\(definition)" })
            let shape = try #require(definitions[definition])
            let fields = try #require(shape["properties"] as? [String: [String: Any]])
            #expect(Set(shape["required"] as? [String] ?? []).isSubset(of: params.keys))
            for (name, value) in params {
                let field = try #require(fields[name])
                let types = field["type"] as? [String] ?? [field["type"] as? String ?? ""]
                #expect(types.contains(value is String ? "string" : "boolean"))
            }
        }

        let accountRead = try object(CodexAppServerMessage.accountRead.line(id: 2))
        let accountParams = try #require(accountRead["params"] as? [String: Bool])
        #expect(accountParams == ["refreshToken": false])
        try accepts(accountRead, params: accountParams, definition: "GetAccountParams")

        let read = CodexAppServerMessage.rateLimitsRead
        try accepts(object(read.line(id: 3)), params: [:], definition: nil)
        let background = try object(read.line(id: 3, excludeCreditDetails: true))
        try accepts(background, params: #require(background["params"] as? [String: Any]),
                    definition: "GetAccountRateLimitsParams")

        let limits = try object(Data(contentsOf: schema.appendingPathComponent("v2/GetAccountRateLimitsResponse.json")))
        let fields = try #require(limits["properties"] as? [String: [String: Any]])
        let schemas = try #require(limits["definitions"] as? [String: [String: Any]])
        func hasReference(_ node: [String: Any]?, to name: String) -> Bool {
            guard let node else { return false }
            if node["$ref"] as? String == "#/definitions/\(name)" { return true }
            return ["anyOf", "allOf"].flatMap { node[$0] as? [[String: Any]] ?? [] }
                .contains { $0["$ref"] as? String == "#/definitions/\(name)" }
        }
        let account = try object(Data(contentsOf: schema.appendingPathComponent("v2/GetAccountResponse.json")))
        let accountFields = try #require(account["properties"] as? [String: [String: Any]])
        let accountTypes = try #require(account["definitions"] as? [String: [String: Any]])
        #expect(hasReference(accountFields["account"], to: "Account"))
        #expect(hasReference(accountFields["workspaceRouting"], to: "WorkspaceRouting"))
        #expect(accountFields["requiresOpenaiAuth"]?["type"] as? String == "boolean")
        #expect(Set(accountFields["userId"]?["type"] as? [String] ?? []) == ["string", "null"])
        let routing = try #require(accountTypes["WorkspaceRouting"]?["properties"] as? [String: [String: Any]])
        #expect(routing["chatgptAccountId"]?["type"] as? String == "string")
        let types = try #require(accountTypes["Account"]?["oneOf"] as? [[String: Any]])
        let chatGPT = try #require(types.compactMap { $0["properties"] as? [String: [String: Any]] }.first {
            $0["type"]?["enum"] as? [String] == ["chatgpt"]
        })
        #expect(Set(chatGPT["email"]?["type"] as? [String] ?? []) == ["string", "null"])
        #expect(hasReference(chatGPT["planType"], to: "PlanType"))

        #expect(limits["required"] as? [String] == ["rateLimits"])
        #expect(hasReference(fields["rateLimits"], to: "RateLimitSnapshot"))
        #expect(hasReference(fields["rateLimitsByLimitId"]?["additionalProperties"] as? [String: Any],
                             to: "RateLimitSnapshot"))
        #expect(hasReference(fields["rateLimitResetCredits"], to: "RateLimitResetCreditsSummary"))
        #expect(Set(fields["accountId"]?["type"] as? [String] ?? []) == ["string", "null"])
        let snapshot = try #require(schemas["RateLimitSnapshot"]?["properties"] as? [String: [String: Any]])
        for window in ["primary", "secondary"] {
            #expect(hasReference(snapshot[window], to: "RateLimitWindow"))
        }
        let window = try #require(schemas["RateLimitWindow"]?["properties"] as? [String: [String: Any]])
        #expect(window["usedPercent"]?["type"] as? String == "integer")
        for field in ["windowDurationMins", "resetsAt"] {
            #expect(Set(window[field]?["type"] as? [String] ?? []) == ["integer", "null"])
        }
        let credits = try #require(schemas["RateLimitResetCreditsSummary"]?["properties"] as? [String: [String: Any]])
        #expect(credits["availableCount"]?["type"] as? String == "integer")
        guard case .reading = CodexAppServerClassifier.classify(transcript(plan: "pro")) else {
            Issue.record("Pacemark rejected the fixture rate-limits response")
            return
        }

        // The real CLI only generated the schema. Capture the consume envelopes from
        // Pacemark's real serializer using a local /bin/sh peer with synthetic replies.
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = UUID()
        let launch = try redemptionFixture(in: directory, response: WireResponse.reset.reply, key: key)
        let owner = try #require(AccountIdentity.codex(accountID: "workspace-test"))
        let operation = CodexResetOperation(event: .init(owner: owner, expiry: .distantFuture)) { inventory, send in
            send(inventory.available.first?.id ?? "", key)
        }
        let clock = ProbeClock()
        let transcript = await CodexAppServerProcessConversation(monotonicNow: { clock.now })
            .converse(launch, redeeming: operation)
        #expect(operation.outcome(from: transcript) == .used)
        let consume = try object(Data(contentsOf: directory.appendingPathComponent("mutations")))
        let params = try #require(consume["params"] as? [String: Any])
        try accepts(consume, params: params, definition: "ConsumeAccountRateLimitResetCreditParams")
        let manualLaunch = try manualResetFixture(in: directory, version: "0.172.0")
        let manualReply = await CodexAppServerProcessConversation(monotonicNow: { clock.now })
            .consume(manualLaunch, idempotencyKey: key)
        #expect(CodexManualResetTransport.result(from: manualReply) == .success(.reset))
        let manual = try object(Data(contentsOf: directory.appendingPathComponent("request")))
        try accepts(manual, params: #require(manual["params"] as? [String: Any]),
                    definition: "ConsumeAccountRateLimitResetCreditParams")

        let responses = try object(Data(contentsOf: schema.appendingPathComponent(
            "v2/ConsumeAccountRateLimitResetCreditResponse.json"
        )))
        let responseDefinitions = try #require(responses["definitions"] as? [String: [String: Any]])
        let outcomes = try #require(responseDefinitions["ConsumeAccountRateLimitResetCreditOutcome"]?["oneOf"]
                                    as? [[String: Any]])
        let wire = Set(outcomes.flatMap { $0["enum"] as? [String] ?? [] })
        let accepted: [CodexManualResetTransport.Outcome] = [.reset, .alreadyRedeemed, .nothingToReset, .noCredit]
        #expect(wire == Set(accepted.map(\.rawValue)))
        for raw in wire {
            let payload = try JSONSerialization.data(withJSONObject: ["result": ["outcome": raw]])
            let response = CodexAppServerTranscript(replies: transcript.replies, consumeSent: true,
                                                    consumeReply: payload)
            let outcome = try #require(CodexManualResetTransport.Outcome(rawValue: raw))
            #expect(CodexManualResetTransport.result(from: response) == .success(outcome))
            let fixture = try #require(WireResponse(rawValue: raw))
            #expect(operation.outcome(from: response) == fixture.expected)
        }
    }

    private func manualResetFixture(in directory: URL, version: String) throws -> CodexAppServerLaunch {
        let script = #"""
        IFS= read -r initialize || exit 1
        printf '%s\n' '{"id":1,"result":{"userAgent":"codex-cli/\#(version)"}}'
        IFS= read -r initialized || exit 2
        IFS= read -r request || exit 3
        printf '%s\n' "$request" > request
        printf '%s\n' '{"id":5,"result":{"outcome":"reset"}}'
        """#
        try Data(script.utf8).write(to: directory.appendingPathComponent("app-server"))
        let home = try #require(CanonicalHomePath(trustedCanonical: directory.path))
        return .init(executable: "/bin/sh", home: home, environment: ["PATH": "/usr/bin:/bin"],
                     workingDirectory: directory.path, deadline: 10)
    }

    private func redemptionFixture(
        in directory: URL, response: String, key: UUID, banner: String? = "pacemark/0.172.0"
    ) throws -> CodexAppServerLaunch {
        let initialize = banner.map { #"{"userAgent":"\#($0)"}"# } ?? "{}"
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
        printf '%s\n' '{"id":3,"result":{"accountId":"workspace-test","rateLimits":{},"rateLimitResetCredits":{"availableCount":1,"credits":[{"id":"fixture-credit","status":"available","expiresAt":2000000000}]}}}'
        IFS= read -r after || exit 9
        case "$after" in *'"method":"account/read"'*) ;; *) exit 10 ;; esac
        printf '{"id":4,"result":%s}\n' "$account"
        IFS= read -r consume || exit 0
        case "$consume" in *'"method":"account/rateLimitResetCredit/consume"'*) ;; *) exit 11 ;; esac
        case "$consume" in *'"id":5'*) ;; *) exit 12 ;; esac
        case "$consume" in *'"creditId":"fixture-credit"'*) ;; *) exit 13 ;; esac
        case "$consume" in *'"idempotencyKey":"\#(key.uuidString)"'*) ;; *) exit 14 ;; esac
        printf '%s\n' "$consume" >> mutations
        if [ -n '\#(response)' ]; then printf '%s\n' '\#(response)'; fi
        """#
        try Data(script.utf8).write(to: directory.appendingPathComponent("app-server"))
        let home = try #require(CanonicalHomePath(trustedCanonical: directory.path))
        // Authorization hops to the main actor alongside the full suite. The cutoff
        // cases advance their injected clock independently of this fixture's budget.
        return .init(executable: "/bin/sh", home: home, environment: ["PATH": "/usr/bin:/bin"],
                     workingDirectory: directory.path, includeCreditDetails: true, deadline: 90)
    }

    private final class ProbeClock: Sendable {
        private let start = ContinuousClock.now
        private let offset = Mutex(Duration.zero)
        var now: ContinuousClock.Instant { start.advanced(by: offset.withLock { $0 }) }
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
    private var fixture: CodexAppServerTranscript
    private(set) var launches: [CodexAppServerLaunch] = []
    let details: CodexAppServerTranscript?
    init(_ fixture: CodexAppServerTranscript, details: CodexAppServerTranscript? = nil) {
        self.fixture = fixture
        self.details = details
    }

    func replace(with transcript: CodexAppServerTranscript) { fixture = transcript }

    func converse(_ launch: CodexAppServerLaunch) -> CodexAppServerTranscript {
        launches.append(launch)
        return launch.includeCreditDetails ? details ?? fixture : fixture
    }
}
