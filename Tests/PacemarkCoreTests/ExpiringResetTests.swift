import Foundation
import Synchronization
import Testing
@testable import PacemarkCore

@MainActor
struct ExpiringResetTests {
    // P4
    // P2
    @Test(arguments: ["1", "5", "10", "15", "30", "0", "11", "null", "\"5\"", "1.5", "{}"])
    func storedLeadTimesLoadAndEncodeAsWholeMinutes(stored: String) throws {
        let data = Data(#"{"isEnabled":true,"leadTime":\#(stored)}"#.utf8)
        let settings = try JSONDecoder().decode(ExpiringResetSettings.self, from: data)
        let expected = ["1": 1, "5": 5, "10": 10][stored] ?? 10

        #expect(settings.isEnabled)
        #expect(settings.leadTime.rawValue == expected)
        let encoded = try JSONEncoder().encode(settings)
        let fields = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(fields["leadTime"] as? Int == expected)
        #expect(ExpiringResetLeadTime.allCases.map(\.rawValue) == Array(1...10))
    }

    @Test func missingStoredLeadTimeKeepsConsentAndUsesTenMinutes() throws {
        let settings = try JSONDecoder().decode(ExpiringResetSettings.self, from: Data(#"{"isEnabled":true}"#.utf8))
        #expect(settings.isEnabled)
        #expect(settings.leadTime == .ten)
    }

    @Test func inventoryKeepsEveryReportedExpiryAndMarksOneEventPerDeadline() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let owner = try #require(AccountIdentity.codex(accountID: "fixture-many-resets"))
        let dates = (1...13).map { now.addingTimeInterval(Double($0) * 86_400) }
        let expected = [dates[0]] + dates
        let snapshot = reading(count: 15, expiries: Array(expected.reversed()) + [nil], at: now)
        var settings = ExpiringResetSettings()
        settings.isEnabled = true
        settings.leadTime = .five
        let automation = ExpiringResetAutomation(fixtureSettings: settings, previewsInventory: true)
        let enabled = automation.presentation(owner: owner, readings: [snapshot], now: now,
                                              eligible: true, previewEligible: true)
        #expect(enabled.entries.map(\.expiry) == expected)
        #expect(enabled.entries.filter(\.isNext).map(\.expiry) == [dates[0]])
        #expect(enabled.entries[1].state == nil)
        #expect(enabled.entries.last?.state == .scheduled)
        #expect(enabled.next?.date == dates[0].addingTimeInterval(-300))
        #expect(enabled.next?.label.text.hasSuffix("5 minutes before expiry") == true)
        #expect(enabled.next?.label.spoken.contains("1 day") == true)
        #expect(enabled.entries.first?.when.help.contains("2027") == true)
        #expect(enabled.unknownExpiries == 1)

        let off = ExpiringResetAutomation().presentation(owner: owner, readings: [snapshot], now: now,
                                                        eligible: true, previewEligible: true)
        #expect(off.entries.map(\.expiry) == expected)
        #expect(off.next == nil)
        #expect(off.entries.allSatisfy { !$0.isNext && $0.state == nil })
        #expect(off.summary == enabled.summary)
    }

    @Test func inventoryHandlesMissingZeroAndRetainedEvidence() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiry = now.addingTimeInterval(1200)
        let stale = reading(count: 2, expiries: [expiry, nil], at: now.addingTimeInterval(-7200))
            .markedStale(.transient("Fixture unavailable"))
        let old = reading(count: 2, expiries: [expiry], at: now.addingTimeInterval(-86_400))
        let automation = ExpiringResetAutomation()
        func inventory(_ snapshots: UsageSnapshot...) -> ExpiringResetPresentation {
            automation.presentation(owner: nil, readings: snapshots, now: now, eligible: false, previewEligible: false)
        }
        let unknown = inventory(.pending(for: .codex))
        #expect(unknown.summary.text == "Reset inventory unavailable")
        #expect(unknown.entries.isEmpty && unknown.freshness == nil)
        let countOnly = inventory(reading(count: 12, at: now))
        #expect(countOnly.summary.text == "12 banked resets · Expiry not available yet")
        #expect(countOnly.entries.isEmpty && countOnly.unknownExpiries == 12)
        let zero = inventory(reading(count: 0, at: now), stale)
        #expect(zero.summary.text == "No banked resets")
        #expect(zero.entries.isEmpty && zero.freshness == nil)
        for retained in [inventory(stale), inventory(old), inventory(stale, reading(count: 2, at: now))] {
            #expect(retained.freshness?.spoken.contains("Stale reading. Last read") == true)
            #expect(retained.entries.map(\.expiry) == [expiry])
            #expect(retained.next == nil)
        }
    }

    @Test func actualNextAttemptSkipsAnEarlierExpiryInBackoffAndHistoryStaysWithItsOwner() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let owner = try #require(AccountIdentity.codex(accountID: "fixture-reset-owner"))
        let other = try #require(AccountIdentity.codex(accountID: "fixture-other-owner"))
        let retryExpiry = now.addingTimeInterval(480)
        let nextExpiry = now.addingTimeInterval(540)
        func event(_ expiry: Date) -> ExpiringResetEvent { .init(owner: owner, expiry: expiry) }
        let active = event(now.addingTimeInterval(240))
        var retry = ExpiringResetRecord(event: event(retryExpiry))
        retry.preflightRetryAt = now.addingTimeInterval(260)
        var used = ExpiringResetRecord(event: event(now.addingTimeInterval(-60)))
        used.outcome = .used
        used.completedAt = now.addingTimeInterval(-120)
        var expired = ExpiringResetRecord(event: event(now.addingTimeInterval(-86_400)))
        expired.outcome = .expired
        expired.completedAt = expired.event.expiry
        var old = ExpiringResetRecord(event: event(now.addingTimeInterval(-31 * 86_400)))
        old.outcome = .used
        old.completedAt = old.event.expiry
        var anotherOwner = ExpiringResetRecord(event: .init(owner: other, expiry: used.event.expiry))
        anotherOwner.outcome = .used
        anotherOwner.completedAt = used.completedAt
        let records = [anotherOwner, old, expired, used, retry, ExpiringResetRecord(event: active)]
        let snapshot = reading(count: 3, expiries: [retryExpiry, nextExpiry, active.expiry], at: now)
        var settings = ExpiringResetSettings()
        settings.isEnabled = true
        settings.leadTime = .five
        let automation = ExpiringResetAutomation(fixtureSettings: settings, records: records, active: active,
                                               previewsInventory: true)
        let projection = automation.presentation(owner: owner, readings: [snapshot], now: now,
                                                 eligible: true, previewEligible: true)
        #expect(projection.entries.map(\.state) == [.inProgress, .retrying, .scheduled])
        #expect(projection.entries.filter(\.isNext).map(\.expiry) == [nextExpiry])
        #expect(projection.next?.date == now.addingTimeInterval(240))
        #expect(projection.recent.map(\.state) == [.used, .expired])
        #expect(projection.recent.first?.when.spoken.contains("2 minutes ago") == true)

        settings.isEnabled = false
        let disabled = ExpiringResetAutomation(fixtureSettings: settings, records: records)
        let readOnly = disabled.presentation(owner: owner, readings: [snapshot], now: now,
                                            eligible: true, previewEligible: true)
        #expect(readOnly.next == nil)
        #expect(readOnly.recent == projection.recent)
    }

