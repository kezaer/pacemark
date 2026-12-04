import Foundation
import Testing
@testable import PacemarkCore

struct CodexResetCreditCacheTests {
    @Test func detailCacheKeepsLastGoodDatesDuringFailure() async {
        let cache = ResetCreditCache()
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let credit = BankedCreditDetails.Credit(expiresAt: now.addingTimeInterval(100_000), grantedAt: nil)
        let first = await cache.read(count: 1, identity: nil, now: now) { [credit] }
        let unchanged = await cache.read(count: 1, identity: nil, now: now.addingTimeInterval(21599)) {
            Issue.record("Unchanged count fetched early")
            return nil
        }
        #expect(first == unchanged)
        let changed = await cache.read(count: 2, identity: nil, now: now.addingTimeInterval(21599)) { [credit, credit] }
        #expect(changed?.credits.count == 2)
        let latest = await cache.read(count: 2, identity: nil, now: now.addingTimeInterval(43199)) { nil }
        #expect(latest == changed)
        #expect(BankedCreditDetails.tip(count: 2, details: latest, now: now.addingTimeInterval(107999))
            == "2 banked resets\nExpiry not available yet.")
        let zero = await cache.read(count: 0, identity: nil, now: now) {
            Issue.record("Zero count fetched details")
            return nil
        }
        #expect(zero == nil)
    }

    @Test func detailCacheRetriesFailureAndForcesAReadAtLeadEntryAndExpiry() async {
        let cache = ResetCreditCache()
        await cache.setLead(.ten)
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let first = BankedCreditDetails.Credit(expiresAt: now.addingTimeInterval(900), grantedAt: nil)
        let swapped = BankedCreditDetails.Credit(expiresAt: now.addingTimeInterval(1_200), grantedAt: nil)
        #expect(await cache.read(count: 1, identity: nil, now: now) { nil } == nil)
        #expect(await cache.read(count: 1, identity: nil, now: now.addingTimeInterval(1)) { [first] }?.credits == [first])
        _ = await cache.read(count: 1, identity: nil, now: now.addingTimeInterval(299)) {
            Issue.record("Fetched before the lead window")
            return nil
        }
        #expect(await cache.read(count: 1, identity: nil, now: now.addingTimeInterval(300)) { nil }?.observedAt == now.addingTimeInterval(1))
        #expect(await cache.read(count: 1, identity: nil, now: now.addingTimeInterval(301)) { [first] }?.observedAt == now.addingTimeInterval(301))
        #expect(await cache.read(count: 1, identity: nil, now: now.addingTimeInterval(900)) { [swapped] }?.credits == [swapped])
        #expect(await cache.read(count: 2, identity: nil, now: now.addingTimeInterval(901)) { nil } == nil)
    }
}
