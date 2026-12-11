import Foundation
import OSLog
import Synchronization

enum CodexResetLog: String {
    case manual, automatic

    private static let logger = Logger(subsystem: "com.kezaer.pacemark", category: "reset")

    func attemptStarted() -> ContinuousClock.Instant {
        let started = ContinuousClock.now
        Self.logger.info("\(rawValue, privacy: .public) reset attempt started")
        return started
    }

    func versionGate(passed: Bool) {
        Self.logger.debug("\(rawValue, privacy: .public) reset CLI version gate \(passed ? "passed" : "failed", privacy: .public)")
    }

    func consumeSent() {
        Self.logger.info("\(rawValue, privacy: .public) reset consume sent")
    }

    func attemptEnded(_ result: Result<CodexManualResetTransport.Outcome, FailureReason>, since start: ContinuousClock.Instant) {
        logOutcome(Self.outcomeLabel(result), since: start)
    }

    func attemptEnded(_ result: ExpiringResetResult, since start: ContinuousClock.Instant) {
        logOutcome(Self.outcomeLabel(result), since: start)
    }

    func refreshStarted() -> ContinuousClock.Instant {
        let started = ContinuousClock.now
        Self.logger.info("\(rawValue, privacy: .public) reset usage refresh started")
        return started
    }

    func refreshEnded(since start: ContinuousClock.Instant) {
        Self.logger.info("\(rawValue, privacy: .public) reset usage refresh ended elapsed_ms=\(Self.milliseconds(since: start), privacy: .public)")
    }

    // Only fixed outcome names reach the public log. Associated failure messages can contain user data.
    static func outcomeLabel(_ result: Result<CodexManualResetTransport.Outcome, FailureReason>) -> String {
        switch result {
        case .success(let outcome): outcome.rawValue
        case .failure(let reason): failureLabel(reason)
        }
    }

    static func outcomeLabel(_ result: ExpiringResetResult) -> String {
        switch result {
        case .used: "used"
        case .gone: "gone"
        case .expired: "expired"
        case .declined: "declined"
        case .waitingForEligibleLimit: "waitingForEligibleLimit"
        case .retry(let reason): "retry.\(failureLabel(reason))"
        case .unconfirmed(let reason): "unconfirmed.\(failureLabel(reason))"
        case .stopped(let stop): "stopped.\(stop.rawValue)"
        }
    }

    private static func failureLabel(_ reason: FailureReason) -> String {
        switch reason {
        case .transient: "transient"
        case .needsReauth: "needsReauth"
        case .scopeDenied: "scopeDenied"
        case .decode: "decode"
        case .notLoggedIn: "notLoggedIn"
        case .providerSetup(let outcome): outcome.rawValue
        }
    }

    private func logOutcome(_ label: String, since start: ContinuousClock.Instant) {
        Self.logger.info("\(rawValue, privacy: .public) reset outcome=\(label, privacy: .public) elapsed_ms=\(Self.milliseconds(since: start), privacy: .public)")
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Int64 {
        let elapsed = start.duration(to: .now).components
        return elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000
    }
}

enum CodexAppServerMessage: CaseIterable, Sendable {
    case initialize, initialized, accountRead, rateLimitsRead

    var method: String {
        switch self {
        case .initialize: "initialize"
        case .initialized: "initialized"
        case .accountRead: "account/read"
        case .rateLimitsRead: "account/rateLimits/read"
        }
    }

    func line(id: Int? = nil, excludeCreditDetails: Bool = false) -> Data {
        var body: [String: Any] = ["method": method]
        body["id"] = id
        switch self {
        case .initialize:
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"
            body["params"] = ["clientInfo": ["name": "pacemark", "version": version]]
        case .initialized: break
        case .accountRead: body["params"] = ["refreshToken": false]
        case .rateLimitsRead:
            if excludeCreditDetails { body["params"] = ["excludeResetCreditDetails": true] }
            else { body["params"] = NSNull() }
        }
        return Self.line(body)
    }

    fileprivate static func line(_ body: [String: Any]) -> Data {
        var data = (try? JSONSerialization.data(withJSONObject: body, options: .withoutEscapingSlashes)) ?? Data()
        data.append(0x0A)
        return data
    }
}

enum CodexAppServerStep: Int, CaseIterable, Sendable {
    case initialize = 1, accountBefore, rateLimits, accountAfter

    static var consumeReplyID: Int { accountAfter.rawValue + 1 }

    var message: CodexAppServerMessage {
        switch self {
        case .initialize: .initialize
        case .accountBefore, .accountAfter: .accountRead
        case .rateLimits: .rateLimitsRead
        }
    }
}

struct CodexAppServerTranscript: Sendable, Equatable {
    var replies: [CodexAppServerStep: Data] = [:]
    var consumeSent = false
    var consumeReply: Data?
    var redemptionResult: ExpiringResetResult?
    var spawnFailed = false
    var timedOut = false
    var overflowed = false
}

struct CodexAppServerLaunch: Sendable, Equatable {
    let executable: String
    let home: CanonicalHomePath
    let environment: [String: String]
    let workingDirectory: String
    var includeCreditDetails = false
    var mustExist = true
    let deadline: TimeInterval
    var absoluteDeadline: ContinuousClock.Instant? = nil

