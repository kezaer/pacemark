import Foundation
import Synchronization
import Testing
@testable import PacemarkCore

@MainActor
struct ExpiringResetTests {
    @Test func defaultOffAndEarliestKnownExpiryUsesOneCreditThenReReads() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = rig.store()
        let row = try #require(store.displayAccounts(for: .codex).first)
        #expect(!store.expiringResets.settings.isEnabled)
        #expect(store.expiringResets.settings.leadTime == .ten)
        #expect(store.expiringResetRow(for: row).status == .supported(.next(rig.expiry.addingTimeInterval(-600))))
        await store.expiringResets.advance(store)
        #expect(rig.transport.reads == 0)

        store.setExpiringResetsEnabled(true)
        rig.clock.advance(59)
        await store.expiringResets.advance(store)
        #expect(rig.transport.reads == 0)
        rig.clock.advance(1)
        await store.expiringResets.advance(store)
        await rig.notifications.waitForPendingPosts()
        #expect(rig.transport.sent.map(\.credit) == ["a"])
        #expect(store.expiringResetRow(for: row).status == .supported(.used(rig.clock.now, next: rig.nextOpportunity)))
        let alert = try #require(await rig.poster.posts.first)
        #expect(alert.calloutText == "Used a reset before it expired")
        #expect(alert.target?.account == row.key)

