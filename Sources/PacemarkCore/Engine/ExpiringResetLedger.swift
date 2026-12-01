import CryptoKit
import Darwin
import Foundation
import Synchronization

public enum ExpiringResetLeadTime: Int, CaseIterable, Codable, Sendable {
    case five = 5, ten = 10, fifteen = 15, thirty = 30
    var interval: TimeInterval { Double(rawValue * 60) }
}

public struct ExpiringResetSettings: Codable, Equatable, Sendable {
    public var isEnabled = false
    public var leadTime = ExpiringResetLeadTime.ten
}

struct ExpiringResetEvent: Codable, Hashable, Sendable {
    let owner: AccountIdentity
    let expiry: Date
    let sequence: Int?

    init(owner: AccountIdentity, expiry: Date, sequence: Int? = nil) {
        self.owner = owner
        self.expiry = Date(timeIntervalSince1970: expiry.timeIntervalSince1970.rounded(.down))
        self.sequence = sequence
    }
}

struct ExpiringResetRecord: Codable, Equatable, Sendable {
    struct SendReceipt: Sendable {
        let key: UUID
        let sentAt: Date
    }

    enum SendReply: String, Codable, Sendable { case unconfirmed, retryable, definitive }
    enum Outcome: String, Codable, Sendable { case scheduled, retrying, used, expired, gone, stopped, manualRetry }
    let event: ExpiringResetEvent
    private(set) var idempotencyKey: UUID
    var outcome = Outcome.scheduled
    var lastAttempt: Date?
    var lastSendReply: SendReply?
    var awaitingReply: Bool?
    var preflightRetryAt: Date?
    var eligibilityRetryAt: Date?
    var completedAt: Date?
    var stop: ExpiringResetStop?
    private(set) var availableCountAtSend: Int?
    private(set) var pinnedCreditID: String?
    private var creditDigest: Data?
    private var retryCreditDigest: Data?

    // Existing journals already have a retry key. Decode it instead of generating a new one.
    private enum CodingKeys: String, CodingKey {
        case event, idempotencyKey, outcome, lastAttempt, lastSendReply, preflightRetryAt, eligibilityRetryAt, completedAt, stop
        case availableCountAtSend, pinnedCreditID, creditDigest, retryCreditDigest, awaitingReply
    }

    init(event: ExpiringResetEvent) {
        self.event = event
        idempotencyKey = UUID()
    }

    var isPending: Bool { completedAt == nil }
    var isPinned: Bool { creditDigest != nil }
    var selectsCreditOnServer: Bool { creditDigest?.isEmpty == true }
    var mayHaveRedeemed: Bool { lastSendReply == .unconfirmed || awaitingReply == true }
    var wasAttempted: Bool { lastAttempt != nil || preflightRetryAt != nil }
    var sendReceipt: SendReceipt? { lastAttempt.map { .init(key: idempotencyKey, sentAt: $0) } }

    func wasUsed(since observation: Date, by owner: AccountIdentity) -> Bool {
        event.owner == owner && outcome == .used && (completedAt.map { !($0 < observation) } ?? false)
    }

    var sendGraceDeadline: Date? {
        lastAttempt?.addingTimeInterval(CodexExpiringResetTransport.expiryGrace)
    }

    var canReportExpiryAt: Date {
        max(event.expiry, sendGraceDeadline ?? event.expiry)
    }

    var pinHardEnd: Date? {
        guard isPinned else { return nil }
        if selectsCreditOnServer { return sendGraceDeadline ?? event.expiry }
        return event.expiry.addingTimeInterval(CodexExpiringResetTransport.expiryGrace)
    }

    func blocksSibling(at date: Date) -> Bool {
        isPending && (pinHardEnd.map { date < $0 } ?? false)
    }

    func nextWake(lead: ExpiringResetLeadTime) -> Date {
        let start = event.expiry.addingTimeInterval(-lead.interval)
        let retry = lastAttempt?.addingTimeInterval(60) ?? start
        return min(event.expiry, max(start, retry, preflightRetryAt ?? start, eligibilityRetryAt ?? start))
    }

    func matchesPin(_ creditID: String) -> Bool {
        creditDigest == Self.digest(creditID)
    }

    func matchesPreviousCredit(_ creditID: String?) -> Bool {
        let digest = Self.digest(creditID)
        return creditDigest == digest || retryCreditDigest == digest
    }

    func sharesPinnedCredit(with other: Self) -> Bool {
        creditDigest != nil && creditDigest == other.creditDigest
    }

    func isSending(at date: Date) -> Bool {
        awaitingReply == true && (sendGraceDeadline.map { date < $0 } ?? false)
    }

    private static func digest(_ creditID: String?) -> Data {
        // An empty digest reserves a provider-selected credit without claiming its ID.
        guard let creditID else { return Data() }
        return Data(SHA256.hash(data: Data(creditID.utf8)))
    }