    static let strippedEnvironment = ["OPENAI_API_KEY", "CODEX_API_KEY", "OPENAI_BASE_URL"]
    static let replySizeCap = 256 * 1_024
    static let defaultDeadline: TimeInterval = 12
}

protocol CodexAppServerConversing: Sendable {
    func converse(_ launch: CodexAppServerLaunch) async -> CodexAppServerTranscript
    func converse(_ launch: CodexAppServerLaunch, redeeming operation: CodexResetOperation) async -> CodexAppServerTranscript
}

protocol CodexResetConsuming: Sendable {
    func consume(_ launch: CodexAppServerLaunch, idempotencyKey: UUID) async -> CodexAppServerTranscript
}

extension CodexAppServerConversing {
    func converse(_ launch: CodexAppServerLaunch, redeeming operation: CodexResetOperation) async -> CodexAppServerTranscript {
        await converse(launch)
    }
}

struct CodexAppServerProcessConversation: CodexAppServerConversing, CodexResetConsuming {
    var monotonicNow: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }

    func converse(_ launch: CodexAppServerLaunch) async -> CodexAppServerTranscript {
        await CLIProcessThread.run { run(launch) }
    }

    func converse(_ launch: CodexAppServerLaunch, redeeming operation: CodexResetOperation) async -> CodexAppServerTranscript {
        await CLIProcessThread.run { run(launch, redemption: operation) }
    }

    func consume(_ launch: CodexAppServerLaunch, idempotencyKey: UUID) async -> CodexAppServerTranscript {
        await CLIProcessThread.run { run(launch, manualResetKey: idempotencyKey) }
    }

    private func run(
        _ launch: CodexAppServerLaunch, redemption: CodexResetOperation? = nil, manualResetKey: UUID? = nil
    ) -> CodexAppServerTranscript {
        let isReset = redemption != nil || manualResetKey != nil
        guard (try? FileManager.default.createDirectory(
            atPath: launch.workingDirectory, withIntermediateDirectories: true
        )) != nil,
              !(isReset || launch.mustExist) || BorrowedHomePaths.existingDirectory(launch.home.url) == launch.home,
              let process = StdioChildProcess.spawn(
                  path: launch.executable, arguments: [launch.executable, "app-server"],
                  environment: launch.environment, workingDirectory: launch.workingDirectory
              )
        else { return .init(spawnFailed: true) }
        defer { process.terminate() }

        var transcript = CodexAppServerTranscript()
        var buffer = Data()
        var bytesRead = 0
        let end = launch.absoluteDeadline ?? monotonicNow().advanced(by: .seconds(launch.deadline))
        func readReply(id: Int, until deadline: ContinuousClock.Instant) -> Data? {
            while monotonicNow() < deadline {
                if let newline = buffer.firstIndex(of: 0x0A) {
                    let line = Data(buffer.prefix(upTo: newline))
                    buffer.removeSubrange(...newline)
                    guard let json = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
                    else { continue }
                    if json["method"] is String {
                        if let id = json["id"], id is NSNumber || ((id as? String)?.utf8.count ?? Int.max) <= 128 {
                            let refusal = CodexAppServerMessage.line([
                                "id": id, "error": ["code": -32601, "message": "Method not found"]
                            ])
                            guard process.writeWithoutBlocking(refusal) else { return nil }
                        }
                    } else if json["id"] as? Int == id {
                        return line
                    }
                } else {
                    let previous = buffer.count
                    // The poll helper uses a wall timestamp for one bounded slice. The
                    // conversation itself keeps a monotonic deadline across clock steps.
                    guard process.readOutput(into: &buffer, deadline: Date().addingTimeInterval(0.25)) else { return nil }
                    bytesRead += buffer.count - previous
                    if bytesRead > CodexAppServerLaunch.replySizeCap {
                        transcript.overflowed = true
                        return nil
                    }
                }
            }
            return nil
        }
        for step in CodexAppServerStep.allCases {
            let excludeDetails = step == .rateLimits && redemption == nil && !launch.includeCreditDetails
                && CodexAppServerClassifier.cliVersion(from: transcript)?.supportsCreditDetailExclusion == true
            guard process.writeWithoutBlocking(step.message.line(id: step.rawValue, excludeCreditDetails: excludeDetails)),
                  let data = readReply(id: step.rawValue, until: end)
            else { break }
            transcript.replies[step] = data
            if let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               reply["error"] != nil || (step == .accountBefore && CodexAppServerClassifier.accountFailure(from: reply) != nil) {
                return transcript
            }
            if step == .initialize, !process.writeWithoutBlocking(CodexAppServerMessage.initialized.line()) {
                return transcript
            }
            if step == .initialize, redemption != nil {
                CodexResetLog.automatic.versionGate(passed: CodexAppServerClassifier.cliVersion(from: transcript)?.supportsTargetedReset == true)
            }
            if step == .initialize, let manualResetKey {
                let log = CodexResetLog.manual
                let supported = CodexAppServerClassifier.cliVersion(from: transcript)?.supportsManualReset == true
                log.versionGate(passed: supported)
                guard supported, monotonicNow() < end else { return transcript }
                let request = CodexAppServerMessage.line([
                    "id": CodexAppServerStep.consumeReplyID, "method": "account/rateLimitResetCredit/consume",
                    "params": ["idempotencyKey": manualResetKey.uuidString],
                ])
                guard process.writeAtomicallyWithoutBlocking(request) else { return transcript }
                log.consumeSent()
                transcript.consumeSent = true
                transcript.consumeReply = readReply(id: CodexAppServerStep.consumeReplyID, until: end)
                return transcript
            }
        }
        transcript.timedOut = transcript.replies[.accountAfter] == nil && !(monotonicNow() < end)
        if let redemption, case .success(let inventory) = redemption.inventory(from: transcript) {
            let decision = redemption.authorizeOnWorker(inventory) { creditID, key in
                guard Date() < redemption.event.expiry else { return .resolved(.declined) }
                guard monotonicNow() < end else { return .resolved(.retry(.transient("Codex reset check timed out"))) }
                let request = CodexAppServerMessage.line([
                    "id": CodexAppServerStep.consumeReplyID, "method": "account/rateLimitResetCredit/consume",
                    "params": ["creditId": creditID, "idempotencyKey": key.uuidString],
                ])
                guard process.writeAtomicallyWithoutBlocking(request) else {
                    return .resolved(.retry(.transient("Codex app-server disconnected")))
                }
                CodexResetLog.automatic.consumeSent()
                return .sent
            }
            switch decision {
            case .sent:
                transcript.consumeSent = true
                // Once submitted, give the consume response its own time budget. A late
                // successful reply still counts even after the credit's expiry.
                let deadline = monotonicNow().advanced(by: .seconds(CodexExpiringResetTransport.consumeDeadline))
                transcript.consumeReply = readReply(id: CodexAppServerStep.consumeReplyID, until: deadline)
                transcript.timedOut = transcript.consumeReply == nil && !(monotonicNow() < deadline)
            case .resolved(let result): transcript.redemptionResult = result
            case .reserved: transcript.redemptionResult = .stopped(.unexpectedReply)
            }
        }
        return transcript
    }
}

