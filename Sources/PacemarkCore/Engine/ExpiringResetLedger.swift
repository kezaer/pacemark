import CryptoKit
import Darwin
import Foundation
import Synchronization

public enum ExpiringResetLeadTime: Int, CaseIterable, Codable, Sendable {
    case one = 1, two, three, four, five, six, seven, eight, nine, ten
    var interval: TimeInterval { Double(rawValue * 60) }
}

public struct ExpiringResetSettings: Codable, Equatable, Sendable {
    public var isEnabled = false
    public var leadTime = ExpiringResetLeadTime.ten

    private enum CodingKeys: String, CodingKey { case isEnabled, leadTime }

    init() {}

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try values.decode(Bool.self, forKey: .isEnabled)
        leadTime = (try? values.decode(ExpiringResetLeadTime.self, forKey: .leadTime)) ?? .ten
    }
}

struct ExpiringResetEvent: Codable, Hashable, Sendable {
    let owner: AccountIdentity
    let expiry: Date

    init(owner: AccountIdentity, expiry: Date) {
        self.owner = owner
        self.expiry = Self.expiryKey(expiry)
    }

    static func expiryKey(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }
}

struct ExpiringResetRecord: Codable, Equatable, Sendable {
    enum Outcome: String, Codable, Sendable { case scheduled, retrying, used, expired, gone, stopped }
    enum SendReply: String, Codable, Sendable { case unconfirmed, definitive }
    let event: ExpiringResetEvent
    let idempotencyKey: UUID
    var outcome = Outcome.scheduled
    var lastAttempt: Date?
    var lastSendReply: SendReply?
    var preflightRetryAt: Date?
    var eligibilityRetryAt: Date?
    var completedAt: Date?
    var stop: ExpiringResetStop?
    private(set) var availableCountAtSend: Int?
    private var creditDigest: Data?

    // Existing journals already have a retry key. Decode it instead of generating a new one.
    private enum CodingKeys: String, CodingKey {
        case event, idempotencyKey, outcome, lastAttempt, lastSendReply, preflightRetryAt, eligibilityRetryAt, completedAt, stop
        case availableCountAtSend, creditDigest
    }

    init(event: ExpiringResetEvent) {
        self.event = event
        idempotencyKey = UUID()
    }

    var isPending: Bool { completedAt == nil }
    var isPinned: Bool { creditDigest != nil }
    var wasAttempted: Bool { lastAttempt != nil || preflightRetryAt != nil }

    var canReportExpiryAt: Date {
        max(event.expiry, lastAttempt?.addingTimeInterval(CodexExpiringResetTransport.expiryGrace) ?? event.expiry)
    }

    func nextWake(lead: ExpiringResetLeadTime, afterHomeFailure: Bool = false) -> Date {
        let start = event.expiry.addingTimeInterval(-lead.interval)
        let retry = afterHomeFailure && lastSendReply == .definitive ? start : lastAttempt?.addingTimeInterval(60) ?? start
        // If backoff reaches the deadline, the next wake settles expiry without another send.
        return min(event.expiry, max(start, retry, preflightRetryAt ?? start, eligibilityRetryAt ?? start))
    }

    func matchesPin(_ creditID: String) -> Bool {
        creditDigest == Data(SHA256.hash(data: Data(creditID.utf8)))
    }

    mutating func reserve(creditID: String, count: Int, now: Date) {
        creditDigest = Data(SHA256.hash(data: Data(creditID.utf8)))
        availableCountAtSend = count
        outcome = .retrying
        lastAttempt = now
        lastSendReply = .unconfirmed
        preflightRetryAt = nil
        eligibilityRetryAt = nil
    }
}

final class ExpiringResetLedger: Sendable {
    struct State: Codable, Equatable, Sendable {
        static let retention: TimeInterval = 30 * 24 * 60 * 60
        var settings = ExpiringResetSettings()
        var records: [ExpiringResetRecord] = []

        mutating func observe(_ events: [ExpiringResetEvent]) {
            var known = Set(records.map(\.event))
            for event in events where known.insert(event).inserted {
                records.append(.init(event: event))
            }
        }

        mutating func recordDefinitiveReply(_ event: ExpiringResetEvent, sentAt: Date?, retryAt: Date? = nil) {
            guard let sentAt, let index = records.firstIndex(where: { $0.event == event && $0.lastAttempt == sentAt })
            else { return }
            records[index].lastSendReply = .definitive
            records[index].eligibilityRetryAt = retryAt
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
            let cutoff = now.addingTimeInterval(-Self.retention)
            records.removeAll { record in record.completedAt.map { $0 < cutoff } == true }
        }
    }

    let file: URL
    let disableMarker: ExpiringResetDisableMarker
    private let queue = DispatchQueue(label: "Pacemark.ExpiringResetJournal", qos: .utility)
    private let sequence = Mutex<UInt64>(0)
    private let persistence: any UsageHistoryPersisting

    init(file: URL, persistence: (any UsageHistoryPersisting)? = nil, disableMarker: URL? = nil) {
        self.file = file
        self.disableMarker = ExpiringResetDisableMarker(file: disableMarker ?? file.appendingPathExtension("disable"))
        self.persistence = persistence ?? FileUsageHistoryPersistence(url: file, temporaryPrefix: ".expiring-resets.v1.")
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
        try Self.withLock(file) {
            var state = try persistence.read().map { try JSONDecoder().decode(State.self, from: $0) } ?? State()
            let prior = state
            var result = try update(&state)
            if state != prior { try persistence.replace(with: JSONEncoder().encode(state)) }
            let saved = state
            try afterSave(&state, &result)
            if state != saved { try persistence.replace(with: JSONEncoder().encode(state)) }
            return (state, result)
        }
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
struct ExpiringResetDisableMarker: Sendable {
    let file: URL

    private var persistence: FileUsageHistoryPersistence {
        .init(url: file, temporaryPrefix: ".\(file.lastPathComponent)-")
    }

    @discardableResult
    func request(keepExisting: Bool = false) throws -> Data {
        try ExpiringResetLedger.withLock(file) {
            if keepExisting, let token = try persistence.read() { return token }
            let token = Data(UUID().uuidString.utf8)
            try persistence.replace(with: token)
            return token
        }
    }

    func token() throws -> Data? { try ExpiringResetLedger.withLock(file) { try persistence.read() } }

    func clear(_ token: Data) throws {
        try ExpiringResetLedger.withLock(file) {
            if try persistence.read() == token { try persistence.remove() }
        }
    }

    func whileEnabled<Result>(_ body: () throws -> Result) throws -> Result? {
        try ExpiringResetLedger.withLock(file) {
            guard try persistence.read() == nil else { return nil }
            return try body()
        }
    }
}