    mutating func reserve(creditID: String?, count: Int, now: Date, key: UUID? = nil, alreadyUnconfirmed: Bool = false) {
        if let key { idempotencyKey = key }
        creditDigest = Self.digest(creditID)
        pinnedCreditID = creditID
        availableCountAtSend = count
        outcome = .retrying
        lastAttempt = now
        lastSendReply = alreadyUnconfirmed ? .unconfirmed : nil
        awaitingReply = true
        preflightRetryAt = nil
        eligibilityRetryAt = nil
    }

    mutating func adoptPin(from original: Self) {
        idempotencyKey = original.idempotencyKey
        creditDigest = original.creditDigest
        pinnedCreditID = original.pinnedCreditID
        availableCountAtSend = original.availableCountAtSend
        lastAttempt = original.lastAttempt
        lastSendReply = original.lastSendReply
        awaitingReply = original.awaitingReply
    }
}

final class ExpiringResetLedger: Sendable {
    struct State: Codable, Equatable, Sendable {
        var settings = ExpiringResetSettings()
        var records: [ExpiringResetRecord] = []

        mutating func observe(_ events: [ExpiringResetEvent]) {
            var known = Set(records.map(\.event))
            for event in events where known.insert(event).inserted {
                records.append(.init(event: event))
            }
        }

        mutating func recordRetry(_ event: ExpiringResetEvent, send: ExpiringResetRecord.SendReceipt?, unconfirmed: Bool) {
            guard let send, let index = records.firstIndex(where: {
                $0.event == event && $0.idempotencyKey == send.key && $0.lastAttempt == send.sentAt
            }),
                  records[index].lastSendReply != .definitive else { return }
            if unconfirmed || records[index].lastSendReply == .unconfirmed {
                records[index].lastSendReply = .unconfirmed
            } else {
                records[index].lastSendReply = .retryable
            }
            records[index].awaitingReply = false
        }

        mutating func settleKey(
            _ record: ExpiringResetRecord, retryAt: Date? = nil, stop: ExpiringResetStop? = nil, now: Date
        ) {
            for index in records.indices where records[index].idempotencyKey == record.idempotencyKey {
                records[index].lastSendReply = .definitive
                records[index].awaitingReply = false
                records[index].eligibilityRetryAt = retryAt
                guard records[index].isPending, records[index].event != record.event else { continue }
                // An automatic record may schedule another request when a limit becomes eligible.
                if records[index].event.sequence == nil, retryAt != nil { continue }
                records[index].completedAt = now
                records[index].outcome = stop == nil ? .gone : .stopped
                records[index].stop = stop
            }
        }

        mutating func recordDefinitiveReply(
            _ event: ExpiringResetEvent, send: ExpiringResetRecord.SendReceipt?,
            retryAt: Date? = nil, stop: ExpiringResetStop? = nil, now: Date
        ) {
            guard let send, let record = records.first(where: { $0.event == event && $0.idempotencyKey == send.key })
            else { return }
            settleKey(record, retryAt: retryAt, stop: stop, now: now)
        }

        func pendingManual(for owner: AccountIdentity, at date: Date) -> ExpiringResetRecord? {
            records.first { $0.event.owner == owner && $0.event.sequence != nil && $0.blocksSibling(at: date) }
        }

        mutating func prepareManual(_ event: ExpiringResetEvent, observedAt: Date, now: Date) -> ExpiringResetRecord? {
            guard !records.contains(where: { $0.wasUsed(since: observedAt, by: event.owner) }) else { return nil }
            if let pending = pendingManual(for: event.owner, at: now) { return pending }
            let sameExpiry = records.filter { $0.event.owner == event.owner && $0.event.expiry == event.expiry }
            // A confirmation owns its own record, even if another credit has the same expiry.
            let sequence = (sameExpiry.compactMap(\.event.sequence).max() ?? 0) + 1
            let record = ExpiringResetRecord(event: .init(owner: event.owner, expiry: event.expiry, sequence: sequence))
            records.append(record)
            return record
        }

        func unresolvedKey(for creditID: String?, owner: AccountIdentity) -> UUID? {
            let matches = records.filter {
                $0.event.owner == owner && $0.lastSendReply != .definitive && $0.matchesPreviousCredit(creditID)
            }
            let last = matches.max {
                ($0.lastAttempt ?? $0.completedAt ?? .distantPast) < ($1.lastAttempt ?? $1.completedAt ?? .distantPast)
            }
            return last?.idempotencyKey
        }

        mutating func finish(
            _ event: ExpiringResetEvent, outcome: ExpiringResetRecord.Outcome, stop: ExpiringResetStop? = nil, now: Date
        ) -> ExpiringResetRecord? {
            guard let index = records.firstIndex(where: { $0.event == event }) else { return nil }
            let prior = records[index]
            // Positive upstream evidence supersedes a competing expiry sweep.
            guard prior.isPending || (outcome == .used && prior.outcome != .used) else { return nil }
            records[index].outcome = outcome
            records[index].completedAt = now
            records[index].stop = stop
            return records[index]
        }