struct CodexHomeReading: Sendable, Equatable {
    let identityBefore: AccountIdentityRead
    let identityAfter: AccountIdentityRead
    let email: String?
    let planType: String?
    let buckets: [CodexLimitBucket]
    var credits: [BankedCreditDetails.Credit]? = nil
    let resetCredits: CodexResetCreditsField
}

enum CodexAppServerFailure: Sendable, Equatable {
    case cliMissing, homeMissing, signedOut, nonSubscriptionLogin, unsupportedServer, unrecognizedResponse
    case transient(Cause)

    enum Cause: String, Codable, Sendable, Equatable { case spawnFailed, deadline, unexpectedExit, overflow, serverError }

    func outcome(for source: BorrowedHomeSource?) -> ProviderSetupOutcome {
        switch self {
        case .cliMissing: .codexCLIMissing
        case .homeMissing: .codexHomeMissing
        case .signedOut:
            if let source { source.isT3 ? .codexSignedOutInT3 : .codexSignedOutInFolder }
            else { .codexAuthAbsent }
        case .nonSubscriptionLogin: .codexAPIKeyHome
        case .unsupportedServer: .codexAppServerUnsupported
        case .unrecognizedResponse: .codexAppServerResponseUnrecognized
        case .transient: .codexAppServerUnavailable
        }
    }
}

enum CodexAppServerCapture: Sendable, Equatable {
    case reading(CodexHomeReading)
    case failed(CodexAppServerFailure)
}

struct CodexAppServerVersion: Sendable {
    private let numbers: (Int, Int, Int)
    private let prerelease: String?

    init?(banner: String) {
        let pattern = /^(?:codex-cli[ \t]+|[^\s\/]+\/)(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-([a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)*))?(?:\+[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)*)?(?:\s|$)/
        guard let match = banner.firstMatch(of: pattern),
              let major = Int(match.1), let minor = Int(match.2), let patch = Int(match.3)
        else { return nil }
        if let prerelease = match.4, prerelease.split(separator: ".").contains(where: {
            $0.count > 1 && $0.first == "0" && $0.allSatisfy(\.isNumber)
        }) { return nil }
        numbers = (major, minor, patch)
        prerelease = match.4.map(String.init)
    }

    init?(observedLabel: String) {
        guard observedLabel.hasPrefix("v") else { return nil }
        self.init(banner: "codex-cli \(observedLabel.dropFirst())")
    }

    var label: String { "v\(numbers.0).\(numbers.1).\(numbers.2)" + (prerelease.map { "-\($0)" } ?? "") }
    var supportsManualReset: Bool { meetsRelease(0, 141, 0) }
    var supportsTargetedReset: Bool { meetsRelease(0, 143, 0) }
    var supportsCreditDetailExclusion: Bool { meetsRelease(0, 154, 0) }

    private func meetsRelease(_ major: Int, _ minor: Int, _ patch: Int) -> Bool {
        let floor = (major, minor, patch)
        return numbers > floor || (numbers == floor && prerelease == nil)
    }
}

