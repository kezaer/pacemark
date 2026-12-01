import CryptoKit
import Darwin
import Foundation

public enum ExpiringResetLeadTime: Int, CaseIterable, Codable, Sendable {
    case five = 5, ten = 10, fifteen = 15, thirty = 30
    var interval: TimeInterval { Double(rawValue * 60) }
}

public struct ExpiringResetSettings: Codable, Equatable, Sendable {
    public var isEnabled = false
    public var leadTime = ExpiringResetLeadTime.ten
}

struct ExpiringResetEvent: Codable, Equatable, Sendable {
    let owner: AccountIdentity
    let expiry: Date

    init(owner: AccountIdentity, expiry: Date) {
        self.owner = owner
        self.expiry = Date(timeIntervalSince1970: expiry.timeIntervalSince1970.rounded(.down))
    }
}

struct ExpiringResetRecord: Codable, Equatable, Sendable {
    enum Outcome: String, Codable, Sendable { case scheduled, retrying, used, expired }
    let event: ExpiringResetEvent
    let idempotencyKey: UUID
    var outcome = Outcome.scheduled
    var lastAttempt: Date?
    var completedAt: Date?
    private var creditDigest: Data?

    init(event: ExpiringResetEvent) {
        self.event = event
        self.idempotencyKey = UUID()
    }

    var isPending: Bool { completedAt == nil }

    var canReportExpiryAt: Date {
        // A second instance gives an in-flight app-server reply time to reach the journal.
        max(event.expiry, lastAttempt?.addingTimeInterval(15) ?? event.expiry)
    }

    func nextWake(lead: ExpiringResetLeadTime) -> Date {
        let start = event.expiry.addingTimeInterval(-lead.interval)
        let retry = lastAttempt?.addingTimeInterval(60) ?? start
        return min(event.expiry, max(start, retry))
    }

    mutating func pin(_ creditID: String) -> Bool {
        let digest = Data(SHA256.hash(data: Data(creditID.utf8)))
        guard creditDigest == nil || creditDigest == digest else { return false }
        creditDigest = digest
        return true
    }

    func matchesPin(_ creditID: String) -> Bool {
        creditDigest.map { $0 == Data(SHA256.hash(data: Data(creditID.utf8))) } ?? true
    }
}

struct ExpiringResetLedger: Sendable {
    struct State: Codable, Equatable, Sendable {
        var settings = ExpiringResetSettings()
        var records: [ExpiringResetRecord] = []

        mutating func observe(_ events: [ExpiringResetEvent]) {
            for event in events where !records.contains(where: { $0.event == event }) {
                records.append(.init(event: event))
            }
        }

        mutating func reserve(_ event: ExpiringResetEvent, now: Date) -> ExpiringResetRecord? {
            guard settings.isEnabled, now < event.expiry,
                  let index = records.firstIndex(where: { $0.event == event }),
                  records[index].isPending, !(now < records[index].nextWake(lead: settings.leadTime))
            else { return nil }
            records[index].outcome = .retrying
            records[index].lastAttempt = now
            return records[index]
        }

        mutating func authorize(_ attempt: ExpiringResetRecord, creditID: String, now: Date) -> Bool {
            guard settings.isEnabled, now < attempt.event.expiry,
                  !(now < attempt.event.expiry.addingTimeInterval(-settings.leadTime.interval)),
                  let index = records.firstIndex(where: { $0.event == attempt.event }),
                  records[index].isPending, records[index].lastAttempt == attempt.lastAttempt
            else { return false }
            return records[index].pin(creditID)
        }

        mutating func finish(_ event: ExpiringResetEvent, outcome: ExpiringResetRecord.Outcome, now: Date) -> Bool {
            guard let index = records.firstIndex(where: { $0.event == event }), records[index].isPending else {
                return false
            }
            records[index].outcome = outcome
            records[index].completedAt = now
            return true
        }
    }

    let file: URL

    /// The separate lock inode survives atomic replacement of the journal. A failed read or
    /// write aborts the transaction, so an unreadable journal can never authorize redemption.
    func transaction<Result>(_ update: (inout State) -> Result) throws -> (State, Result) {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lock = open(file.appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw POSIXError(.EIO) }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw POSIXError(.EIO) }
        var state: State
        do {
            state = try JSONDecoder().decode(State.self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            state = State()
        }
        let prior = state
        let result = update(&state)
        if state != prior {
            try JSONEncoder().encode(state).write(to: file, options: .atomic)
        }
        return (state, result)
    }
}
