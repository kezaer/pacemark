import Foundation
import Synchronization
import Testing
@testable import PacemarkCore

@MainActor
struct ExpiringResetTests {
    @Test func confirmedManualResetUsesEarliestCreditWithAutomationOffAndRefreshes() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        rig.transport.reportedCount = 4
        let store = await rig.store()
        let offer = try #require(store.manualResetStatus(for: rig.account.key)?.offer)
        #expect(offer.confirmationText == "Refills eligible limits. 3 of 4 resets left after this.")
        #expect(!store.expiringResets.settings.isEnabled)
        #expect(rig.transport.reads == 0)

        #expect(await store.useBankedReset(offer) == nil)
        await rig.notifications.waitForPendingPosts()
        #expect(rig.transport.sent.map(\.credit) == ["a"])
        #expect(store.manualResetStatus(for: rig.account.key) == .unavailable("Waiting for updated usage."))
        let alert = try #require(await rig.poster.posts.first)
        #expect(alert.calloutText == "Used a reset")
        #expect(alert.target?.account == rig.account.key)
        await store.waitForAccountProbesToFinish()
        #expect(rig.provider.fetchCount > 0)
    }

    @Test(arguments: [false, true], [false, true])
    func balanceWithoutDatesUsesCodexSelectionAndKeepsOneKeyUntilAConfirmedReply(
        undatedRows: Bool, afterGrace: Bool
    ) async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = await rig.store()
        let key = rig.account.key
        store.snapshots[key] = rig.balance(count: 2)
        let offer = try #require(store.manualResetStatus(for: key)?.offer)
        #expect(offer.expiry == nil)
        let details = undatedRows ? #"[{"id":"a","status":"available","expiresAt":null},{"id":"b","status":"available","expiresAt":null}]"# : "null"
        rig.transport.inventoryReply = Data(#"{"result":{"rateLimits":{},"rateLimitResetCredits":{"availableCount":2,"credits":\#(details)}}}"#.utf8)
        rig.transport.outcome = .unconfirmed(.transient("Reply interrupted."))
        #expect(await store.useBankedReset(offer) != nil)
        let pinned = try #require(try await rig.records.last)
        #expect(pinned.outcome == .retrying && pinned.isPinned && pinned.sendGraceDeadline != nil)

        rig.clock.advance(afterGrace ? CodexExpiringResetTransport.expiryGrace + 1 : 1)
        store.snapshots[key] = rig.balance(count: 1)
        rig.transport.inventoryReply = Data(#"{"result":{"rateLimits":{},"rateLimitResetCredits":{"availableCount":1}}}"#.utf8)
        #expect(await store.useBankedReset(offer) != nil)
        #expect(rig.transport.sent.count == 1)
        let refreshedOffer = try #require(store.manualResetStatus(for: key)?.offer)
        rig.transport.outcome = .retry(.transient("Codex app-server is busy"))
        #expect(await store.useBankedReset(refreshedOffer) != nil)
        await rig.notifications.waitForPendingPosts()
        #expect(await rig.poster.posts.isEmpty)
        #expect(rig.transport.sent.map(\.key) == [pinned.idempotencyKey, pinned.idempotencyKey])
        #expect(try await rig.records.last?.lastSendReply == .unconfirmed)

        rig.transport.outcome = .waitingForEligibleLimit
        #expect(await store.useBankedReset(refreshedOffer) == nil)
        #expect(store.manualResetFeedback(for: key) == .noEligibleLimit)
        #expect(store.manualResetFeedback(for: key)?.message == "No limit to refill right now")
        let stopped = try #require(try await rig.records.last)
        #expect(stopped.outcome == .stopped && stopped.stop == .noEligibleLimit)
        #expect(stopped.idempotencyKey == pinned.idempotencyKey)

        rig.transport.outcome = .used
        #expect(await store.useBankedReset(refreshedOffer) == nil)
        await rig.notifications.waitForPendingPosts()
        #expect(await rig.poster.posts.count == 1)
        #expect(rig.transport.sent.count == 4)
        #expect(rig.transport.sent.allSatisfy { $0.credit == nil })
        #expect(rig.transport.sent.last?.key != pinned.idempotencyKey)
    }

    @Test func aChangedBalanceDropsOldExpiryDetailsAfterManualRedemption() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = await rig.store()
        let key = rig.account.key
        rig.transport.reportedCount = 4
        let offer = try #require(store.manualResetStatus(for: key)?.offer)
        #expect(offer.expiry == rig.expiry)
        #expect(await store.useBankedReset(offer) == nil)
        await store.waitForAccountProbesToFinish()
        #expect(store.manualResetStatus(for: key) == .unavailable("Waiting for updated usage."))

        rig.clock.advance(1)
        rig.provider.snapshot = rig.balance(count: 3)
        store.refreshDisplayedAccountNow(key)
        await store.waitForAccountProbesToFinish()
        let next = try #require(store.manualResetStatus(for: key)?.offer)
        #expect(next.count == 3 && next.expiry == nil)
    }

    @Test func manualConfirmationWorksWhileAutomaticConsentIsRevoked() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        rig.transport.reportedCount = 4
        let store = await rig.store()
        let offer = try #require(store.manualResetStatus(for: rig.account.key)?.offer)
        try ExpiringResetLedger(file: rig.journal).disableMarker.request()
        #expect(!store.expiringResets.settings.isEnabled)
        #expect(await store.useBankedReset(offer) == nil)
        #expect(rig.transport.sent.map(\.credit) == ["a"])
    }

    @Test(arguments: [false, true])
    func inFlightManualResetGuardsBothThisStoreAndAnotherInstance(countOnly: Bool) async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        rig.transport.reportedCount = 4
        let store = await rig.store()
        let other = await rig.store()
        if countOnly {
            let reading = rig.balance(count: 4)
            store.snapshots[rig.account.key] = reading
            other.snapshots[rig.account.key] = reading
            rig.transport.inventory.removeAll()
        }
        let offer = try #require(store.manualResetStatus(for: rig.account.key)?.offer)
        let otherOffer = try #require(other.manualResetStatus(for: rig.account.key)?.offer)
        let (ready, signal) = AsyncStream<Void>.makeStream()
        let (release, finish) = AsyncStream<Void>.makeStream()
        rig.transport.afterSend = {
            signal.yield(())
            signal.finish()
            for await _ in release {}
        }
        let using = Task {
            defer { signal.finish() }
            return await store.useBankedReset(offer)
        }
        for await _ in ready { break }
        #expect(store.manualResetStatus(for: rig.account.key) == .using)
        #expect(await store.useBankedReset(offer) == nil)
        #expect(await other.useBankedReset(otherOffer) != nil)
        #expect(rig.transport.sent.count == 1)
        finish.finish()
        #expect(await using.value == nil)
        #expect(rig.transport.sent.count == 1)
        #expect(rig.transport.sent.first?.credit == (countOnly ? nil : "a"))
    }

    @Test(arguments: [ExpiringResetResult.waitingForEligibleLimit, .stopped(.noEligibleLimit)])
    func manualEligibilityNoticeDoesNotPoisonTheAutomaticAttempt(outcome: ExpiringResetResult) async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        rig.transport.reportedCount = 4
        let store = await rig.store()
        let offer = try #require(store.manualResetStatus(for: rig.account.key)?.offer)
        rig.transport.outcome = outcome
        #expect(await store.useBankedReset(offer) == nil)
        #expect(store.manualResetFeedback(for: rig.account.key) == .noEligibleLimit)
        #expect(await rig.poster.posts.isEmpty)

        store.setExpiringResetsEnabled(true)
        rig.clock.advance(60)
        rig.transport.outcome = .used
        await store.expiringResets.advance(store)
        #expect(rig.transport.sent.map(\.credit) == ["a", "a"])
        #expect(Set(rig.transport.sent.map(\.key)).count == 2)
        #expect(store.manualResetFeedback(for: rig.account.key) == nil)
    }

    @Test func manualConfirmationAfterAnAutomaticRefusalUsesAFreshKey() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = await rig.store()
        let key = rig.account.key
        rig.transport.reportedCount = 4
        store.setExpiringResetsEnabled(true)
        await store.expiringResets.waitForSettingsEdit()
        rig.clock.advance(60)
        rig.transport.outcome = .waitingForEligibleLimit
        await store.expiringResets.advance(store)
        let automatic = try #require(try await rig.records.first { $0.event.expiry == rig.expiry })
        #expect(automatic.lastSendReply == .definitive)

        let offer = try #require(store.manualResetStatus(for: key)?.offer)
        rig.transport.outcome = .used
        rig.transport.reportedCount = 3
        #expect(await store.useBankedReset(offer) != nil)
        #expect(rig.transport.sent.map(\.credit) == ["a"])
        rig.transport.reportedCount = 4
        #expect(await store.useBankedReset(offer) == nil)
        #expect(rig.transport.sent.map(\.credit) == ["a", "a"])
        #expect(Set(rig.transport.sent.map(\.key)).count == 2)
    }

    @Test(arguments: [true, false])
    func manualAndAutomaticAttemptsShareTheInFlightGuard(manualFirst: Bool) async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        rig.transport.reportedCount = 4
        let manual = await rig.store()
        let automatic = await rig.store()
        let offer = try #require(manual.manualResetStatus(for: rig.account.key)?.offer)
        automatic.setExpiringResetsEnabled(true)
        await automatic.expiringResets.waitForSettingsEdit()
        rig.clock.advance(60)
        let (ready, started) = AsyncStream<Void>.makeStream()
        let (release, finish) = AsyncStream<Void>.makeStream()
        rig.transport.afterSend = {
            started.yield(())
            started.finish()
            for await _ in release {}
        }
        let first = Task {
            defer { started.finish() }
            if manualFirst { _ = await manual.useBankedReset(offer) }
            else { await automatic.expiringResets.advance(automatic) }
        }
        for await _ in ready { break }
        if manualFirst { await automatic.expiringResets.advance(automatic) }
        else { #expect(await manual.useBankedReset(offer) != nil) }
        #expect(rig.transport.sent.count == 1)
        finish.finish()
        await first.value
    }

    @Test(arguments: ["available", "redeemed"])
    func unconfirmedManualResetKeepsThePinUntilTheDetailedInventoryResolvesIt(finalStatus: String) async throws {
        let rig = try Rig(laterBy: 30)
        defer { rig.cleanUp() }
        rig.transport.reportedCount = 4
        let store = await rig.store()
        let key = rig.account.key
        let offer = try #require(store.manualResetStatus(for: key)?.offer)
        store.setExpiringResetsEnabled(true)
        await store.expiringResets.waitForSettingsEdit()
        rig.transport.outcome = .unconfirmed(.transient("Reply interrupted."))
        #expect(await store.useBankedReset(offer) != nil)
        let pinned = try #require(try await rig.records.last)
        #expect(pinned.isPending && pinned.isPinned && pinned.sendGraceDeadline != nil)
        #expect(pinned.lastSendReply == .unconfirmed)

        let credit = try #require(rig.transport.inventory.firstIndex { $0.id == "a" })
        rig.transport.inventory[credit].status = "redeeming"
        rig.clock.advance(90)
        await store.expiringResets.advance(store)
        #expect(await store.useBankedReset(offer)?.message == "Codex is still processing the reset")
        #expect(rig.transport.sent.map(\.credit) == ["a"])
        #expect(try await rig.records.last?.sendGraceDeadline == pinned.sendGraceDeadline)

        rig.transport.inventory[credit].status = finalStatus
        rig.transport.outcome = .used
        #expect(await store.useBankedReset(offer) == nil)
        #expect(rig.transport.sent.map(\.credit) == (finalStatus == "redeemed" ? ["a"] : ["a", "a"]))
        #expect(Set(rig.transport.sent.map(\.key)) == [pinned.idempotencyKey])
        await rig.notifications.waitForPendingPosts()
        #expect(await rig.poster.posts.map(\.calloutText) == ["Used a reset"])
    }

    @Test func aRetryableFirstReplyKeepsTheManualKeyAcrossRelaunch() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        rig.transport.reportedCount = 4
        let key = rig.account.key
        let first = await rig.store()
        let offer = try #require(first.manualResetStatus(for: key)?.offer)
        rig.transport.outcome = .retry(.transient("Codex reset service is temporarily unavailable"))
        #expect(await first.useBankedReset(offer) != nil)
        let pending = try #require(try await rig.records.last)
        #expect(pending.isPending && pending.isPinned && pending.lastSendReply == .retryable)
        let restarted = await rig.store()
        let retry = try #require(restarted.manualResetStatus(for: key)?.offer)
        rig.transport.outcome = .used
        #expect(await restarted.useBankedReset(retry) == nil)
        #expect(rig.transport.sent.map(\.credit) == ["a", "a"])
        #expect(rig.transport.sent.map(\.key) == [pending.idempotencyKey, pending.idempotencyKey])
    }

    @Test(arguments: [false, true], [ExpiringResetResult.used, .stopped(.noCredit), .waitingForEligibleLimit])
    func manualPinReplaysTheExactRequestWithoutItsInventoryRow(capped: Bool, reply: ExpiringResetResult) async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = await rig.store()
        let key = rig.account.key
        rig.transport.reportedCount = 4
        rig.transport.outcome = .unconfirmed(.transient("Reply interrupted."))
        let offer = try #require(store.manualResetStatus(for: key)?.offer)
        #expect(await store.useBankedReset(offer) != nil)
        let original = try #require(rig.transport.sent.first)

        let restarted = await rig.store()
        let rows = capped ? #"[{"id":"b","status":"available","expiresAt":\#(Int(rig.expiry.timeIntervalSince1970))}]"# : "null"
        rig.transport.inventoryReply = Data(#"{"result":{"rateLimits":{},"rateLimitResetCredits":{"availableCount":2,"credits":\#(rows)}}}"#.utf8)
        rig.transport.outcome = .retry(.transient("Codex app-server is busy"))
        let retry = try #require(restarted.manualResetStatus(for: key)?.offer)
        #expect(await restarted.useBankedReset(retry) != nil)
        let pending = try #require(try await rig.records.last)
        #expect(pending.isPending && pending.lastSendReply == .unconfirmed)
        #expect(pending.availableCountAtSend == 4)

        rig.transport.outcome = reply
        await restarted.useBankedReset(retry)
        #expect(rig.transport.sent == [original, original, original])
        let finished = try #require(try await rig.records.last)
        #expect(!finished.isPending && finished.lastSendReply == .definitive)
        #expect(finished.outcome == (reply == .used ? .used : .stopped))
    }

    @Test(arguments: ["redeemed", "redeeming", "omitted", "count-only"])
    func automaticExpiryFinishesThePendingManualPin(status: String) async throws {
        let rig = try Rig(laterBy: 900)
        defer { rig.cleanUp() }
        let store = await rig.store()
        let key = rig.account.key
        rig.transport.reportedCount = 4
        store.setExpiringResetsEnabled(true)
        await store.expiringResets.waitForSettingsEdit()
        let offer = try #require(store.manualResetStatus(for: key)?.offer)
        rig.transport.outcome = .unconfirmed(.transient("Reply interrupted."))
        #expect(await store.useBankedReset(offer) != nil)
        let manual = try #require(try await rig.records.first { $0.event.sequence != nil })
        let hardEnd = try #require(manual.pinHardEnd)
        rig.transport.inventory.removeAll { $0.expiry == rig.expiry }
        if status == "count-only" {
            rig.transport.inventoryReply = Data(#"{"result":{"rateLimits":{},"rateLimitResetCredits":{"availableCount":1,"credits":null}}}"#.utf8)
        } else if status != "omitted" {
            rig.transport.inventory.append(.init(id: "a", expiry: rig.expiry, status: status))
        }
        rig.transport.reportedCount = 2 // Codex capped the available rows.
        rig.clock.advance(rig.expiry.timeIntervalSince(rig.clock.now) + 1)
        await store.expiringResets.advance(store)
        #expect(rig.transport.reads == 2)
        #expect(rig.transport.sent.map(\.credit) == ["a"])
        #expect(try await rig.records.first { $0.event == manual.event }?.isPending == (status != "redeemed"))

        rig.clock.advance(hardEnd.timeIntervalSince(rig.clock.now))
        await store.expiringResets.advance(store)
        let finished = try #require(try await rig.records.first { $0.event == manual.event })
        #expect(finished.outcome == (status == "redeemed" ? .used : .expired))
        #expect(!finished.isPending)
        await rig.notifications.waitForPendingPosts()
        #expect(await rig.poster.posts.isEmpty)

        rig.transport.inventoryReply = nil
        rig.transport.outcome = .used
        rig.clock.advance(rig.nextOpportunity.timeIntervalSince(rig.clock.now))
        await store.expiringResets.advance(store)
        #expect(rig.transport.sent.map(\.credit) == ["a", "later"])
    }

    @Test func aManualPinFromBeforeOptInEndsEvenWhenItsFinalReadFails() async throws {
        let rig = try Rig(laterBy: 300)
        defer { rig.cleanUp() }
        let store = await rig.store()
        rig.transport.reportedCount = 4
        let offer = try #require(store.manualResetStatus(for: rig.account.key)?.offer)
        rig.transport.outcome = .retry(.transient("Codex app-server is busy"))
        #expect(await store.useBankedReset(offer) != nil)
        let manual = try #require(try await rig.records.last)
        let hardEnd = try #require(manual.pinHardEnd)
        rig.clock.advance(hardEnd.timeIntervalSince(rig.clock.now) + 1)
        let restarted = await rig.store()
        restarted.setExpiringResetsEnabled(true)
        rig.transport.preflightFailure = .retry(.transient("Couldn’t read Codex reset details"))
        await restarted.expiringResets.advance(restarted)
        #expect(try await rig.records.first { $0.event == manual.event }?.outcome == .expired)
        #expect(!(try await rig.records).contains { $0.event.sequence == nil && $0.event.expiry == rig.expiry })
        await rig.notifications.waitForPendingPosts()
        #expect(await rig.poster.posts.isEmpty)

        rig.transport.preflightFailure = nil
        rig.transport.outcome = .used
        rig.clock.advance(60)
        await restarted.expiringResets.advance(restarted)
        #expect(rig.transport.sent.map(\.credit) == ["a", "later"])
    }

    @Test func aBalanceOnlyPinFromTheLastCreditStopsBlockingAtSendGrace() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = await rig.store()
        let key = rig.account.key
        rig.clock.advance(60)
        store.snapshots[key] = rig.balance(count: 1)
        rig.transport.inventoryReply = Data(#"{"result":{"rateLimits":{},"rateLimitResetCredits":{"availableCount":1,"credits":null}}}"#.utf8)
        rig.transport.outcome = .unconfirmed(.transient("Reply interrupted."))
        let offer = try #require(store.manualResetStatus(for: key)?.offer)
        #expect(await store.useBankedReset(offer) != nil)
        let manual = try #require(try await rig.records.last)
        let hardEnd = try #require(manual.sendGraceDeadline)
        #expect(manual.pinHardEnd == hardEnd)

        store.snapshots[key] = rig.balance(count: 0)
        #expect(store.manualResetStatus(for: key)?.offer == nil)
        store.setExpiringResetsEnabled(true)
        await store.expiringResets.waitForSettingsEdit()
        store.snapshots[key] = rig.reading(count: 1)
        rig.transport.inventoryReply = nil
        rig.transport.inventory = [.init(id: "new-grant", expiry: rig.expiry)]
        rig.transport.outcome = .used
        rig.clock.advance(hardEnd.timeIntervalSince(rig.clock.now) - 1)
        await store.expiringResets.advance(store)
        #expect(rig.transport.sent.map(\.credit) == [nil])

        rig.clock.advance(1)
        await store.expiringResets.advance(store)
        #expect(try await rig.records.first { $0.event == manual.event }?.outcome == .expired)
        #expect(rig.transport.sent.map(\.credit) == [nil, "new-grant"])
        #expect(rig.transport.sent.last?.key != manual.idempotencyKey)
        await rig.notifications.waitForPendingPosts()
        #expect(await rig.poster.posts.map(\.calloutText) == ["Used a reset before it expired"])
    }

    @Test func closingAnOldPinDuringConfirmationPreservesTheNewAttemptsFeedback() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = await rig.store()
        let key = rig.account.key
        store.snapshots[key] = rig.balance(count: 1)
        rig.transport.inventory = []
        rig.transport.reportedCount = 1
        rig.transport.outcome = .unconfirmed(.transient("Reply interrupted."))
        let oldOffer = try #require(store.manualResetStatus(for: key)?.offer)
        #expect(await store.useBankedReset(oldOffer) != nil)

        rig.clock.advance(CodexExpiringResetTransport.expiryGrace + 1)
        store.snapshots[key] = rig.reading(count: 1)
        rig.transport.inventory = [.init(id: "new-grant", expiry: rig.expiry)]
        let failure = FailureReason.transient("Codex app-server is busy")
        rig.transport.outcome = .retry(failure)
        let offer = try #require(store.manualResetStatus(for: key)?.offer)
        #expect(await store.useBankedReset(offer) == failure)
        #expect(store.manualResetFeedback(for: key) == .failure(failure))
        #expect(rig.transport.sent.map(\.credit) == [nil, "new-grant"])
    }

    @Test(arguments: [ExpiringResetResult.waitingForEligibleLimit, .stopped(.noCredit)], [true, false])
    func manualDefinitiveReplySettlesTheAutomaticRecordSharingItsKey(
        refusal: ExpiringResetResult, explicit: Bool
    ) async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        rig.transport.reportedCount = 4
        let store = await rig.store()
        store.setExpiringResetsEnabled(true)
        await store.expiringResets.waitForSettingsEdit()
        rig.clock.advance(60)
        rig.transport.outcome = .unconfirmed(.transient("Reply interrupted."))
        await store.expiringResets.advance(store)
        let first = try #require(rig.transport.sent.first)

        rig.clock.advance(60)
        let offer = try #require(store.manualResetStatus(for: rig.account.key)?.offer)
        rig.transport.outcome = refusal
        await store.useBankedReset(offer)
        #expect(rig.transport.sent == [first, first])
        let shared = try await rig.records.filter { $0.idempotencyKey == first.key }
        #expect(shared.count == 2 && shared.allSatisfy { $0.lastSendReply == .definitive && !$0.mayHaveRedeemed })

        if explicit {
            let credit = try #require(rig.transport.inventory.firstIndex { $0.id == "a" })
            rig.transport.inventory[credit].status = "redeemed"
        } else {
            rig.transport.inventory.removeAll { $0.id == "a" }
        }
        rig.transport.reportedCount = rig.transport.inventory.filter { $0.status == "available" }.count
        rig.clock.advance(300)
        await store.expiringResets.advance(store)
        await rig.notifications.waitForPendingPosts()
        #expect(rig.transport.sent == [first, first])
        #expect(await rig.poster.posts.isEmpty)
        let automatic = try #require(try await rig.records.first { $0.event.sequence == nil })
        #expect(automatic.outcome == (refusal == .waitingForEligibleLimit ? .gone : .stopped))
    }

    @Test func anAutomaticRefusalSettlesAKeyInheritedFromAManualRetry() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        rig.transport.reportedCount = 4
        let store = await rig.store()
        let offer = try #require(store.manualResetStatus(for: rig.account.key)?.offer)
        store.setExpiringResetsEnabled(true)
        await store.expiringResets.waitForSettingsEdit()
        await store.expiringResets.waitForReconciliation()
        rig.transport.outcome = .unconfirmed(.transient("Reply interrupted."))
        #expect(await store.useBankedReset(offer) != nil)
        rig.clock.advance(60)
        rig.transport.inventory.append(.init(id: "new-earlier-credit", expiry: rig.expiry.addingTimeInterval(-30)))
        rig.transport.outcome = .stopped(.noEligibleLimit)
        await store.expiringResets.advance(store)
        let first = try #require(rig.transport.sent.first)
        #expect(rig.transport.sent == [first, first])
        rig.transport.inventory.removeAll { $0.id == "new-earlier-credit" }
        rig.transport.outcome = .used
        #expect(await store.useBankedReset(offer) == nil)
        #expect(rig.transport.sent.map(\.credit) == ["a", "a", "a"])
        #expect(rig.transport.sent.last?.key != first.key)
    }

    @Test func aRefusalFollowedByExternalRedemptionOrMissingCreditDoesNotPoisonTheExpiry() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        rig.transport.reportedCount = 4
        let store = await rig.store()
        let key = rig.account.key
        let offer = try #require(store.manualResetStatus(for: key)?.offer)
        rig.transport.outcome = .stopped(.noEligibleLimit)
        #expect(await store.useBankedReset(offer) == nil)
        #expect(store.manualResetFeedback(for: key) == .noEligibleLimit)
        #expect(try await rig.records.last?.outcome == .stopped)
        for index in rig.transport.inventory.indices where rig.transport.inventory[index].expiry == rig.expiry {
            rig.transport.inventory[index].status = "redeemed"
        }
        rig.transport.reportedCount = 1
        #expect(await store.useBankedReset(offer) != nil)
        #expect(try await rig.records.last?.outcome == .gone)
        #expect(await rig.poster.posts.isEmpty)

        rig.transport.inventory.append(.init(id: "new", expiry: rig.expiry))
        rig.transport.reportedCount = 1
        store.snapshots[key] = rig.reading(count: 1)
        let replacement = try #require(store.manualResetStatus(for: key)?.offer)
        #expect(replacement.confirmationText == "Refills eligible limits. This is your last reset.")
        rig.transport.outcome = .used
        #expect(await store.useBankedReset(replacement) == nil)
        #expect(rig.transport.sent.map(\.credit) == ["a", "new"])
        #expect(Set(rig.transport.sent.map(\.key)).count == 2)
    }

    @Test func aBrokenJournalCannotSendAndAConfirmedUseSurvivesAFailedWrite() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let persistence = InMemoryUsageHistoryPersistence()
        let store = await rig.store(persistence: persistence)
        let offer = try #require(store.manualResetStatus(for: rig.account.key)?.offer)
        rig.transport.reportedCount = 4
        persistence.failsWrites = true
        #expect(await store.useBankedReset(offer)?.message == "Pacemark couldn’t open the reset history.")
        #expect(rig.transport.reads == 0)
        persistence.failsWrites = false
        rig.transport.afterSend = { persistence.failsWrites = true }
        #expect(await store.useBankedReset(offer)?.message == "Codex used the reset, but Pacemark couldn’t save it.")
        #expect(await rig.poster.posts.isEmpty)
        persistence.failsWrites = false
        rig.clock.advance(61)
        await store.expiringResets.advance(store)
        await rig.notifications.waitForPendingPosts()
        #expect(rig.transport.sent.count == 1)
        #expect(await rig.poster.posts.map(\.calloutText) == ["Used a reset"])
    }

    @Test func manualResetFailsClosedWhenTheJournalIsCorrupt() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = await rig.store()
        let offer = try #require(store.manualResetStatus(for: rig.account.key)?.offer)
        try Data("corrupt fixture journal".utf8).write(to: rig.journal)
        #expect(await store.useBankedReset(offer)?.message == "Pacemark couldn’t open the reset history.")
        #expect(rig.transport.reads == 0)
    }

    @Test func mergedManualResetUsesTheOwnerBalanceAndRefreshesBothKeys() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let path = try #require(CanonicalHomePath(trustedCanonical: rig.directory.path))
        let attached = ProviderAccount(borrowing: .init(path: path, source: .manual), providerID: .codex, label: "Attached")
        let second = ProviderAccount(id: .init("owned-fixture"), providerID: .codex, label: "Other")
        let visible = CountingProvider(snapshot: rig.reading(count: 1), accountID: attached.id)
        let otherOwner = try #require(AccountIdentity.codex(accountID: "other-fixture"))
        let other = CountingProvider(snapshot: rig.reading(count: 1).withIdentity(.known(otherOwner)), accountID: second.id)
        let store = await rig.store(extra: [attached, second], providers: [rig.provider, visible, other],
                                    loginRecords: DemoDefaultLoginRecordStore())
        await store.refreshAll()
        #expect(store.displayAccounts(for: .codex).map(\.key) == [attached.key, second.key])
        #expect(store.bankedResetSnapshot(for: attached.key)?.bankedResets == 4)
        let offer = try #require(store.manualResetStatus(for: attached.key)?.offer)
        #expect(offer.count == 4 && offer.confirmationText.contains("for Attached"))
        store.refreshDisplayedAccountNow(attached.key)
        await store.waitForAccountProbesToFinish()
        #expect(rig.provider.fetchCount == 2 && visible.fetchCount == 2)

        rig.transport.reportedCount = 4
        rig.transport.afterSend = {
            rig.provider.snapshot = rig.reading(count: 3, observedAt: rig.clock.now.addingTimeInterval(1))
        }
        #expect(await store.useBankedReset(offer) == nil)
        await store.waitForAccountProbesToFinish()
        await rig.notifications.waitForPendingPosts()
        #expect(rig.transport.attemptedAccounts == [rig.account.key])
        #expect(rig.provider.fetchCount == 3 && visible.fetchCount == 3)
        #expect(store.manualResetStatus(for: attached.key)?.offer?.count == 3)
        #expect(await rig.poster.posts.map(\.calloutText) == ["Used a reset for Attached"])
    }

    @Test func manualErrorClearsOnRefreshAndClosingAndSuccessRespectsMutedNotifications() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        rig.transport.reportedCount = 4
        rig.transport.outcome = .stopped(.couldNotStart)
        let store = await rig.store()
        let key = rig.account.key
        let offer = try #require(store.manualResetStatus(for: key)?.offer)
        #expect(await store.useBankedReset(offer)?.message == "Couldn’t use the reset. Try again.")
        #expect(store.manualResetFeedback(for: key) == .failure(.transient("Couldn’t use the reset. Try again.")))
        store.refreshDisplayedAccountNow(key)
        #expect(store.manualResetFeedback(for: key) == nil)
        await store.waitForAccountProbesToFinish()
        rig.transport.afterSend = { store.clearManualResetFeedback() }
        #expect(await store.useBankedReset(offer) != nil)
        #expect(store.manualResetFeedback(for: key) == nil)
        rig.transport.outcome = .used
        store.setNotificationsEnabled(false)
        #expect(await store.useBankedReset(offer) == nil)
        await rig.notifications.waitForPendingPosts()
        #expect(await rig.poster.posts.isEmpty)
    }

    @Test func manualStatusRejectsUnavailableReadingsAndAChangedOwner() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = await rig.store()
        let key = rig.account.key
        let offer = try #require(store.manualResetStatus(for: key)?.offer)
        store.snapshots[key] = rig.reading(count: 0)
        #expect(store.manualResetStatus(for: key)?.offer == nil)
        store.snapshots[key] = .init(
            providerID: .codex, windows: [], planLabel: "Pro", bankedResets: 1,
            bankedCreditDetails: .init(credits: [.init(expiresAt: nil, grantedAt: nil)], observedAt: rig.clock.now),
            capturedAt: rig.clock.now, freshness: .live, identity: .known(rig.owner)
        )
        #expect(store.manualResetStatus(for: key)?.offer?.count == 1)
        #expect(store.manualResetStatus(for: key)?.offer?.expiry == nil)
        store.snapshots[key] = .init(
            providerID: .codex, windows: [], planLabel: "Pro", bankedResets: 1, capturedAt: rig.clock.now,
            freshness: .stale(.transient("Fixture offline")), identity: .known(rig.owner)
        )
        #expect(store.manualResetStatus(for: key)?.offer == nil)

        let idle = UsageStore(providers: [rig.provider], preferences: Preferences(defaults: DemoMemoryDefaults()),
                              accountStorage: DemoAccountStorage())
        idle.snapshots[key] = rig.provider.snapshot
        #expect(idle.manualResetStatus(for: key) == nil)

        store.snapshots[key] = rig.provider.snapshot
        let differentOwner = try #require(AccountIdentity.codex(accountID: "different-fixture-owner"))
        rig.transport.beforeSelection = { store.snapshots[key] = rig.provider.snapshot.withIdentity(.known(differentOwner)) }
        rig.transport.reportedCount = 4
        await store.useBankedReset(offer)
        #expect(rig.transport.sent.isEmpty)
        #expect(store.manualResetFeedback(for: key) == nil)
    }

    @Test func rememberedCodexRowsHaveNoManualAction() async throws {
        let fixture = DemoFixture.multiFixture(for: .remembered)
        let store = UsageStore(
            providers: fixture.providers, preferences: Preferences(defaults: DemoMemoryDefaults()),
            accounts: fixture.accounts, accountStorage: DemoAccountStorage(),
            defaultLoginRecords: fixture.makeDefaultLoginRecordStore(),
            expiringResets: .demo(expiry: DemoFixture.now, count: 1)
        )
        await store.refreshAll()
        let remembered = store.displayAccounts(for: .codex).first(where: \.isRemembered)
        let row = try #require(remembered)
        #expect(store.manualResetStatus(for: row.key) == nil)
        #expect(store.bankedResetSnapshot(for: row.key) == nil)
    }

    @Test func changedInventoryRequiresAnotherConfirmationAndSuccessAllowsAnotherSameExpiryLater() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        rig.transport.reportedCount = 4
        let store = await rig.store()
        let key = rig.account.key
        let offer = try #require(store.manualResetStatus(for: key)?.offer)
        rig.transport.reportedCount = 3
        #expect(await store.useBankedReset(offer) != nil)
        #expect(rig.transport.sent.isEmpty)

        rig.clock.advance(60)
        rig.transport.reportedCount = 4
        #expect(await store.useBankedReset(offer) == nil)
        let first = try #require(rig.transport.sent.first)
        let stale = await rig.store()
        #expect(stale.manualResetStatus(for: key)?.offer == nil)

        rig.clock.advance(1)
        rig.transport.reportedCount = 3
        rig.transport.inventory.removeAll { $0.id == first.credit }
        let newStore = await rig.store()
        newStore.snapshots[key] = .init(
            providerID: .codex, windows: [], planLabel: "Pro", bankedResets: 3,
            bankedCreditDetails: .init(credits: [.init(expiresAt: rig.expiry, grantedAt: nil)], observedAt: rig.clock.now),
            capturedAt: rig.clock.now, freshness: .live
        ).withIdentity(.known(rig.owner))
        let next = try #require(newStore.manualResetStatus(for: key)?.offer)
        #expect(await newStore.useBankedReset(next) == nil)
        #expect(rig.transport.sent.map(\.credit) == ["a", "b"])
        #expect(Set(rig.transport.sent.map(\.key)).count == 2)
    }

    @Test func defaultOffAndEarliestKnownExpiryUsesOneCreditThenReReads() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = await rig.store()
        let row = try #require(store.displayAccounts(for: .codex).first)
        #expect(!store.expiringResets.settings.isEnabled)
        #expect(store.expiringResets.settings.leadTime == .ten)
        #expect(store.expiringResetRow(for: row)?.status == .supported(.next(rig.expiry.addingTimeInterval(-600))))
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
        #expect(store.expiringResetRow(for: row)?.status == .supported(.used(rig.clock.now, next: rig.nextOpportunity)))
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
        rig.transport.outcome = .unconfirmed(.transient("fixture reply lost"))
        let first = await rig.store()
        first.setExpiringResetsEnabled(true)
        rig.clock.advance(60)
        await first.expiringResets.advance(first)
        let original = try #require(rig.transport.sent.first)

        let second = await rig.store()
        let row = try #require(second.displayAccounts(for: .codex).first)
        #expect(second.expiringResets.settings.isEnabled)
        #expect(second.expiringResetRow(for: row)?.status == .supported(.retrying))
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

    @Test func countOnlyReadAfterALostReplyRetriesThePinWithoutInferringSuccess() async throws {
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
        #expect(store.expiringResetRows.first?.status == .supported(.retrying))
        #expect(rig.transport.sent == [original, original])
        #expect(await rig.poster.posts.isEmpty)
        #expect(rig.provider.invalidationCount == 0)

        rig.transport.inventoryReply = Data(#"{"result":{"rateLimits":{},"rateLimitResetCredits":{"availableCount":0,"credits":[{"id":"a","status":"redeemed"}]}}}"#.utf8)
        rig.clock.advance(60)
        await store.expiringResets.advance(store)
        await rig.notifications.waitForPendingPosts()
        #expect(rig.transport.sent == [original, original])
        #expect(store.expiringResetRows.first?.status == .supported(.used(rig.clock.now, next: rig.nextOpportunity)))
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
        let waiting = ExpiringResetActivity.waitingForEligibleLimit
        #expect(waiting.text(now: rig.clock.now) == "Waiting: no limit to refill yet")
        #expect(store.expiringResetRows.first?.status == .supported(waiting))
        rig.clock.advance(299)
        await store.expiringResets.advance(store)
        #expect(rig.transport.reads == 1)
        #expect(await rig.poster.posts.isEmpty)

        if laterEligible { rig.transport.outcome = .used }
        rig.clock.advance(1)
        await store.expiringResets.advance(store)
        #expect(rig.transport.sent.map(\.credit) == ["a", "a"])
        #expect(rig.transport.sent.last?.key != original.key)
        if laterEligible {
            #expect(store.expiringResetRows.first?.status == .supported(.used(rig.clock.now, next: rig.nextOpportunity)))
        } else {
            #expect(store.expiringResetRows.first?.status == .supported(waiting))
            rig.clock.advance(300)
            await store.expiringResets.advance(store)
            #expect(store.expiringResetRows.first?.status == .supported(.expired(attempted: true, pinned: true, next: rig.nextOpportunity)))
            #expect(rig.transport.sent.count == 2)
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
        #expect(store.expiringResetRows.first?.status == .supported(.expired(attempted: true, pinned: true, next: rig.nextOpportunity)))
        #expect(rig.transport.reads == 2)
        #expect(rig.transport.sent.map(\.credit) == ["a"])
        #expect(await rig.poster.posts.map(\.calloutText) == ["Couldn’t use an expiring reset"])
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
        let activity = ExpiringResetActivity.expired(attempted: true, pinned: true, next: rig.nextOpportunity)
        #expect(store.expiringResetRow(for: row)?.status == .supported(activity))
        #expect(activity.text(now: rig.clock.now).hasPrefix("Reset expired"))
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
        #expect(store.expiringResetRow(for: row)?.status == .supported(.retrying))
        rig.clock.advance(160)
        await store.expiringResets.advance(store)
        let activity = ExpiringResetActivity.expired(attempted: true, next: rig.nextOpportunity)
        #expect(store.expiringResetRow(for: row)?.status == .supported(activity))
        #expect(activity.text(now: rig.clock.now).hasPrefix("Couldn’t use an expiring reset"))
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
        #expect(second.expiringResetRow(for: row)?.status == .supported(.expired(attempted: false, next: rig.nextOpportunity)))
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
        #expect(store.displayAccounts(for: .codex).contains { $0.key == borrowed.key })
        #expect(store.expiringResetRows.map(\.id) == [rig.account.key])

        let claude = try #require(store.displayAccounts(for: .claude).first)
        let attached = try #require(store.displayAccounts(for: .codex).first(where: { $0.key == borrowed.key }))
        #expect(store.manualResetStatus(for: claude.key) == nil)
        #expect(store.manualResetStatus(for: attached.key) == .readOnly)
        store.setExpiringResetsEnabled(true)
        store.setSurfaceEnabled(false, for: .codexSubscription)
        let main = try #require(store.displayAccounts(for: .codex).first(where: { $0.key != borrowed.key }))
        #expect(store.expiringResetRow(for: main)?.status == .paused("Turned off in Accounts"))
        rig.clock.advance(360)
        await store.expiringResets.advance(store)
        #expect(rig.transport.reads == 0)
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
        #expect(try await rig.records.first { $0.event.expiry == rig.expiry }?.lastSendReply
                == (noEligibleLimit ? .definitive : .retryable))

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
        #expect(store.expiringResetRow(for: row)?.status == .supported(.stopped(reason.message, next: rig.nextOpportunity)))
        if reason == .updateCodex {
            let activity = ExpiringResetActivity.stopped(reason.message)
            #expect(activity.text(now: rig.clock.now) == "Stopped: Update Codex to use resets")
        }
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
    func mergedSuccessInvalidatesAndRefreshesBothProviders(attached: Bool) async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let path = try #require(CanonicalHomePath(trustedCanonical: rig.directory.path))
        let extra = attached
            ? ProviderAccount(borrowing: .init(path: path, source: .manual), providerID: .codex, label: "Attached")
            : ProviderAccount(id: .init("owned-fixture"), providerID: .codex, label: "Owned")
        let visible = CountingProvider(snapshot: rig.provider.snapshot, accountID: extra.id)
        let store = await rig.store(extra: [extra], providers: [rig.provider, visible])
        store.snapshots[extra.key] = rig.provider.snapshot
        store.displayMergeMaps[.codex] = [rig.account.key: extra.key]
        #expect(store.expiringResetRows.map(\.id) == [extra.key])
        store.setExpiringResetsEnabled(true)
        rig.clock.advance(60)
        await store.expiringResets.advance(store)
        #expect(rig.provider.invalidationCount == 1)
        #expect(visible.invalidationCount == 1)
        await store.waitForAccountProbesToFinish()
        #expect(visible.fetchCount == 1)
        #expect(rig.provider.fetchCount == 1)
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

    @Test(arguments: [false, true])
    func pendingPinsCanBePrunedThirtyDaysAfterTheirHardEnd(serverSelected: Bool) throws {
        let owner = try #require(AccountIdentity.codex(accountID: "fixture-expiring-reset-owner"))
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        var record = ExpiringResetRecord(event: .init(owner: owner, expiry: date, sequence: 1))
        record.reserve(creditID: serverSelected ? nil : "a", count: 1, now: date.addingTimeInterval(-20))
        let hardEnd = try #require(record.pinHardEnd)
        let retention = hardEnd.addingTimeInterval(30 * 24 * 3600)
        var state = ExpiringResetLedger.State(records: [record])
        state.prune(now: retention.addingTimeInterval(-1))
        #expect(state.records == [record])
        state.prune(now: retention.addingTimeInterval(1))
        #expect(state.records.isEmpty)
    }

    @Test func aLegacyDigestOnlyPinWithNoInventoryRowExpiresWithoutSelectingAnotherCredit() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let store = await rig.store()
        let key = rig.account.key
        rig.transport.reportedCount = 4
        rig.transport.outcome = .unconfirmed(.transient("Reply interrupted."))
        let offer = try #require(store.manualResetStatus(for: key)?.offer)
        #expect(await store.useBankedReset(offer) != nil)
        let manual = try #require(try await rig.records.last)
        let hardEnd = try #require(manual.pinHardEnd)

        var legacy = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: rig.journal)) as? [String: Any])
        var rows = try #require(legacy["records"] as? [[String: Any]])
        rows[0].removeValue(forKey: "pinnedCreditID")
        legacy["records"] = rows
        try JSONSerialization.data(withJSONObject: legacy).write(to: rig.journal, options: .atomic)

        let restarted = await rig.store()
        rig.transport.inventoryReply = Data(#"{"result":{"rateLimits":{},"rateLimitResetCredits":{"availableCount":4,"credits":null}}}"#.utf8)
        let retry = try #require(restarted.manualResetStatus(for: key)?.offer)
        #expect(await restarted.useBankedReset(retry) != nil)
        #expect(rig.transport.sent.map(\.credit) == ["a"])
        rig.clock.advance(hardEnd.timeIntervalSince(rig.clock.now))
        await restarted.expiringResets.advance(restarted)
        #expect(try await rig.records.first { $0.event == manual.event }?.outcome == .expired)
        #expect(rig.transport.sent.map(\.credit) == ["a"])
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
            loginRecords: (any DefaultLoginRecordStoring)? = nil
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
                defaultLoginRecords: loginRecords,
                notificationCoordinator: notifications, expiringResets: automation, now: { [clock] in clock.now }
            )
            store.snapshots[account.key] = provider.snapshot
            automation.reconcile(store)
            await automation.waitForReconciliation()
            return store
        }

        func cleanUp() { try? FileManager.default.removeItem(at: directory) }

        func reading(count: Int, observedAt: Date? = nil, expiresAt: Date? = nil) -> UsageSnapshot {
            .init(providerID: .codex, windows: [], planLabel: "Pro", bankedResets: count,
                  bankedCreditDetails: .init(credits: [.init(expiresAt: expiresAt ?? expiry, grantedAt: nil)],
                                             observedAt: observedAt ?? clock.now),
                  capturedAt: clock.now, freshness: .live, identity: .known(owner))
        }

        func balance(count: Int) -> UsageSnapshot {
            .init(providerID: .codex, windows: [], planLabel: "Pro", bankedResets: count,
                  capturedAt: clock.now, freshness: .live, identity: .known(owner))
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
        private let reading: Mutex<UsageSnapshot>
        var snapshot: UsageSnapshot {
            get { reading.withLock { $0 } }
            set { reading.withLock { $0 = newValue } }
        }
        let accountID: AccountID
        private let fetches = Mutex(0)
        private let invalidations = Mutex(0)
        var invalidationCount: Int { invalidations.withLock { $0 } }
        var fetchCount: Int { fetches.withLock { $0 } }

        init(snapshot: UsageSnapshot, accountID: AccountID = .primary) {
            reading = Mutex(snapshot)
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
        struct Send: Equatable { let credit: String?; let key: UUID }
        var inventory: [CodexResetCredit]
        var reportedCount: Int?
        var outcome: ExpiringResetResult = .used
        var beforeSelection: (() async -> Void)?
        var beforeReply: (() async -> Void)?
        var afterSend: (() async -> Void)?
        var preflightFailure: ExpiringResetResult?
        var inventoryReply: Data?
        var writeResult = CodexResetDecision.sent
        nonisolated private let submissions = Mutex<[Send]>([])
        var sent: [Send] { submissions.withLock { $0 } }
        var reads = 0
        var attemptedAccounts: [AccountKey] = []

        init(inventory: [CodexResetCredit]) { self.inventory = inventory }

        func attempt(_ operation: CodexResetOperation, account: ProviderAccount) async -> ExpiringResetResult {
            reads += 1
            attemptedAccounts.append(account.key)
            let hook = beforeSelection
            beforeSelection = nil
            await hook?()
            if let preflightFailure { return preflightFailure }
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
                details = .init(count: reportedCount ?? inventory.filter { $0.status == "available" }.count, rows: inventory)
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
            case .sent:
                let hook = afterSend
                afterSend = nil
                await hook?()
                return outcome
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