enum CodexAppServerClassifier {
    static func classify(_ transcript: CodexAppServerTranscript) -> CodexAppServerCapture {
        if transcript.spawnFailed { return .failed(.transient(.spawnFailed)) }
        if transcript.overflowed { return .failed(.transient(.overflow)) }
        let replies = transcript.replies.compactMapValues {
            (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any]
        }
        let before = decode(AccountResult.self, from: replies[.accountBefore])
        if let failure = accountFailure(from: replies[.accountBefore]) { return .failed(failure) }
        for step in CodexAppServerStep.allCases {
            guard let reply = replies[step] else {
                return .failed(.transient(transcript.timedOut ? .deadline : .unexpectedExit))
            }
            if let error = reply["error"] as? [String: Any] {
                let code = error["code"] as? Int
                return .failed(code == -32601 || code == -32602 ? .unsupportedServer : .transient(.serverError))
            }
        }
        guard let before, let after = decode(AccountResult.self, from: replies[.accountAfter]),
              let limits = decode(LimitsResult.self, from: replies[.rateLimits])
        else { return .failed(.unrecognizedResponse) }

        let identities = bracket(before: before, after: after, limitsAccountID: limits.accountId)
        var buckets = [limits.rateLimits.bucket(label: nil)]
        for (key, value) in (limits.rateLimitsByLimitId ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard key != "codex", key != limits.rateLimits.limitId, value.limitId != "codex" else { continue }
            buckets.append(value.bucket(label: value.limitName ?? value.limitId ?? key))
        }
        let limitsObject = replies[.rateLimits]?["result"] as? [String: Any]
        let creditShape: CodexResetCreditsField
        switch limitsObject?["rateLimitResetCredits"] {
        case nil: creditShape = .absent
        case is NSNull: creditShape = .nullObject
        default:
            if let credits = decode(Credits.self, object: limitsObject?["rateLimitResetCredits"]),
               credits.availableCount >= 0 {
                creditShape = .count(credits.availableCount)
            } else {
                creditShape = .notReported
            }
        }
        return .reading(CodexHomeReading(
            identityBefore: identities.0, identityAfter: identities.1,
            email: AccountEmail.normalized(before.account?.email),
            planType: before.account?.planType ?? limits.rateLimits.planType,
            buckets: buckets, credits: displayCredits(from: (limitsObject?["rateLimitResetCredits"] as? [String: Any])?["credits"]), resetCredits: creditShape
        ))
    }

    /// The initialize reply already carries the server binary version in its user agent.
    static func cliVersion(from transcript: CodexAppServerTranscript) -> CodexAppServerVersion? {
        guard let data = transcript.replies[.initialize],
              let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = reply["result"] as? [String: Any],
              let userAgent = result["userAgent"] as? String
        else { return nil }
        return CodexAppServerVersion(banner: userAgent)
    }

    fileprivate static func accountFailure(from reply: [String: Any]?) -> CodexAppServerFailure? {
        guard let read = decode(AccountResult.self, from: reply) else { return nil }
        if read.account == nil, read.requiresOpenaiAuth { return .signedOut }
        return read.account?.type == "chatgpt" ? nil : .nonSubscriptionLogin
    }

    private static func bracket(
        before: AccountResult, after: AccountResult, limitsAccountID: String?
    ) -> (AccountIdentityRead, AccountIdentityRead) {
        // Use the quota response as a fallback only when both reads agree on the
        // signed-in user and neither supplies a workspace account id.
        let matchingUser = before.userId.map { !$0.isEmpty && $0 == after.userId } == true
        let fallback = before.workspaceRouting?.chatgptAccountId == nil
            && after.workspaceRouting?.chatgptAccountId == nil && matchingUser ? limitsAccountID : nil
        let first = AccountIdentity.codex(accountID: before.workspaceRouting?.chatgptAccountId ?? fallback)
        let last = AccountIdentity.codex(accountID: after.workspaceRouting?.chatgptAccountId ?? fallback)
        let limits = AccountIdentity.codex(accountID: limitsAccountID)
        guard after.account?.type == "chatgpt", before.userId == after.userId,
              before.account?.email == after.account?.email
        else { return (.unreadable, .absent) }
        switch (first, last) {
        case (nil, nil) where limits == nil:
            // Older servers report the signed-in account but omit workspace routing.
            return (.absent, .absent)
        case (let first?, let last?) where limits == nil || limits == first:
            return (.identity(first, email: nil), .identity(last, email: nil))
        default:
            return (.unreadable, .absent)
        }
    }

    private static func displayCredits(from object: Any?) -> [BankedCreditDetails.Credit]? {
        guard let rows = object as? [[String: Any]] else { return nil }
        return rows.compactMap { row in
            if let status = row["status"] as? String, status.lowercased() != "available" { return nil }
            let expiresAt = (row["expiresAt"] as? Double).map(Date.init(timeIntervalSince1970:))
            let grantedAt = (row["grantedAt"] as? Double).map(Date.init(timeIntervalSince1970:))
            return .init(expiresAt: expiresAt, grantedAt: grantedAt)
        }
    }

    private static func decode<T: Decodable>(_ type: T.Type, from reply: [String: Any]?) -> T? {
        decode(type, object: reply?["result"])
    }

    private static func decode<T: Decodable>(_ type: T.Type, object: Any?) -> T? {
        guard let object, JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object)
        else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private struct AccountResult: Decodable {
        struct Account: Decodable { let type: String; let email: String?; let planType: String? }
        struct Routing: Decodable { let chatgptAccountId: String? }
        let account: Account?
        let requiresOpenaiAuth: Bool
        let workspaceRouting: Routing?
        let userId: String?
    }

    private struct LimitsResult: Decodable {
        let rateLimits: RateLimits
        let rateLimitsByLimitId: [String: RateLimits]?
        let accountId: String?
    }

    private struct RateLimits: Decodable {
        struct Window: Decodable {
            let usedPercent: Double
            let windowDurationMins: Double?
            let resetsAt: Double?

            var domain: CodexLimitWindow {
                .init(
                    usedPercent: usedPercent, windowSeconds: windowDurationMins.map { $0 * 60 },
                    resetsAt: resetsAt.map(Date.init(timeIntervalSince1970:))
                )
            }
        }