    @Test func unsupportedHomeShowsOnlyReportedInventoryWithoutAnAttempt() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = await rig.store()
        store.setExpiringResetsEnabled(true)
        await store.expiringResets.waitForSettingsEdit()
        await store.expiringResets.waitForReconciliation()
        store.observedCLIVersions[rig.account.key] = "v0.142.0"
        let row = try #require(store.expiringResetRows.first)
        #expect(row.pauseReason == "Update Codex to use resets")
        #expect(row.inventory.entries.map(\.expiry) == [rig.expiry, rig.expiry, rig.later])
        #expect(row.inventory.next == nil)
        store.snapshots[rig.account.key] = reading(count: nil, at: rig.clock.now)
        #expect(store.expiringResetRows.first?.inventory.summary.text == "Reset inventory unavailable")
        #expect(rig.transport.reads == 0)
    }

    private func reading(count: Int?, expiries: [Date?] = [], at now: Date) -> UsageSnapshot {
        UsageSnapshot(providerID: .codex, windows: [], planLabel: nil, bankedResets: count,
                      bankedCreditDetails: expiries.isEmpty ? nil : .init(credits: expiries.map {
                          .init(expiresAt: $0, grantedAt: nil)
                      }, observedAt: now), capturedAt: now, freshness: .live)
    }

    enum ManualResetRow: CaseIterable {
        case builtIn, owned, folder, t3
    }

    @Test(arguments: ManualResetRow.allCases)
    func manualResetIsBlockedWhileAutomationSends(row: ManualResetRow) async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let path = try #require(BorrowedHomePaths.existingDirectory(rig.directory))
        let extra: ProviderAccount? = switch row {
        case .builtIn: nil
        case .owned: ProviderAccount(id: AccountID("owned"), providerID: .codex, label: "Work")
        case .folder: ProviderAccount(borrowing: .init(path: path, source: .manual), providerID: .codex, label: "Folder")
        case .t3: ProviderAccount(borrowing: .init(path: path, source: .t3Instance(instanceID: "100", displayName: "100")),
                                  providerID: .codex, label: "100")
        }
        let store = await rig.store(extra: extra.map { [$0] } ?? [], consumeManualReset: { _, _ in
            Issue.record("Manual reset reached the transport during an automatic send")
            return .success(.noCredit)
        })
        let key = extra?.key ?? rig.account.key
        if let extra {
            store.snapshots[extra.key] = rig.provider.snapshot
            store.observedCLIVersions[rig.account.key] = "v0.172.0"
            store.displayMergeMaps[.codex] = [rig.account.key: extra.key]
            #expect(store.displayAccounts(for: .codex).map(\.key) == [extra.key])
        }
        guard case .available(let offer) = store.manualResetStatus(for: key) else {
            Issue.record("Missing manual reset offer")
            return
        }
        rig.transport.beforeReply = {
            #expect(store.expiringResets.sendingAccount == rig.account.key)
            #expect(store.manualResetStatus(for: key) == .automatic)
            let inventory = store.expiringResetRows.first { $0.id == key }?.inventory
            #expect(inventory?.entries.first?.state == .inProgress)
            await store.useManualReset(offer)
        }
        store.setExpiringResetsEnabled(true)
        rig.clock.advance(60)
        await store.expiringResets.advance(store)
        #expect(rig.transport.sent.count == 1)
        #expect(store.expiringResets.sendingAccount == nil)
    }

    @Test func manualResetIsBlockedOnAnUnmergedHomeOfTheSendingOwner() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let t3 = try rig.t3Home()
        let other = ProviderAccount(id: .init("other-owner"), providerID: .codex, label: "Other")
        let store = await rig.store(extra: [t3, other], consumeManualReset: { _, _ in
            Issue.record("A sibling home reached the manual reset transport during an automatic send")
            return .success(.noCredit)
        })
        store.snapshots[t3.key] = rig.provider.snapshot
        let otherOwner = try #require(AccountIdentity.codex(accountID: "fixture-other-owner"))
        store.snapshots[other.key] = rig.provider.snapshot.withIdentity(.known(otherOwner))
        let offer = try #require(store.manualResetStatus(for: t3.key))
        guard case .available(let siblingOffer) = offer else { Issue.record("Missing manual reset offer"); return }
        let otherStatus = store.manualResetStatus(for: other.key)
        #expect(otherStatus != nil)
        #expect(store.displayMergeMaps[.codex] == nil)
        rig.transport.beforeReply = {
            #expect(store.expiringResets.sendingAccount == rig.account.key)
            #expect(store.manualResetStatus(for: t3.key) == .automatic)
            #expect(store.manualResetStatus(for: other.key) == otherStatus)
            await store.useManualReset(siblingOffer)
        }
        store.setExpiringResetsEnabled(true)
        rig.clock.advance(60)
        await store.expiringResets.advance(store)
        #expect(rig.transport.sent.count == 1)
    }

    @Test func defaultOffAndEarliestKnownExpiryUsesOneCreditThenReReads() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = await rig.store()
        let row = try #require(store.displayAccounts(for: .codex).first)
        #expect(!store.expiringResets.settings.isEnabled)
        #expect(store.expiringResets.settings.leadTime == .ten)
        let inventory = try #require(store.expiringResetRow(for: row)?.inventory)
        #expect(inventory.next == nil)
        #expect(inventory.entries.map(\.expiry) == [rig.expiry, rig.expiry, rig.later])
        #expect(inventory.entries.allSatisfy { $0.state == nil })
        #expect(inventory.unknownExpiries == 1)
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
        #expect(store.expiringResetRow(for: row)?.inventory.recent.first?.state == .used)
        #expect(store.expiringResetRow(for: row)?.inventory.next?.date == rig.nextOpportunity)
        let alert = try #require(await rig.poster.posts.first)
        #expect(alert.calloutText == "Used a reset before it expired")
        #expect(alert.target?.account == row.key)

        await store.expiringResets.advance(store)
        #expect(rig.transport.sent.count == 1)
        for _ in 0..<100 where rig.provider.fetchCount == 0 { await Task.yield() }
        #expect(rig.provider.fetchCount > 0)
    }

    // P4
    @Test func retryReadsAgainAndKeepsTheExactCreditAndKeyAcrossRelaunch() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        rig.transport.outcome = .unconfirmed(.transient("fixture reply lost"))
        let first = await rig.store()
        first.setExpiringResetsEnabled(true)
        rig.clock.advance(60)
        await first.expiringResets.advance(first)
        let original = try #require(rig.transport.sent.first)

        let second = await rig.store()
        let row = try #require(second.displayAccounts(for: .codex).first)
        #expect(second.expiringResets.settings.isEnabled)
        #expect(second.expiringResetRow(for: row)?.inventory.entries.first?.state == .retrying)
        rig.clock.advance(59)
        await second.expiringResets.advance(second)
        #expect(rig.transport.reads == 1)

        rig.clock.advance(1)
        await second.expiringResets.advance(second)
        #expect(rig.transport.reads == 2)
        #expect(rig.transport.sent == [original, original])
        rig.transport.outcome = .used
        rig.clock.advance(60)
        await second.expiringResets.advance(second)
        #expect(rig.transport.sent == [original, original, original])
        let third = await rig.store()
        await third.expiringResets.advance(third)
        #expect(rig.transport.sent.count == 3)
    }

    @Test func countOnlyReadAfterALostReplyWaitsForDetailedConfirmation() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = await rig.store()
        store.setExpiringResetsEnabled(true)
        rig.transport.outcome = .unconfirmed(.transient("Fixture reply lost"))
        rig.clock.advance(60)
        await store.expiringResets.advance(store)
        let original = try #require(rig.transport.sent.first)

        rig.transport.inventoryReply = Data(#"{"result":{"rateLimits":{},"rateLimitResetCredits":{"availableCount":0,"credits":null}}}"#.utf8)
        rig.clock.advance(60)
        await store.expiringResets.advance(store)
        await rig.notifications.waitForPendingPosts()
        #expect(store.expiringResetRows.first?.inventory.entries.first?.state == .retrying)
        #expect(rig.transport.sent == [original])
        #expect(await rig.poster.posts.isEmpty)
        #expect(rig.provider.invalidationCount == 0)

        rig.transport.inventoryReply = Data(#"{"result":{"rateLimits":{},"rateLimitResetCredits":{"availableCount":0,"credits":[{"id":"a","status":"redeemed"}]}}}"#.utf8)
        rig.clock.advance(60)
        await store.expiringResets.advance(store)
        await rig.notifications.waitForPendingPosts()
        #expect(rig.transport.sent == [original])
        #expect(store.expiringResetRows.first?.inventory.recent.first?.state == .used)
        #expect(store.expiringResetRows.first?.inventory.next?.date == rig.nextOpportunity)
        #expect(await rig.poster.posts.map(\.calloutText) == ["Used a reset before it expired"])
        #expect(rig.provider.invalidationCount == 1)
    }

    @Test(arguments: [true, false])
    func noEligibleLimitWaitsFiveMinutesAcrossRelaunchAndCanSucceedOrExpire(laterEligible: Bool) async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let first = await rig.store()
        first.setExpiringResetsEnabled(true)
        rig.transport.outcome = .waitingForEligibleLimit
        rig.clock.advance(60)
        await first.expiringResets.advance(first)
        let original = try #require(rig.transport.sent.first)
        let store = await rig.store()
        #expect(store.expiringResetRows.first?.inventory.entries.first?.state == .waitingForLimit)
        rig.clock.advance(299)
        await store.expiringResets.advance(store)
        #expect(rig.transport.reads == 1)
        #expect(await rig.poster.posts.isEmpty)

        if laterEligible { rig.transport.outcome = .used }
        rig.clock.advance(1)
        await store.expiringResets.advance(store)
        #expect(rig.transport.sent == [original, original])
        if laterEligible {
            #expect(store.expiringResetRows.first?.inventory.recent.first?.state == .used)
            #expect(store.expiringResetRows.first?.inventory.next?.date == rig.nextOpportunity)
        } else {
            #expect(store.expiringResetRows.first?.inventory.entries.first?.state == .waitingForLimit)
            rig.clock.advance(300)
            await store.expiringResets.advance(store)
            #expect(store.expiringResetRows.first?.inventory.recent.first?.state == .expired)
            #expect(rig.transport.sent == [original, original])
        }
        await rig.notifications.waitForPendingPosts()
        #expect(await rig.poster.posts.map(\.calloutText) == [laterEligible ? "Used a reset before it expired" : "Couldn’t use an expiring reset"])
    }

    @Test func missingCreditAfterDeadlineExpiresAfterDefinitiveNoEligibleLimitReply() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = await rig.store()
        store.setExpiringResetsEnabled(true)
        rig.transport.outcome = .waitingForEligibleLimit
        rig.clock.advance(60)
        await store.expiringResets.advance(store)
        #expect(try await rig.records.first { $0.event.expiry == rig.expiry }?.lastSendReply == .definitive)

        rig.transport.inventory.removeAll { $0.id == "a" }
        rig.clock.advance(rig.expiry.timeIntervalSince(rig.clock.now) + 1)
        await store.expiringResets.advance(store)
        await rig.notifications.waitForPendingPosts()

        #expect(try await rig.records.first { $0.event.expiry == rig.expiry }?.outcome == .expired)
        #expect(store.expiringResetRows.first?.inventory.recent.first?.state == .expired)
        #expect(rig.transport.reads == 2)
        #expect(rig.transport.sent.map(\.credit) == ["a"])
        #expect(await rig.poster.posts.map(\.calloutText) == ["Couldn’t use an expiring reset"])
    }

    @Test(arguments: [ExpiringResetResult.retry(.transient("Fixture busy")), .waitingForEligibleLimit])
    func oneMinuteLeadAllowsOneSendAndNoRetryAtExpiry(outcome: ExpiringResetResult) async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = await rig.store()
        store.setExpiringResetLeadTime(.one)
        store.setExpiringResetsEnabled(true)
        rig.transport.outcome = outcome
        rig.clock.advance(599)
        await store.expiringResets.advance(store)
        #expect(rig.transport.reads == 0)

        rig.clock.advance(1)
        await store.expiringResets.advance(store)
        let record = try #require(try await rig.records.first { $0.event.expiry == rig.expiry })
        #expect(record.lastAttempt == rig.expiry.addingTimeInterval(-60))
        #expect(record.nextWake(lead: .one) == rig.expiry)
        #expect(rig.transport.sent.count == 1)

        rig.clock.advance(59)
        await store.expiringResets.advance(store)
        #expect(rig.transport.reads == 1)
        rig.clock.advance(1)
        await store.expiringResets.advance(store)
        #expect(try await rig.records.first { $0.event.expiry == rig.expiry }?.outcome == .expired)
        rig.clock.advance(300)
        await store.expiringResets.advance(store)
        #expect(rig.transport.sent.count == 1)
    }

    @Test func twoInstancesReserveOnlyOneAttempt() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let first = await rig.store()
        let second = await rig.store()
        first.setExpiringResetsEnabled(true)
        rig.clock.advance(60)
        async let a: Void = first.expiringResets.advance(first)
        async let b: Void = second.expiringResets.advance(second)
        _ = await (a, b)
        #expect(rig.transport.sent.count == 1)
        #expect((1...2).contains(rig.transport.reads))
    }

    @Test(arguments: ["available", "expired", "absent"])
    func wakeInsideLeadAndPinnedExpiryRecordTheFailure(status: String) async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = await rig.store()
        let row = try #require(store.displayAccounts(for: .codex).first)
        store.setExpiringResetsEnabled(true)
        rig.transport.outcome = .unconfirmed(.transient("fixture reply timed out"))
        rig.clock.advance(500)
        store.systemDidWake()
        await store.expiringResets.advance(store)
        #expect(rig.transport.sent.count == 1)
        if status == "absent" { rig.transport.inventory.removeAll { $0.id == "a" } }
        else if let index = rig.transport.inventory.firstIndex(where: { $0.id == "a" }) {
            rig.transport.inventory[index].status = status
        }
        rig.clock.advance(160)
        store.systemDidWake()
        await store.expiringResets.advance(store)
        await rig.notifications.waitForPendingPosts()
        #expect(rig.transport.reads == 2)
        #expect(rig.transport.sent.count == 1)
        #expect(store.expiringResetRow(for: row)?.inventory.recent.first?.state == .expired)
        #expect(store.expiringResetRow(for: row)?.inventory.next?.date == rig.nextOpportunity)
        #expect(await rig.poster.posts.map(\.calloutText) == ["Couldn’t use an expiring reset"])
    }

    @Test func preflightTimeoutsCountAsFailedAttemptsAtExpiry() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = await rig.store()
        let row = try #require(store.displayAccounts(for: .codex).first)
        store.setExpiringResetsEnabled(true)
        rig.transport.preflightFailure = .retry(.transient("Fixture preflight timed out"))
        rig.clock.advance(500)
        await store.expiringResets.advance(store)
        #expect(store.expiringResetRow(for: row)?.inventory.entries.first?.state == .retrying)
        rig.clock.advance(160)
        await store.expiringResets.advance(store)
        #expect(store.expiringResetRow(for: row)?.inventory.recent.first?.state == .expired)
        #expect(store.expiringResetRow(for: row)?.inventory.next?.date == rig.nextOpportunity)
        #expect(rig.transport.reads == 1 && rig.transport.sent.isEmpty)
        await rig.notifications.waitForPendingPosts()
        #expect(await rig.poster.posts.map(\.calloutText) == ["Couldn’t use an expiring reset"])
    }

    @Test func relaunchAfterExpiryRecordsMissWithoutSendingOrAlerting() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let first = await rig.store()
        first.setExpiringResetsEnabled(true)
        await first.expiringResets.waitForSettingsEdit()
        await first.expiringResets.waitForReconciliation()
        rig.clock.advance(661)
        let second = await rig.store()
        second.systemDidWake()
        await second.expiringResets.advance(second)
        await rig.notifications.waitForPendingPosts()
        let row = try #require(second.displayAccounts(for: .codex).first)
        #expect(second.expiringResetRow(for: row)?.inventory.recent.first?.state == .expired)
        #expect(rig.transport.reads == 0)
        #expect(await rig.poster.posts.isEmpty)
    }

    @Test func freshReadRechecksLeadConsentAndEarlierGrants() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = await rig.store()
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

    @Test func settingsProjectionOmitsUnsupportedAccountsAndKeepsPausedCodex() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let homePath = try #require(CanonicalHomePath(trustedCanonical: rig.directory.path))
        let borrowed = ProviderAccount(borrowing: .init(path: homePath, source: .manual), providerID: .codex, label: "Attached")
        let store = await rig.store(extra: [borrowed, .builtIn(for: .claude)])
        #expect(!store.displayAccounts(for: .claude).isEmpty)
        #expect(store.expiringResetRows.map(\.id) == [rig.account.key, borrowed.key])
        store.setExpiringResetsEnabled(true)
        store.setSurfaceEnabled(false, for: .codexSubscription)
        #expect(store.expiringResetRows.map(\.pauseReason) == Array(repeating: "Turned off in Accounts", count: 2))
        #expect(store.expiringResetRows.allSatisfy { $0.inventory.next == nil })
        rig.clock.advance(360)
        await store.expiringResets.advance(store)
        #expect(rig.transport.reads == 0)
    }

    @Test(arguments: [BorrowedHomeSource.manual, .t3Instance(instanceID: "200", displayName: "200")])
    func attachedHomesCanUseExpiringResets(source: BorrowedHomeSource) async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let path = try #require(BorrowedHomePaths.existingDirectory(rig.directory))
        let attached = ProviderAccount(borrowing: .init(path: path, source: source), providerID: .codex, label: "200")
        let store = await rig.store(extra: [attached])
        store.snapshots[rig.account.key] = .pending(for: .codex)
        store.snapshots[attached.key] = rig.provider.snapshot
        if case .t3Instance(let id, let name) = source {
            store.t3CodexHomes = [.init(instanceID: id, displayName: name, path: path, binaryPath: nil,
                                        isEnabledInT3: false, hasSignInFile: true)]
        }

        #expect(store.expiringResetTargets().map(\.account.key) == [attached.key])
        let row = try #require(store.expiringResetRows.first { $0.id == attached.key })
        #expect(row.label == (source.isT3 ? "200 (T3 Code)" : "200 (Folder)"))
        #expect(row.inventory.entries.first?.expiry == rig.expiry)
        #expect(row.inventory.next == nil)
        rig.transport.beforeReply = { #expect(store.expiringResets.sendingAccount == attached.key) }
        store.setExpiringResetsEnabled(true)
        rig.clock.advance(60)
        await store.expiringResets.advance(store)
        #expect(rig.transport.sent.map(\.credit) == ["a"])
    }

    @Test func builtInAndT3ShadowHomeShareTheOwnersExpiryEvents() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let t3 = try rig.t3Home()
        let store = await rig.store(extra: [t3])
        store.snapshots[t3.key] = rig.provider.snapshot
        #expect(store.expiringResetTargets().map(\.owner) == [rig.owner, rig.owner])

        store.setExpiringResetsEnabled(true)
        rig.clock.advance(60)
        await store.expiringResets.advance(store)
        await store.expiringResets.advance(store)

        let records = try await rig.records
        let credit = try #require(records.first { $0.event.expiry == rig.expiry })
        #expect(records.map(\.event) == [.init(owner: rig.owner, expiry: rig.expiry), .init(owner: rig.owner, expiry: rig.later)])
        #expect(credit.outcome == .used)
        #expect(rig.transport.sent == [.init(credit: "a", key: credit.idempotencyKey)])
    }

    enum HomePriority: CaseIterable { case liveReading, knownExecutable, visibleRow }

    @Test(arguments: HomePriority.allCases)
    func automationPrefersTheBestHomeForAnOwner(priority: HomePriority) async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let t3 = try rig.t3Home()
        let store = await rig.store(extra: [t3])
        store.snapshots[t3.key] = rig.provider.snapshot
        switch priority {
        case .liveReading:
            store.snapshots[rig.account.key] = UsageSnapshot.stale(for: .codex, reason: .needsReauth("Fixture sign-out"))
                .withIdentity(.known(rig.owner))
            store.observedCLIVersions[rig.account.key] = "v0.172.0"
        case .knownExecutable:
            rig.transport.preflightFailures[rig.account.key] = .stopped(.installCodex)
            #expect(t3.borrowedHome?.preferredExecutable == "/fixture/T3 Code.app/Contents/Resources/codex")
            store.observedCLIVersions[t3.key] = "v0.143.0"
        case .visibleRow:
            store.displayMergeMaps[.codex] = [rig.account.key: t3.key]
        }
        store.setExpiringResetsEnabled(true)
        rig.clock.advance(60)
        await store.expiringResets.advance(store)
        #expect(rig.transport.attemptedHomes == [t3.key])
        #expect(rig.transport.sent.map(\.credit) == ["a"])
    }

    @Test(arguments: [ExpiringResetResult.retry(.transient("Fixture timeout")), .stopped(.installCodex)])
    func preflightFailureFallsBackToTheSibling(result: ExpiringResetResult) async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let t3 = try rig.t3Home()
        let store = await rig.store(extra: [t3])
        store.snapshots[t3.key] = rig.provider.snapshot
        rig.transport.preflightFailures[rig.account.key] = result
        store.setExpiringResetsEnabled(true)
        rig.clock.advance(60)
        await store.expiringResets.advance(store)
        #expect(rig.transport.attemptedHomes == [rig.account.key, t3.key])
        #expect(rig.transport.sent.map(\.credit) == ["a"])
        #expect(try await rig.records.first?.outcome == .used)
    }

    @Test func definitiveHomeFailureReusesThePinnedCreditAndKeyOnTheSibling() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let t3 = try rig.t3Home()
        let store = await rig.store(extra: [t3])
        store.snapshots[t3.key] = rig.provider.snapshot
        rig.transport.outcomes[rig.account.key] = .stopped(.signIn)
        rig.transport.beforeReply = {
            rig.transport.beforeSelection = { #expect(store.expiringResets.sendingOwner == rig.owner) }
        }
        store.setExpiringResetsEnabled(true)
        rig.clock.advance(60)
        await store.expiringResets.advance(store)
        let record = try #require(try await rig.records.first)
        let send = Transport.Send(credit: "a", key: record.idempotencyKey)
        #expect(rig.transport.attemptedHomes == [rig.account.key, t3.key])
        #expect(rig.transport.sent == [send, send])
        #expect(record.outcome == .used)
    }

    @Test func anUnconfirmedSendDoesNotImmediatelyFallBackToASibling() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let t3 = try rig.t3Home()
        let store = await rig.store(extra: [t3])
        store.snapshots[t3.key] = rig.provider.snapshot
        rig.transport.outcomes[rig.account.key] = .unconfirmed(.transient("Fixture lost reply"))
        store.setExpiringResetsEnabled(true)
        rig.clock.advance(60)
        await store.expiringResets.advance(store)
        #expect(rig.transport.attemptedHomes == [rig.account.key])
        #expect(rig.transport.sent.count == 1)
        #expect(try await rig.records.first?.lastSendReply == .unconfirmed)
    }

    @Test(arguments: [false, true])
    func aHomeFailureStopsTheEventOnlyWhenAllHomesFailTerminally(siblingCanRetry: Bool) async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let t3 = try rig.t3Home()
        let store = await rig.store(extra: [t3])
        store.snapshots[t3.key] = rig.provider.snapshot
        rig.transport.preflightFailures = [rig.account.key: .stopped(.installCodex),
            t3.key: siblingCanRetry ? .retry(.transient("Fixture timeout")) : .stopped(.signIn)]
        store.setExpiringResetsEnabled(true)
        rig.clock.advance(60)
        await store.expiringResets.advance(store)
        let record = try #require(try await rig.records.first)
        #expect(rig.transport.attemptedHomes == [rig.account.key, t3.key])
        #expect(record.isPending == siblingCanRetry)
        if siblingCanRetry {
            #expect(record.preflightRetryAt == rig.clock.now.addingTimeInterval(60))
        } else {
            #expect(record.outcome == .stopped)
        }
    }

    @Test func settingsProjectionIsEmptyWithoutACodexAccount() {
        let fixture = DemoFixture.multiFixture(for: .copilotNoReading)
        let store = UsageStore(
            providers: fixture.providers, preferences: Preferences(defaults: DemoMemoryDefaults()),
            accounts: fixture.accounts, accountStorage: DemoAccountStorage()
        )
        #expect(!store.displayAccounts(for: .claude).isEmpty)
        #expect(!store.displayAccounts(for: .copilot).isEmpty)
        #expect(store.expiringResetRows.isEmpty)
    }

    @Test func corruptJournalFailsClosed() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        try Data("not a journal".utf8).write(to: rig.journal)
        let store = await rig.store()
        store.setExpiringResetsEnabled(true)
        rig.clock.advance(360)
        await store.expiringResets.advance(store)
        #expect(store.expiringResets.journalUnavailable)
        #expect(rig.transport.reads == 0)
    }

    @Test(arguments: [true, false])
    func lostReplyIsConfirmedFromRedeemedStatusOrMissingCreditAndLowerCount(explicit: Bool) async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let first = await rig.store()
        first.setExpiringResetsEnabled(true)
        rig.clock.advance(60)
        rig.transport.outcome = .unconfirmed(.transient("Fixture lost reply"))
        await first.expiringResets.advance(first)
        if explicit {
            rig.transport.inventory[2].status = "redeemed"
        } else {
            rig.transport.inventory.removeAll { $0.id == "a" }
        }
        let restarted = await rig.store()
        rig.transport.preflightFailure = .retry(.transient("Fixture preflight timed out"))
        rig.clock.advance(60)
        await restarted.expiringResets.advance(restarted)
        #expect(try await rig.records.first { $0.event.expiry == rig.expiry }?.lastSendReply == .unconfirmed)
        rig.transport.preflightFailure = nil
        rig.clock.advance(60)
        await restarted.expiringResets.advance(restarted)
        await rig.notifications.waitForPendingPosts()
        #expect(rig.transport.sent.map(\.credit) == ["a"])
        #expect(rig.provider.invalidationCount == 1)
        #expect(try await rig.records.first { $0.event.expiry == rig.expiry }?.outcome == .used)
        #expect(await rig.poster.posts.map(\.calloutText) == ["Used a reset before it expired"])
    }

    @Test(arguments: [true, false], [true, false])
    func externalRedemptionAfterDefinitiveReplyClosesQuietly(explicit: Bool, noEligibleLimit: Bool) async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let first = await rig.store()
        first.setExpiringResetsEnabled(true)
        rig.clock.advance(60)
        rig.transport.outcome = noEligibleLimit ? .waitingForEligibleLimit : .retry(.transient("Fixture app-server is busy"))
        await first.expiringResets.advance(first)

        let restarted = await rig.store()
        rig.transport.preflightFailure = .retry(.transient("Fixture preflight timed out"))
        rig.clock.advance(noEligibleLimit ? 300 : 60)
        await restarted.expiringResets.advance(restarted)
        #expect(try await rig.records.first { $0.event.expiry == rig.expiry }?.lastSendReply == .definitive)

        rig.transport.preflightFailure = nil
        if explicit { rig.transport.inventory[2].status = "redeemed" }
        else { rig.transport.inventory.removeAll { $0.id == "a" } }
        // An explicitly redeemed credit also closes quietly on the final read at expiry.
        rig.clock.advance(explicit ? rig.expiry.timeIntervalSince(rig.clock.now) : 60)
        await restarted.expiringResets.advance(restarted)
        await rig.notifications.waitForPendingPosts()
        #expect(try await rig.records.first { $0.event.expiry == rig.expiry }?.outcome == .gone)
        #expect(rig.transport.sent.map(\.credit) == ["a"])
        #expect(rig.provider.invalidationCount == 0)
        #expect(await rig.poster.posts.isEmpty)
    }

    @Test func vanishedCreditClosesSilentlyAndUnblocksLaterCreditBeforeFirstExpires() async throws {
        let rig = try Rig(laterBy: 30)
        defer { rig.cleanUp() }
        let store = await rig.store()
        store.setExpiringResetsEnabled(true)
        rig.transport.outcome = .unconfirmed(.transient("Fixture lost reply"))
        rig.clock.advance(60)
        await store.expiringResets.advance(store)
        rig.transport.inventory[2] = .init(id: "replacement-unknown-expiry", expiry: nil)
        rig.transport.outcome = .used
        rig.clock.advance(30)
        await store.expiringResets.advance(store)
        #expect(rig.transport.sent.map(\.credit) == ["a", "later"])
        rig.clock.advance(30)
        await store.expiringResets.advance(store)
        await rig.notifications.waitForPendingPosts()
        #expect(try await rig.records.first { $0.event.expiry == rig.expiry }?.outcome == .gone)
        #expect(await rig.poster.posts.map(\.calloutText) == ["Used a reset before it expired"])
    }

    @Test func manualRedemptionBeforeFirstAttemptLeavesNoAttemptOrFailureAlert() async throws {
        let rig = try Rig(laterBy: 5)
        defer { rig.cleanUp() }
        let store = await rig.store()
        store.setExpiringResetsEnabled(true)
        rig.transport.inventory.removeAll { $0.expiry == rig.expiry }
        rig.clock.advance(65)
        await store.expiringResets.advance(store)
        await store.expiringResets.advance(store)
        let gone = try #require(try await rig.records.first { $0.event.expiry == rig.expiry })
        #expect(gone.outcome == .gone && gone.lastAttempt == nil)
        #expect(rig.transport.sent.map(\.credit) == ["later"])
        await rig.notifications.waitForPendingPosts()
        #expect(await rig.poster.posts.map(\.calloutText) == ["Used a reset before it expired"])
    }

    @Test(arguments: [ExpiringResetStop.signIn, .subscriptionRequired, .updateCodex, .identityChanged, .installCodex, .noCredit])
    func terminalResultStopsThatExpiryAndPostsOnce(reason: ExpiringResetStop) async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = await rig.store()
        store.setExpiringResetsEnabled(true)
        if reason == .noCredit { rig.transport.outcome = .stopped(reason) }
        else { rig.transport.preflightFailure = .stopped(reason) }
        rig.clock.advance(60)
        await store.expiringResets.advance(store)
        rig.clock.advance(120)
        await store.expiringResets.advance(store)
        let row = try #require(store.displayAccounts(for: .codex).first)
        let inventory = try #require(store.expiringResetRow(for: row)?.inventory)
        #expect(inventory.recent.first?.state == .failed)
        #expect(inventory.recent.first?.status == reason.message)
        #expect(inventory.recent.first?.expiry == rig.expiry)
        #expect(inventory.entries.filter { $0.expiry == rig.expiry }.allSatisfy { $0.state == nil && $0.status == nil })
        #expect(inventory.entries.first { $0.expiry == rig.later }?.state == .scheduled)
        #expect(inventory.next?.date == rig.nextOpportunity)
        #expect(rig.transport.reads == 1)
        await rig.notifications.waitForPendingPosts()
        #expect(await rig.poster.posts.count == 1)
    }

    @Test(arguments: ["detach", "reset", "generation", "login", "setup", "lead", "write declined"])
    func finalAuthorizationRejectsChangesAndLeavesNoAttempt(change: String) async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = await rig.store()
        store.setExpiringResetsEnabled(true)
        rig.transport.beforeSelection = {
            switch change {
            case "detach": store.detachAccount(rig.account.key)
            case "reset": store.invalidateUsageForAccountReset(rig.account.key)
            case "generation": store.invalidateUsageForHandoffBoundary(rig.account.key)
            case "login":
                let replacement = AccountIdentity.codex(accountID: "different-fixture-login")!
                store.snapshots[rig.account.key] = rig.provider.snapshot.withIdentity(.known(replacement))
            case "setup":
                let coordinator = SetupSessionCoordinator(
                    prepare: { _, _, _ in .failure(.stagingFailed) }, open: { _ in .failure(.terminalRejected) },
                    accountExists: { _ in true }, requestRefresh: { _ in }
                )
                store.attachSetupCoordinator(coordinator)
                coordinator.begin(for: rig.account)
                #expect(coordinator.state(for: rig.account.key).holdsDisplayMerge)
            case "lead":
                store.setExpiringResetLeadTime(.five)
                await store.expiringResets.waitForSettingsEdit()
            default: rig.transport.writeResult = .resolved(.declined)
            }
        }
        rig.clock.advance(60)
        await store.expiringResets.advance(store)
        #expect(rig.transport.sent.isEmpty)
        let untouched = try #require(try await rig.records.first { $0.event.expiry == rig.expiry })
        #expect(untouched.outcome == .scheduled && untouched.lastAttempt == nil && !untouched.isPinned)
        await rig.notifications.waitForPendingPosts()
        #expect(await rig.poster.posts.isEmpty)
    }

    @Test(arguments: [true, false])
    func automaticResetRefreshesBothMergedHomes(hiddenSends: Bool) async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let extra = try rig.t3Home()
        let visible = CountingProvider(snapshot: rig.provider.snapshot, accountID: extra.id)
        let store = await rig.store(extra: [extra], providers: [rig.provider, visible])
        store.snapshots[extra.key] = rig.provider.snapshot
        store.observedCLIVersions[hiddenSends ? rig.account.key : extra.key] = "v0.172.0"
        store.displayMergeMaps[.codex] = [rig.account.key: extra.key]
        #expect(store.expiringResetRows.map(\.id) == [extra.key])
        store.setExpiringResetsEnabled(true)
        rig.clock.advance(60)
        await store.expiringResets.advance(store)
        #expect(rig.transport.attemptedHomes == [hiddenSends ? rig.account.key : extra.key])
        #expect(rig.provider.invalidationCount == 1)
        #expect(visible.invalidationCount == 1)
        await store.waitForAccountProbesToFinish()
        #expect(visible.fetchCount == 1)
        #expect(rig.provider.fetchCount == 1)
    }

    @Test func manualResetRefreshesTheMergedCLIAndClearsItsRedeemedCredit() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let t3 = try rig.t3Home()
        let afterReset = UsageSnapshot(providerID: .codex, windows: [], planLabel: "Pro", bankedResets: 0,
                                       capturedAt: rig.clock.now.addingTimeInterval(1), freshness: .live)
            .withIdentity(.known(rig.owner))
        let cliProvider = CountingProvider(snapshot: afterReset)
        let t3Provider = CountingProvider(snapshot: afterReset, accountID: t3.id)
        let store = await rig.store(extra: [t3], providers: [cliProvider, t3Provider],
                                    consumeManualReset: { _, _ in .success(.reset) })
        store.snapshots[t3.key] = rig.provider.snapshot
        store.displayMergeMaps[.codex] = [rig.account.key: t3.key]
        #expect(store.expiringResetDates(for: rig.account.key, after: rig.clock.now).contains(rig.expiry))
        guard case .available(let offer) = store.manualResetStatus(for: t3.key) else {
            Issue.record("Missing reset offer on the merged row")
            return
        }

        let refresh = await store.useManualReset(offer, refreshBudget: .seconds(5))
        await refresh?.value
        await store.waitForAccountProbesToFinish()

        #expect(cliProvider.invalidationCount == 1 && t3Provider.invalidationCount == 1)
        #expect(cliProvider.fetchCount == 1 && t3Provider.fetchCount == 1)
        #expect(store.expiringResetDates(for: rig.account.key, after: rig.clock.now).isEmpty)
    }

    @Test func journalWriteFailureDoesNotEnableLaterOrScheduleAnOffTimer() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let persistence = InMemoryUsageHistoryPersistence()
        let timer = TimerFixture()
        persistence.failsWrites = true
        let store = await rig.store(persistence: persistence, sleep: timer.sleep)
        store.setExpiringResetsEnabled(true)
        await store.expiringResets.waitForSettingsEdit()
        #expect(!store.expiringResets.settings.isEnabled && store.expiringResets.journalUnavailable)
        #expect(await timer.total == 0)
        persistence.failsWrites = false
        rig.clock.advance(60)
        store.systemClockDidChange()
        await store.expiringResets.waitForReconciliation()
        #expect(!store.expiringResets.settings.isEnabled)
        #expect(await timer.total == 0)
        #expect(rig.transport.sent.isEmpty)
        store.setExpiringResetsEnabled(true)
        await store.expiringResets.waitForSettingsEdit()
        #expect(store.expiringResets.settings.isEnabled)
    }

    @Test func liveTimerRearmsOnClockChangeAndWakeAndCancelsWhenOffOrReleased() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let timer = TimerFixture()
        var store: UsageStore? = await rig.store(sleep: timer.sleep)
        store?.setExpiringResetsEnabled(true)
        #expect(await until { await timer.current == 60 })
        rig.clock.advance(15)
        store?.systemClockDidChange()
        #expect(await until { await timer.current == 45 })
        rig.clock.advance(10)
        await timer.wake()
        #expect(await until { await timer.current == 35 })
        #expect(rig.transport.sent.isEmpty)
        rig.clock.advance(35)
        store?.systemDidWake()
        #expect(await until { await timer.current == 0 })
        await timer.wake()
        #expect(await until { rig.transport.sent.count == 1 })
        #expect(await until { await timer.current == 60 })
        store?.setExpiringResetsEnabled(false)
        #expect(await until { await timer.current == nil })
        #expect(await until { store?.expiringResets.journalUnavailable == false })
        store?.setExpiringResetsEnabled(true)
        #expect(await until { await timer.current == 60 })
        weak let automation = store?.expiringResets
        store = nil
        #expect(await until { automation == nil })
        #expect(await until { await timer.current == nil })
    }

    @Test func enabledJournalFailureBacksOffForAMinute() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let persistence = InMemoryUsageHistoryPersistence()
        let timer = TimerFixture()
        let store = await rig.store(persistence: persistence, sleep: timer.sleep)
        store.setExpiringResetsEnabled(true)
        #expect(await until { await timer.current == 60 })
        persistence.failsWrites = true
        rig.clock.advance(60)
        await timer.wake()
        #expect(await until { store.expiringResets.journalUnavailable })
        #expect(await until { await timer.current == 60 })
        #expect(rig.transport.sent.isEmpty)
        let previousTimer = await timer.total
        rig.clock.jumpWall(-3_600)
        store.systemClockDidChange()
        #expect(await until { await timer.isArmed(after: previousTimer, for: 60) })
        persistence.failsWrites = false
        rig.clock.advanceMonotonic(60)
        await timer.wake()
        #expect(await until { !store.expiringResets.journalUnavailable })
        rig.clock.jumpWall(3_600)
        store.systemClockDidChange()
        #expect(await until { await timer.current == 0 })
        await timer.wake()
        #expect(await until { rig.transport.sent.count == 1 })
        store.setExpiringResetsEnabled(false)
        await store.expiringResets.waitForReconciliation()
    }

    @Test func failedOffWriteBlocksAnInFlightSecondInstanceAndSurvivesRelaunch() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let persistence = InMemoryUsageHistoryPersistence()
        let timer = TimerFixture()
        let first = await rig.store(persistence: persistence, sleep: timer.sleep)
        first.setExpiringResetsEnabled(true)
        await first.expiringResets.waitForSettingsEdit()
        await first.expiringResets.waitForReconciliation()
        #expect(await until { await timer.current == 60 })
        let previousTimer = await timer.total
        let second = await rig.store(persistence: persistence)
        #expect(second.expiringResets.settings.isEnabled)
        rig.clock.advance(60)
        persistence.failsWrites = true
        rig.transport.beforeSelection = {
            first.setExpiringResetsEnabled(false)
            await first.expiringResets.waitForReconciliation()
            // The second instance can now write the still-enabled journal. Its send must
            // be blocked by the marker published during the outstanding inventory read.
            persistence.failsWrites = false
        }
        await second.expiringResets.advance(second)
        persistence.failsWrites = true
        #expect(rig.transport.reads == 1 && rig.transport.sent.isEmpty)
        #expect(!first.expiringResets.settings.isEnabled && first.expiringResets.journalUnavailable)
        #expect(await until { await timer.isArmed(after: previousTimer, for: 60) })
        let ledger = ExpiringResetLedger(file: rig.journal, persistence: persistence)
        #expect(try await ledger.pendingDisableToken() != nil)
        #expect(try await ledger.transaction { $0.settings.isEnabled }.1)

        let relaunched = await rig.store(persistence: persistence)
        #expect(!relaunched.expiringResets.settings.isEnabled && relaunched.expiringResets.journalUnavailable)
        persistence.failsWrites = false
        rig.clock.advanceMonotonic(60)
        await timer.wake()
        #expect(await until { !first.expiringResets.journalUnavailable })
        #expect(try await ledger.pendingDisableToken() == nil)
        #expect(try await ledger.transaction { $0.settings.isEnabled }.1 == false)
        await relaunched.expiringResets.advance(relaunched)
        #expect(!relaunched.expiringResets.settings.isEnabled)
        #expect(rig.transport.sent.isEmpty)
    }

    @Test func clearingAnOlderDisableMarkerKeepsANewerRevocation() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let ledger = ExpiringResetLedger(file: rig.journal)
        try ledger.disableMarker.request()
        let earlier = try #require(try await ledger.pendingDisableToken())
        try ledger.disableMarker.request()
        let latest = try #require(try await ledger.pendingDisableToken())
        try ledger.disableMarker.clear(earlier)
        #expect(earlier != latest)
        #expect(try await ledger.pendingDisableToken() == latest)
    }

    @Test(arguments: [true, false])
    func terminalResultSurvivesConsentOrLeadChangesDuringTheReply(turnOff: Bool) async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = await rig.store()
        store.setExpiringResetsEnabled(true)
        if turnOff {
            rig.transport.outcome = .stopped(.noCredit)
        } else {
            rig.transport.inventory.removeAll { $0.expiry == rig.expiry }
        }
        rig.transport.beforeReply = {
            if turnOff { store.setExpiringResetsEnabled(false) }
            else {
                store.setExpiringResetLeadTime(.five)
                await store.expiringResets.waitForSettingsEdit()
            }
        }
        rig.clock.advance(60)
        await store.expiringResets.advance(store)
        await store.expiringResets.waitForReconciliation()
        let record = try #require(try await rig.records.first { $0.event.expiry == rig.expiry })
        #expect(record.outcome == (turnOff ? .stopped : .gone))
        #expect(record.stop == (turnOff ? .noCredit : nil))
        #expect(rig.transport.sent.count == (turnOff ? 1 : 0))
    }

    @Test func aLateConfirmedSuccessReplacesExpiryAndJournalIsPrivateAndPruned() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let journal = ExpiringResetLedger(file: rig.journal)
        let event = ExpiringResetEvent(owner: rig.owner, expiry: rig.expiry)
        let ancient = ExpiringResetEvent(owner: rig.owner, expiry: rig.expiry.addingTimeInterval(-40 * 24 * 3600))
        let (state, _, _) = try await journal.transaction { state in
            state.observe([event, ancient])
            state.records[0].reserve(creditID: "fixture", count: 1, now: event.expiry.addingTimeInterval(-1))
            _ = state.finish(ancient, outcome: .used, now: ancient.expiry)
        }
        #expect(state.records[0].canReportExpiryAt > event.expiry.addingTimeInterval(30))
        let (updated, used, _) = try await journal.transaction { state in
            _ = state.finish(event, outcome: .expired, now: event.expiry)
            let used = state.finish(event, outcome: .used, now: event.expiry.addingTimeInterval(45))
            state.prune(now: event.expiry)
            return used
        }
        #expect(used?.outcome == .used)
        #expect(updated.records.map(\.event) == [event])
        let attributes = try FileManager.default.attributesOfItem(atPath: rig.journal.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
    }

    private func until(_ check: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        repeat {
            if await check() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        } while ContinuousClock.now < deadline
        return false
    }

    private actor TimerFixture {
        var total = 0
        private var pending: (id: UUID, seconds: TimeInterval, continuation: AsyncStream<Void>.Continuation)?
        var current: TimeInterval? { pending?.seconds }

        func isArmed(after generation: Int, for seconds: TimeInterval) -> Bool {
            total > generation && current == seconds
        }

        func sleep(_ seconds: TimeInterval) async throws {
            try Task.checkCancellation()
            let id = UUID()
            let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
            total += 1
            pending = (id, seconds, continuation)
            await withTaskCancellationHandler {
                var iterator = stream.makeAsyncIterator()
                _ = await iterator.next()
            } onCancel: { continuation.finish() }
            if pending?.id == id { pending = nil }
            try Task.checkCancellation()
        }

        func wake() { pending?.continuation.finish() }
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

        let later: Date
        var journal: URL { directory.appendingPathComponent("journal.json") }
        var nextOpportunity: Date { later.addingTimeInterval(-600) }
        var records: [ExpiringResetRecord] {
            get async throws { try await ExpiringResetLedger(file: journal).transaction { $0.records }.1 }
        }

        init(laterBy: TimeInterval = 3600) throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            expiry = clock.now.addingTimeInterval(660)
            later = expiry.addingTimeInterval(laterBy)
            transport = Transport(inventory: [
                .init(id: "later", expiry: later),
                .init(id: "b", expiry: expiry), .init(id: "a", expiry: expiry),
            ])
            provider = CountingProvider(snapshot: .init(
                providerID: .codex, windows: [], planLabel: "Pro", bankedResets: 4,
                bankedCreditDetails: .init(credits: [
                    .init(expiresAt: nil, grantedAt: nil),
                    .init(expiresAt: later, grantedAt: nil),
                    .init(expiresAt: expiry, grantedAt: nil), .init(expiresAt: expiry, grantedAt: nil),
                ], observedAt: clock.now), capturedAt: clock.now, freshness: .live
            ).withIdentity(.known(owner)))
            notifications = NotificationCoordinator(poster: poster)
        }

        func store(
            extra: [ProviderAccount] = [], providers: [CountingProvider]? = nil,
            persistence: (any UsageHistoryPersisting)? = nil, sleep: ExpiringResetAutomation.Sleep? = nil,
            consumeManualReset: UsageStore.ManualResetConsumer? = nil
        ) async -> UsageStore {
            let automation = ExpiringResetAutomation(
                journal: ExpiringResetLedger(file: journal, persistence: persistence), sleep: sleep,
                monotonicNow: { [clock] in clock.monotonic }, attempt: transport.attempt
            )
            let fixtureProviders: [any UsageProvider] = providers ?? ([provider] + extra.map { account in
                DemoUsageProvider(id: account.providerID, displayName: account.providerID.displayName,
                                  snapshot: .pending(for: account.providerID), accountID: account.id)
            })
            let store = UsageStore(
                providers: fixtureProviders, preferences: Preferences(defaults: DemoMemoryDefaults()),
                accounts: [account] + extra, accountStorage: DemoAccountStorage(),
                notificationCoordinator: notifications, expiringResets: automation,
                consumeManualReset: consumeManualReset, now: { [clock] in clock.now }
            )
            store.snapshots[account.key] = provider.snapshot
            automation.reconcile(store)
            await automation.waitForReconciliation()
            return store
        }

        func cleanUp() { try? FileManager.default.removeItem(at: directory) }

        func t3Home() throws -> ProviderAccount {
            let shadow = directory.appendingPathComponent(".codex-t3/pro200")
            try FileManager.default.createDirectory(at: shadow, withIntermediateDirectories: true)
            let path = try #require(BorrowedHomePaths.existingDirectory(shadow))
            let home = BorrowedHome(path: path, source: .t3Instance(instanceID: "200", displayName: "200"),
                                    preferredExecutable: "/fixture/T3 Code.app/Contents/Resources/codex")
            return ProviderAccount(borrowing: home, providerID: .codex, label: "200")
        }
    }

    private final class Clock: Sendable {
        private let time = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
        private let uptime = Mutex(ContinuousClock.now)
        var now: Date { time.withLock { $0 } }
        var monotonic: ContinuousClock.Instant { uptime.withLock { $0 } }
        func advance(_ seconds: TimeInterval) {
            jumpWall(seconds)
            advanceMonotonic(seconds)
        }
        func jumpWall(_ seconds: TimeInterval) { time.withLock { $0.addTimeInterval(seconds) } }
        func advanceMonotonic(_ seconds: TimeInterval) { uptime.withLock { $0 = $0.advanced(by: .seconds(seconds)) } }
    }

    private final class CountingProvider: UsageProvider, CodexResetDetailsRefreshing, Sendable {
        let id = ProviderID.codex
        let displayName = "Codex"
        let snapshot: UsageSnapshot
        let accountID: AccountID
        private let fetches = Mutex(0)
        private let invalidations = Mutex(0)
        var invalidationCount: Int { invalidations.withLock { $0 } }
        var fetchCount: Int { fetches.withLock { $0 } }

        init(snapshot: UsageSnapshot, accountID: AccountID = .primary) {
            self.snapshot = snapshot
            self.accountID = accountID
        }

        func invalidateResetCreditDetails() async { invalidations.withLock { $0 += 1 } }
        func setResetCreditLead(_ lead: ExpiringResetLeadTime?) async {}

        func fetchSnapshot() async -> UsageSnapshot {
            fetches.withLock { $0 += 1 }
            return snapshot
        }
    }

    @MainActor private final class Transport {
        struct Send: Equatable { let credit: String; let key: UUID }
        var inventory: [CodexResetCredit]
        var outcome: ExpiringResetResult = .used
        var beforeSelection: (() async -> Void)?
        var beforeReply: (() async -> Void)?
        var preflightFailure: ExpiringResetResult?
        var preflightFailures: [AccountKey: ExpiringResetResult] = [:]
        var outcomes: [AccountKey: ExpiringResetResult] = [:]
        var inventoryReply: Data?
        var writeResult = CodexResetDecision.sent
        nonisolated private let submissions = Mutex<[Send]>([])
        var sent: [Send] { submissions.withLock { $0 } }
        var attemptedHomes: [AccountKey] = []
        var reads: Int { attemptedHomes.count }

        init(inventory: [CodexResetCredit]) { self.inventory = inventory }

        func attempt(_ operation: CodexResetOperation, account: ProviderAccount) async -> ExpiringResetResult {
            attemptedHomes.append(account.key)
            let hook = beforeSelection
            beforeSelection = nil
            await hook?()
            if let failure = preflightFailures[account.key] ?? preflightFailure { return failure }
            let details: CodexResetInventory
            if let inventoryReply {
                let account = Data(#"{"result":{"account":{"type":"chatgpt"},"requiresOpenaiAuth":true,"workspaceRouting":{"chatgptAccountId":"fixture-expiring-reset-owner"}}}"#.utf8)
                let transcript = CodexAppServerTranscript(replies: [
                    .initialize: Data(#"{"result":{"userAgent":"pacemark/0.172.0"}}"#.utf8),
                    .accountBefore: account, .rateLimits: inventoryReply, .accountAfter: account,
                ])
                switch operation.inventory(from: transcript) {
                case .success(let inventory): details = inventory
                case .failure(let result): return result
                }
            } else {
                details = .init(count: inventory.filter { $0.status == "available" }.count, rows: inventory)
            }
            let result = writeResult
            let decision = await operation.authorize(details) { credit, key in
                if result == .sent { self.submissions.withLock { $0.append(.init(credit: credit, key: key)) } }
                return result
            }
            let reply = beforeReply
            beforeReply = nil
            await reply?()
            switch decision {
            case .sent: return outcomes[account.key] ?? outcome
            case .resolved(let result): return result
            case .reserved: Issue.record("Uncommitted reservation"); return .stopped(.unexpectedReply)
            }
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