        mutating func prune(now: Date) {
            let cutoff = now.addingTimeInterval(-30 * 24 * 60 * 60)
            records.removeAll { record in
                if let completedAt = record.completedAt { return completedAt < cutoff }
                if let hardEnd = record.pinHardEnd { return hardEnd < cutoff }
                return record.event.sequence != nil && record.event.expiry < cutoff
            }
        }
    }

    private let file: URL?
    let disableMarker: ExpiringResetDisableMarker
    private let queue = DispatchQueue(label: "Pacemark.ExpiringResetJournal", qos: .utility)
    private let sequence = Mutex<UInt64>(0)
    private let persistence: any UsageHistoryPersisting

    init(file: URL, persistence: (any UsageHistoryPersisting)? = nil, disableMarker: URL? = nil) {
        self.file = file
        self.disableMarker = ExpiringResetDisableMarker(file: disableMarker ?? file.appendingPathExtension("disable"))
        self.persistence = persistence ?? FileUsageHistoryPersistence(url: file, temporaryPrefix: ".expiring-resets.v1.")
    }

    init() {
        file = nil
        disableMarker = ExpiringResetDisableMarker()
        persistence = InMemoryUsageHistoryPersistence()
    }

    func pendingDisableToken(republish: Bool = false) async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result {
                    let token = try self.disableMarker.token()
                    guard token == nil, republish else { return token }
                    return try? self.disableMarker.request(keepExisting: true)
                })
            }
        }
    }

    /// The separate lock inode survives atomic replacement. Nothing runs on the UI actor
    /// except the final consent check. A failed journal write cannot submit a consume call.
    func transaction<Result: Sendable>(
        _ update: @escaping @Sendable (inout State) throws -> Result,
        afterSave: @escaping @Sendable (inout State, inout Result) throws -> Void = { _, _ in }
    ) async throws -> (State, Result, UInt64) {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Swift.Result {
                    let (state, result) = try self.updateLocked(update, afterSave: afterSave)
                    let revision = self.sequence.withLock { $0 &+= 1; return $0 }
                    return (state, result, revision)
                })
            }
        }
    }

    private func updateLocked<Result>(
        _ update: (inout State) throws -> Result, afterSave: (inout State, inout Result) throws -> Void
    ) throws -> (State, Result) {
        if let file {
            return try Self.withLock(file) { try updateStoredState(update, afterSave: afterSave) }
        }
        return try updateStoredState(update, afterSave: afterSave)
    }

    private func updateStoredState<Result>(
        _ update: (inout State) throws -> Result, afterSave: (inout State, inout Result) throws -> Void
    ) throws -> (State, Result) {
        var state = try persistence.read().map { try JSONDecoder().decode(State.self, from: $0) } ?? State()
        let prior = state
        var result = try update(&state)
        if state != prior { try persistence.replace(with: JSONEncoder().encode(state)) }
        let saved = state
        try afterSave(&state, &result)
        if state != saved { try persistence.replace(with: JSONEncoder().encode(state)) }
        return (state, result)
    }

    fileprivate static func withLock<Result>(_ file: URL, _ body: () throws -> Result) throws -> Result {
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var lock: Int32
        repeat {
            lock = open(file.appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        } while lock < 0 && errno == EINTR
        guard lock >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(lock) }
        var status: Int32
        repeat { status = flock(lock, LOCK_EX) } while status < 0 && errno == EINTR
        guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return try body()
    }
}

/// Lives in Preferences in the app, so an unwritable journal can't hide a revocation.
/// Its lock spans only marker operations and the atomic pipe write, never a MainActor hop.
final class ExpiringResetDisableMarker: Sendable {
    private let file: URL?
    private let memory = Mutex<Data?>(nil)

    init(file: URL? = nil) { self.file = file }

    private func persistence(for file: URL) -> FileUsageHistoryPersistence {
        .init(url: file, temporaryPrefix: ".\(file.lastPathComponent)-")
    }

    @discardableResult
    func request(keepExisting: Bool = false) throws -> Data {
        guard let file else {
            return memory.withLock { current in
                if keepExisting, let current { return current }
                let token = Data(UUID().uuidString.utf8)
                current = token
                return token
            }
        }
        let persistence = persistence(for: file)
        return try ExpiringResetLedger.withLock(file) {
            if keepExisting, let token = try persistence.read() { return token }
            let token = Data(UUID().uuidString.utf8)
            try persistence.replace(with: token)
            return token
        }
    }

    func token() throws -> Data? {
        guard let file else { return memory.withLock { $0 } }
        return try ExpiringResetLedger.withLock(file) { try persistence(for: file).read() }
    }

    func clear(_ token: Data) throws {
        guard let file else {
            memory.withLock { current in if current == token { current = nil } }
            return
        }
        let persistence = persistence(for: file)
        try ExpiringResetLedger.withLock(file) {
            if try persistence.read() == token { try persistence.remove() }
        }
    }

    func whileEnabled<Result>(_ body: () throws -> Result) throws -> Result? {
        guard let file else { return try memory.withLock { current in try current == nil ? body() : nil } }
        return try ExpiringResetLedger.withLock(file) {
            guard try persistence(for: file).read() == nil else { return nil }
            return try body()
        }
    }
}