        let limitId: String?
        let limitName: String?
        let primary: Window?
        let secondary: Window?
        let planType: String?

        private enum CodingKeys: String, CodingKey { case limitId, limitName, primary, secondary, planType }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            limitId = try? fields.decode(String.self, forKey: .limitId)
            limitName = try? fields.decode(String.self, forKey: .limitName)
            primary = try? fields.decode(Window.self, forKey: .primary)
            secondary = try? fields.decode(Window.self, forKey: .secondary)
            planType = try? fields.decode(String.self, forKey: .planType)
        }

        func bucket(label: String?) -> CodexLimitBucket {
            .init(label: label, primary: primary?.domain, secondary: secondary?.domain)
        }
    }

    private struct Credits: Decodable { let availableCount: Int }
}

struct CodexResetCredit: Sendable {
    let id: String
    let expiry: Date?
    var status = "available"
}

struct CodexResetInventory: Sendable {
    let count: Int
    let rows: [CodexResetCredit]

    var available: [CodexResetCredit] { rows.filter { $0.status == "available" } }
    // App-server can cap the rows independently of the count.
    var isComplete: Bool { Set(available.map(\.id)).count == count }
}

enum CodexResetDecision: Equatable, Sendable {
    case reserved(previous: ExpiringResetRecord, creditID: String)
    case sent
    case resolved(ExpiringResetResult)
}

struct CodexResetOperation: Sendable {
    typealias Send = @Sendable (String, UUID) -> CodexResetDecision

    let event: ExpiringResetEvent
    let authorize: @MainActor @Sendable (CodexResetInventory, @escaping Send) async -> CodexResetDecision

    func inventory(from transcript: CodexAppServerTranscript) -> Result<CodexResetInventory, ExpiringResetResult> {
        for step in CodexAppServerStep.allCases {
            if let error = Self.envelope(transcript.replies[step])?["error"] as? [String: Any] {
                return .failure(Self.rpcError(error))
            }
            if step == .accountBefore || step == .accountAfter {
                switch CodexAppServerClassifier.accountFailure(from: Self.envelope(transcript.replies[step])) {
                case .signedOut: return .failure(.stopped(.signIn))
                case .nonSubscriptionLogin: return .failure(.stopped(.subscriptionRequired))
                default: break
                }
            }
        }
        switch CodexAppServerClassifier.classify(transcript) {
        case .failed(.signedOut): return .failure(.stopped(.signIn))
        case .failed(.homeMissing): return .failure(.stopped(.couldNotStart))
        case .failed(.nonSubscriptionLogin): return .failure(.stopped(.subscriptionRequired))
        case .failed(.cliMissing): return .failure(.stopped(.installCodex))
        case .failed(.unsupportedServer), .failed(.unrecognizedResponse): return .failure(.stopped(.updateCodex))
        case .failed(.transient(.spawnFailed)), .failed(.transient(.unexpectedExit)):
            return .failure(.stopped(.couldNotStart))
        case .failed(.transient(.overflow)), .failed(.transient(.serverError)): return .failure(.stopped(.unexpectedReply))
        case .failed(.transient(.deadline)):
            return .failure(.retry(.transient("Couldn’t read Codex reset details")))
        case .reading(let reading):
            guard CodexAppServerClassifier.cliVersion(from: transcript)?.supportsTargetedReset == true
            else { return .failure(.stopped(.updateCodex)) }
            guard AccountIdentityOutcome.bracketing(before: reading.identityBefore, after: reading.identityAfter)
                == .known(event.owner) else { return .failure(.stopped(.identityChanged)) }
        }
        guard let result = Self.envelope(transcript.replies[.rateLimits])?["result"] as? [String: Any],
              let summary = result["rateLimitResetCredits"] as? [String: Any],
              let count = summary["availableCount"] as? Int, count >= 0
        else { return .failure(.stopped(.unexpectedReply)) }
        guard let details = summary["credits"] as? [[String: Any]] else {
            return .failure(.retry(.transient("Couldn’t read Codex reset details")))
        }
        let rows = details.compactMap { row -> CodexResetCredit? in
            guard let status = row["status"] as? String, let id = row["id"] as? String, !id.isEmpty else { return nil }
            let expiry = (row["expiresAt"] as? Int64).flatMap { seconds in
                seconds > 0 ? Date(timeIntervalSince1970: Double(seconds)) : nil
            }
            return .init(id: id, expiry: expiry, status: status)
        }
        return .success(.init(count: count, rows: rows))
    }

    /// The stdio worker owns the child and its pipes until authorization finishes. The
    /// main actor evaluates live Settings and account state, while the journal worker
    /// persists the reservation and submits the bounded pipe write.
    func authorizeOnWorker(_ inventory: CodexResetInventory, send: @escaping Send) -> CodexResetDecision {
        let finished = DispatchSemaphore(value: 0)
        let decision = Mutex<CodexResetDecision?>(nil)
        Task {
            let result = await authorize(inventory, send)
            decision.withLock { $0 = result }
            finished.signal()
        }
        finished.wait()
        return decision.withLock { $0 } ?? .resolved(.stopped(.unexpectedReply))
    }