        await store.expiringResets.advance(store)
        #expect(rig.transport.sent.count == 1)
        for _ in 0..<100 where rig.provider.fetchCount == 0 { await Task.yield() }
        #expect(rig.provider.fetchCount > 0)
    }

    @Test func retryReadsAgainAndKeepsTheExactCreditAndKeyAcrossRelaunch() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        rig.transport.outcome = .failed(.transient("fixture reply lost"))
        let first = rig.store()
        first.setExpiringResetsEnabled(true)
        rig.clock.advance(60)
        await first.expiringResets.advance(first)
        let original = try #require(rig.transport.sent.first)

        let second = rig.store()
        let row = try #require(second.displayAccounts(for: .codex).first)
        #expect(second.expiringResets.settings.isEnabled)
        #expect(second.expiringResetRow(for: row).status == .supported(.retrying))
        rig.clock.advance(59)
        await second.expiringResets.advance(second)
        #expect(rig.transport.reads == 1)

        rig.transport.inventory.removeAll { $0.id == original.credit }
        rig.clock.advance(1)
        await second.expiringResets.advance(second)
        #expect(rig.transport.reads == 2)
        #expect(rig.transport.sent == [original])

        rig.transport.inventory.append(.init(id: original.credit, expiry: rig.expiry))
        rig.transport.outcome = .used
        rig.clock.advance(60)
        await second.expiringResets.advance(second)
        #expect(rig.transport.sent == [original, original])
        let third = rig.store()
        await third.expiringResets.advance(third)
        #expect(rig.transport.sent.count == 2)
    }

    @Test func twoInstancesReserveOnlyOneAttempt() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let first = rig.store()
        let second = rig.store()
        first.setExpiringResetsEnabled(true)
        rig.clock.advance(60)
        async let a: Void = first.expiringResets.advance(first)
        async let b: Void = second.expiringResets.advance(second)
        _ = await (a, b)
        #expect(rig.transport.sent.count == 1)
        #expect(rig.transport.reads == 1)
    }

    @Test func wakeInsideLeadActsImmediatelyAndDeadlineStopsRetries() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = rig.store()
        let row = try #require(store.displayAccounts(for: .codex).first)
        store.setExpiringResetsEnabled(true)
        rig.transport.outcome = .failed(.transient("fixture unavailable"))
        rig.clock.advance(500)
        store.systemDidWake()
        await store.expiringResets.advance(store)
        #expect(rig.transport.sent.count == 1)
        rig.clock.advance(160)
        store.systemDidWake()
        await store.expiringResets.advance(store)
        await rig.notifications.waitForPendingPosts()
        #expect(rig.transport.reads == 1)
        #expect(store.expiringResetRow(for: row).status == .supported(.expired(attempted: true, next: rig.nextOpportunity)))
        #expect(await rig.poster.posts.map(\.calloutText) == ["Couldn’t use an expiring reset"])
    }

    @Test func relaunchAfterExpiryRecordsMissWithoutSendingOrAlerting() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let first = rig.store()
        first.setExpiringResetsEnabled(true)
        rig.clock.advance(661)
        let second = rig.store()
        second.systemDidWake()
        await second.expiringResets.advance(second)
        await rig.notifications.waitForPendingPosts()
        let row = try #require(second.displayAccounts(for: .codex).first)
        #expect(second.expiringResetRow(for: row).status == .supported(.expired(attempted: false, next: rig.nextOpportunity)))
        #expect(rig.transport.reads == 0)
        #expect(await rig.poster.posts.isEmpty)
    }

    @Test func freshReadRechecksLeadConsentAndEarlierGrants() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = rig.store()
        store.setExpiringResetLeadTime(.five)
        store.setExpiringResetsEnabled(true)
        rig.clock.advance(359)
        await store.expiringResets.advance(store)
        #expect(rig.transport.reads == 0)
        rig.clock.advance(1)
        rig.transport.inventory.append(.init(id: "new-earlier", expiry: rig.expiry.addingTimeInterval(-30)))
        await store.expiringResets.advance(store)
        #expect(rig.transport.reads == 1)
        #expect(rig.transport.sent.isEmpty)
        rig.transport.beforeSelection = { store.setExpiringResetsEnabled(false) }
        await store.expiringResets.advance(store)
        #expect(rig.transport.reads == 2)
        #expect(rig.transport.sent.isEmpty)
    }

    @Test func settingsProjectionExplainsUnsupportedAndDisabledAccounts() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let homePath = try #require(CanonicalHomePath(trustedCanonical: rig.directory.path))
        let borrowed = ProviderAccount(borrowing: .init(path: homePath, source: .manual), providerID: .codex, label: "Attached")
        let store = rig.store(extra: [borrowed, .builtIn(for: .claude)])
        let claude = try #require(store.displayAccounts(for: .claude).first)
        let attached = try #require(store.displayAccounts(for: .codex).first(where: { $0.key == borrowed.key }))
        #expect(store.expiringResetRow(for: claude).status == .unsupported("Claude Code’s usage report doesn’t show when banked resets expire."))
        #expect(store.expiringResetRow(for: attached).status == .unsupported("Attached Codex homes are read-only."))
        store.setExpiringResetsEnabled(true)
        store.setSurfaceEnabled(false, for: .codexSubscription)
        let main = try #require(store.displayAccounts(for: .codex).first(where: { $0.key != borrowed.key }))
        #expect(store.expiringResetRow(for: main).status == .paused("Turned off in Accounts"))
        rig.clock.advance(360)
        await store.expiringResets.advance(store)
        #expect(rig.transport.reads == 0)
    }

    @Test func corruptJournalFailsClosed() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        try Data("not a journal".utf8).write(to: rig.journal)
        let store = rig.store()
        store.setExpiringResetsEnabled(true)
        rig.clock.advance(360)
        await store.expiringResets.advance(store)
        #expect(store.expiringResets.journalUnavailable)
        #expect(rig.transport.reads == 0)
    }

    @MainActor private struct Rig {
        let clock = Clock()
        let directory: URL
        let expiry: Date
        let owner = AccountIdentity.codex(accountID: "fixture-expiring-reset-owner")!
        let account = ProviderAccount.builtIn(for: .codex)
        let provider: CountingProvider
        let transport: Transport
        let poster = Poster()
        let notifications: NotificationCoordinator

        var journal: URL { directory.appendingPathComponent("journal.json") }
        var nextOpportunity: Date { expiry.addingTimeInterval(3_000) }

        init() throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            expiry = clock.now.addingTimeInterval(660)
            transport = Transport(inventory: [
                .init(id: "later", expiry: expiry.addingTimeInterval(3600)),
                .init(id: "b", expiry: expiry), .init(id: "a", expiry: expiry),
            ])
            provider = CountingProvider(snapshot: .init(
                providerID: .codex, windows: [], planLabel: "Pro", bankedResets: 4,
                bankedCreditDetails: .init(credits: [
                    .init(expiresAt: nil, grantedAt: nil),
                    .init(expiresAt: expiry.addingTimeInterval(3600), grantedAt: nil),
                    .init(expiresAt: expiry, grantedAt: nil), .init(expiresAt: expiry, grantedAt: nil),
                ], observedAt: clock.now), capturedAt: clock.now, freshness: .live
            ).withIdentity(.known(owner)))
            notifications = NotificationCoordinator(poster: poster)
        }

        func store(extra: [ProviderAccount] = []) -> UsageStore {
            let automation = ExpiringResetAutomation(journal: journal, automatic: false, attempt: transport.attempt)
            let fixtureProviders: [any UsageProvider] = [provider] + extra.map { account in
                DemoUsageProvider(id: account.providerID, displayName: account.providerID.displayName,
                                  snapshot: .pending(for: account.providerID), accountID: account.id)
            }
            let store = UsageStore(
                providers: fixtureProviders, preferences: Preferences(defaults: DemoMemoryDefaults()),
                accounts: [account] + extra, accountStorage: DemoAccountStorage(),
                notificationCoordinator: notifications, expiringResets: automation, now: { [clock] in clock.now }
            )
            store.snapshots[account.key] = provider.snapshot
            return store
        }

        func cleanUp() { try? FileManager.default.removeItem(at: directory) }
    }

    private final class Clock: Sendable {
        private let time = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
        var now: Date { time.withLock { $0 } }
        func advance(_ seconds: TimeInterval) { time.withLock { $0.addTimeInterval(seconds) } }
    }

    private final class CountingProvider: UsageProvider, Sendable {
        let id = ProviderID.codex
        let displayName = "Codex"
        let snapshot: UsageSnapshot
        private let fetches = Mutex(0)
        var fetchCount: Int { fetches.withLock { $0 } }

        init(snapshot: UsageSnapshot) { self.snapshot = snapshot }

        func fetchSnapshot() async -> UsageSnapshot {
            fetches.withLock { $0 += 1 }
            return snapshot
        }
    }

    @MainActor private final class Transport {
        struct Send: Equatable { let credit: String; let key: UUID }
        var inventory: [CodexResetCredit]
        var outcome: ExpiringResetResult = .used
        var beforeSelection: (() -> Void)?
        var sent: [Send] = []
        var reads = 0

        init(inventory: [CodexResetCredit]) { self.inventory = inventory }

        func attempt(_ operation: CodexResetOperation, account: ProviderAccount) async -> ExpiringResetResult {
            reads += 1
            beforeSelection?()
            guard let credit = operation.selectCredit(inventory) else { return .failed(.transient("fixture declined")) }
            sent.append(.init(credit: credit, key: operation.attempt.idempotencyKey))
            return outcome
        }
    }

    private actor Poster: NotificationPosting {
        var posts: [NotificationContent] = []
        func post(_ content: NotificationContent) -> Bool {
            posts.append(content)
            return true
        }
    }
}