    func outcome(from transcript: CodexAppServerTranscript) -> ExpiringResetResult {
        if let resolved = transcript.redemptionResult { return resolved }
        if let data = transcript.consumeReply {
            guard let envelope = Self.envelope(data) else { return .stopped(.unexpectedReply) }
            if let error = envelope["error"] as? [String: Any] { return Self.rpcError(error, consume: true) }
            let result = envelope["result"] as? [String: Any]
            switch result?["outcome"] as? String {
            case "reset", "alreadyRedeemed": return .used
            case "nothingToReset": return .waitingForEligibleLimit
            case "noCredit": return .stopped(.noCredit)
            default: return .stopped(.unexpectedReply)
            }
        }
        if transcript.consumeSent { return .unconfirmed(.transient("Codex reset reply was interrupted")) }
        if case .failure(let failure) = inventory(from: transcript) { return failure }
        return .stopped(.unexpectedReply)
    }

    private static func envelope(_ data: Data?) -> [String: Any]? {
        guard let data else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func rpcError(_ error: [String: Any], consume: Bool = false) -> ExpiringResetResult {
        let code = error["code"] as? Int
        let data = error["data"] as? [String: Any]
        if code == -32601 || code == -32602 { return .stopped(.updateCodex) }
        if code == -32001 || data?["reason"] as? String == "serverShuttingDown" {
            return .retry(.transient("Codex app-server is busy"))
        }
        let status = data?["httpStatusCode"] as? Int ?? data?["status"] as? Int ?? code
        let unavailable = FailureReason.transient("Codex reset service is temporarily unavailable")
        switch status ?? 0 {
        case 401: return .retry(unavailable)
        case 403: return .stopped(.refused)
        case 408, 504: return consume ? .unconfirmed(unavailable) : .retry(unavailable)
        case 429, 500...599: return .retry(unavailable)
        default: break
        }
        // Older app-servers wrap upstream HTTP/transport failures in internal-error text.
        // Recognize fixed status tokens and discard the rest of the message.
        let message = (error["message"] as? String ?? "").lowercased()
        if message.contains("rate_limit_reset_ineligible") { return .stopped(.noEligibleLimit) }
        if message.contains("not logged in") { return .stopped(.signIn) }
        if message.contains("401 unauthorized") { return .retry(unavailable) }
        if message.contains("403 forbidden") { return .stopped(.refused) }
        if message.contains("error sending request") || message.contains("connection reset")
            || message.contains("timed out") || message.contains("504 gateway timeout") {
            return consume ? .unconfirmed(unavailable) : .retry(unavailable)
        }
        if message.contains("429 too many requests")
            || message.contains("500 internal server error") || message.contains("502 bad gateway")
            || message.contains("503 service unavailable") {
            return .retry(unavailable)
        }
        return .stopped(.unexpectedReply)
    }
}

private extension CodexHome {
    var resetHome: BorrowedHome? {
        switch self {
        case .attached(let home): return home
        case .local(let directory):
            return BorrowedHomePaths.existingDirectory(directory).map {
                BorrowedHome(path: $0, source: .manual)
            }
        }
    }
}

public struct CodexManualResetTransport: Sendable {
    public enum Outcome: String, Sendable {
        case reset, alreadyRedeemed, nothingToReset, noCredit
    }

    private let conversation: any CodexResetConsuming
    private let loginPath: @Sendable (String) -> String
    private let resolveExecutable: @Sendable (BorrowedHome) -> String?
    private let resolveHome: @Sendable (ProviderAccount) -> CodexHome?

    public init() { self.init(conversation: CodexAppServerProcessConversation()) }

    init(
        conversation: any CodexResetConsuming,
        loginPath: @escaping @Sendable (String) -> String = { CLIExecutableResolver.resolveLoginPath(fallback: $0) },
        resolveHome: @escaping @Sendable (ProviderAccount) -> CodexHome? = { CodexHome.resolve(for: $0) },
        resolveExecutable: @escaping @Sendable (BorrowedHome) -> String? = CodexAppServerProvider.defaultExecutable
    ) {
        self.conversation = conversation
        self.loginPath = loginPath
        self.resolveExecutable = resolveExecutable
        self.resolveHome = resolveHome
    }

    public func consume(account: ProviderAccount, key: UUID) async -> Result<Outcome, FailureReason> {
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        guard let resolved = resolveHome(account), let home = resolved.resetHome
        else { return .failure(.transient("Codex app-server is unavailable")) }

        guard let launch = await CodexAppServerProvider.makeLaunch(
            home: resolved, locate: resolveExecutable, loginPath: loginPath, deadline: deadline
        ), ContinuousClock.now < deadline, !Task.isCancelled,
           BorrowedHomePaths.existingDirectory(home.path.url) == home.path
        else { return .failure(.transient("Codex app-server is unavailable")) }
        return Self.result(from: await conversation.consume(launch, idempotencyKey: key))
    }

    static func result(from transcript: CodexAppServerTranscript) -> Result<Outcome, FailureReason> {
        let unavailable = FailureReason.transient("Codex reset service is unavailable")
        let unsupported = FailureReason.providerSetup(.codexAppServerUnsupported)
        guard let data = transcript.consumeReply ?? transcript.replies[.initialize],
              let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return .failure(unavailable) }
        if let error = reply["error"] as? [String: Any] {
            let code = error["code"] as? Int
            if code == -32601 || code == -32602 { return .failure(unsupported) }
            let data = error["data"] as? [String: Any]
            let status = data?["httpStatusCode"] as? Int ?? data?["status"] as? Int ?? code
            let message = (error["message"] as? String ?? "").lowercased()
            if message.contains("not logged in")
                || message.contains("authentication required for rate limit reset credits") {
                return .failure(.needsReauth("Sign in to Codex"))
            }
            if status == 403 || message.contains("403 forbidden") {
                return .failure(.scopeDenied("Codex refused the reset"))
            }
            return .failure(unavailable)
        }
        if transcript.consumeReply == nil {
            return .failure(CodexAppServerClassifier.cliVersion(from: transcript)?.supportsManualReset == true
                            ? unavailable : unsupported)
        }
        guard let result = reply["result"] as? [String: Any], let raw = result["outcome"] as? String,
              let outcome = Outcome(rawValue: raw)
        else { return .failure(.decode("Codex reset response was unreadable")) }
        return .success(outcome)
    }
}

public struct CodexExpiringResetTransport: Sendable {
    static let consumeDeadline: TimeInterval = 12
    static var expiryGrace: TimeInterval {
        let launch = 2 * (CLIExecutableResolver.loginShellTimeout + CLIProcessGroups.maximumTerminationWait)
        let exchange = CodexAppServerLaunch.defaultDeadline + consumeDeadline
        return launch + exchange + CLIProcessGroups.maximumTerminationWait + 5
    }

    private let conversation: any CodexAppServerConversing
    private let loginPath: @Sendable (String) -> String
    private let resolveExecutable: @Sendable (BorrowedHome) -> String?
    private let resolveHome: @Sendable (ProviderAccount) -> CodexHome?

    public init() { self.init(conversation: CodexAppServerProcessConversation()) }

    init(
        conversation: any CodexAppServerConversing,
        loginPath: @escaping @Sendable (String) -> String = { CLIExecutableResolver.resolveLoginPath(fallback: $0) },
        resolveExecutable: @escaping @Sendable (BorrowedHome) -> String? = CodexAppServerProvider.defaultExecutable,
        resolveHome: @escaping @Sendable (ProviderAccount) -> CodexHome? = { CodexHome.resolve(for: $0) }
    ) {
        self.conversation = conversation
        self.loginPath = loginPath
        self.resolveExecutable = resolveExecutable
        self.resolveHome = resolveHome
    }

    func attempt(_ operation: CodexResetOperation, account: ProviderAccount) async -> ExpiringResetResult {
        guard let resolved = resolveHome(account) else { return .declined }
        guard let home = resolved.resetHome, BorrowedHomePaths.existingDirectory(home.path.url) == home.path
        else { return .stopped(.couldNotStart) }
        guard var launch = await CodexAppServerProvider.makeLaunch(
            home: resolved, locate: resolveExecutable, loginPath: loginPath
        ) else { return .stopped(.installCodex) }
        guard BorrowedHomePaths.existingDirectory(home.path.url) == home.path else { return .stopped(.couldNotStart) }
        launch.includeCreditDetails = true
        return operation.outcome(from: await conversation.converse(launch, redeeming: operation))
    }
}

public struct CodexAppServerProvider: UsageProvider, CodexResetDetailsRefreshing {
    private let creditCache = ResetCreditCache()
    public let id = ProviderID.codex
    public let accountID: AccountID
    public let displayName = ProviderID.codex.displayName
    public var pollingLane: ProviderPollingLane { .serial("codex-app-server") }

    private let home: CodexHome
    private let resolveExecutable: @Sendable (BorrowedHome) -> String?
    private let conversation: any CodexAppServerConversing
    private let loginPath: @Sendable (String) -> String
    private let now: @Sendable () -> Date

    public init(
        accountID: AccountID, home: BorrowedHome,
        resolveExecutable: @escaping @Sendable (BorrowedHome) -> String? = CodexAppServerProvider.defaultExecutable,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(accountID: accountID, home: .attached(home), resolveExecutable: resolveExecutable, now: now)
    }

    public init(
        accountID: AccountID, home: CodexHome,
        resolveExecutable: @escaping @Sendable (BorrowedHome) -> String? = CodexAppServerProvider.defaultExecutable,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(
            accountID: accountID, home: home, resolveExecutable: resolveExecutable,
            conversation: CodexAppServerProcessConversation(), now: now,
            loginPath: { CLIExecutableResolver.resolveLoginPath(fallback: $0) }
        )
    }

    init(
        accountID: AccountID, home: BorrowedHome,
        resolveExecutable: @escaping @Sendable (BorrowedHome) -> String?,
        conversation: any CodexAppServerConversing, now: @escaping @Sendable () -> Date,
        loginPath: @escaping @Sendable (String) -> String = { $0 }
    ) {
        self.init(accountID: accountID, home: .attached(home), resolveExecutable: resolveExecutable,
                  conversation: conversation, now: now, loginPath: loginPath)
    }

    init(
        accountID: AccountID, home: CodexHome,
        resolveExecutable: @escaping @Sendable (BorrowedHome) -> String?,
        conversation: any CodexAppServerConversing, now: @escaping @Sendable () -> Date,
        loginPath: @escaping @Sendable (String) -> String = { $0 }
    ) {
        self.accountID = accountID
        self.home = home
        self.resolveExecutable = resolveExecutable
        self.conversation = conversation
        self.loginPath = loginPath
        self.now = now
    }

    public static let defaultExecutable: @Sendable (BorrowedHome) -> String? = { home in
        if let preferred = home.preferredExecutable, preferred.hasPrefix("/"),
           FileManager.default.isExecutableFile(atPath: preferred) { return preferred }
        return CodexCLI.resolveExecutable()
    }

    public func fetchSnapshot() async -> UsageSnapshot { await fetchResult().snapshot }

    func invalidateResetCreditDetails() async { await creditCache.invalidate() }

    func setResetCreditLead(_ lead: ExpiringResetLeadTime?) async { await creditCache.setLead(lead) }

    static func makeLaunch(
        home: CodexHome, locate: @escaping @Sendable (BorrowedHome) -> String?,
        loginPath: @escaping @Sendable (String) -> String,
        deadline: ContinuousClock.Instant? = nil
    ) async -> CodexAppServerLaunch? {
        let launchHome: BorrowedHome
        switch home {
        case .attached(let attached):
            guard BorrowedHomePaths.existingDirectory(attached.path.url) == attached.path else { return nil }
            launchHome = attached
        case .local(let directory):
            guard let path = CanonicalHomePath(trustedCanonical: BorrowedHomePaths.referencePath(directory))
            else { return nil }
            launchHome = BorrowedHome(path: path, source: .manual)
        }
        guard let executable = await CLIProcessThread.run({ locate(launchHome) }) else { return nil }
        var environment = ProcessInfo.processInfo.environment
        for name in CodexAppServerLaunch.strippedEnvironment { environment.removeValue(forKey: name) }
        environment.merge(home.environment) { _, selected in selected }
        let fallbackPath = environment["PATH"] ?? "/usr/bin:/bin"
        environment["PATH"] = await CLIProcessThread.run { loginPath(fallbackPath) }
        let cwd = AccountStorage.baseDirectoryURL.deletingLastPathComponent()
            .appendingPathComponent("CodexProbe", isDirectory: true)
        // A chosen folder must not double as Pacemark’s private working directory.
        let probePath = BorrowedHomePaths.referencePath(cwd)
        guard probePath != launchHome.path.rawPath, !probePath.hasPrefix(launchHome.path.rawPath + "/")
        else { return nil }
        return CodexAppServerLaunch(
            executable: executable, home: launchHome.path, environment: environment,
            workingDirectory: cwd.path, mustExist: home.borrowedHome != nil,
            deadline: CodexAppServerLaunch.defaultDeadline, absoluteDeadline: deadline
        )
    }

    public func fetchResult() async -> UsageProviderFetchResult {
        let result = await fetchHomeResult()
        guard result.discard == nil else { return result }
        return result.withProbeTarget(.home(home.directory))
    }

    private func fetchHomeResult() async -> UsageProviderFetchResult {
        if let attached = home.borrowedHome, BorrowedHomePaths.existingDirectory(attached.path.url) != attached.path {
            return stale(.homeMissing)
        }
        guard let launch = await Self.makeLaunch(home: home, locate: resolveExecutable, loginPath: loginPath)
        else { return stale(.cliMissing) }

        let transcript = await conversation.converse(launch)
        let version = CodexAppServerClassifier.cliVersion(from: transcript)
        let versionLabel = version?.label
        switch CodexAppServerClassifier.classify(transcript) {
        case .failed(let failure):
            return stale(failure).withCLIVersion(versionLabel)
        case .reading(let reading):
            let identity = AccountIdentityOutcome.bracketing(
                before: reading.identityBefore, after: reading.identityAfter
            )
            guard identity != .unreadable else { return .identityUnreadable(for: id) }
            let windows = CodexWindowMapping.windows(reading.buckets)
            guard !windows.isEmpty else {
                return UsageProviderFetchResult(snapshot: .stale(for: id, reason: .decode("No usage windows in Codex response")))
            }
            let capturedAt = now()
            let details = await creditDetails(for: reading, identity: identity, capturedAt: capturedAt,
                                              launch: launch, version: version)
            return UsageProviderFetchResult(snapshot: UsageSnapshot(
                providerID: id, windows: windows, planLabel: reading.planType,
                accountEmail: reading.email, bankedResets: reading.resetCredits.bankedResets,
                bankedCreditDetails: details, codexResetCreditsField: reading.resetCredits,
                capturedAt: capturedAt, freshness: .live
            ).withIdentity(identity), cliVersion: versionLabel)
        }
    }

    private func creditDetails(
        for reading: CodexHomeReading, identity: AccountIdentityOutcome, capturedAt: Date,
        launch: CodexAppServerLaunch, version: CodexAppServerVersion?
    ) async -> BankedCreditDetails? {
        guard let owner = identity.identity else {
            // Do not reuse details across polls or clients when the home has no verified identity.
            await creditCache.invalidate()
            return reading.credits.map { .init(credits: $0, observedAt: capturedAt) }
        }
        return await creditCache.read(count: reading.resetCredits.bankedResets, identity: owner, now: capturedAt) {
            guard version?.supportsCreditDetailExclusion == true else { return reading.credits }
            var detailLaunch = launch
            detailLaunch.includeCreditDetails = true
            let detailTranscript = await conversation.converse(detailLaunch)
            guard case .reading(let detailed) = CodexAppServerClassifier.classify(detailTranscript),
                  AccountIdentityOutcome.bracketing(before: detailed.identityBefore, after: detailed.identityAfter) == identity
            else { return nil }
            return detailed.credits
        }
    }

    private func stale(_ failure: CodexAppServerFailure) -> UsageProviderFetchResult {
        let result = UsageProviderFetchResult(
            snapshot: .stale(for: id, reason: .providerSetup(failure.outcome(for: home.borrowedHome?.source)))
        )
        if case .transient(let cause) = failure { return result.withFailureStage(.codexAppServer(cause)) }
        return result
    }
}
