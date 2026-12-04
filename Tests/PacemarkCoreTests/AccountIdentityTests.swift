import Foundation
import Testing
@testable import PacemarkCore

/// Default-login plan U1 and U2: the identity value and Grok’s account status bracketing. Fixtures only; no test touches a real config home.
struct AccountIdentityTests {
    private let accountID = "6f1c2a34-5b6d-4e7f-8a90-b1c2d3e4f506"

    // MARK: Model (U1)

    /// KTD1: the canonical digest input is fixed. A change to it must come with a new
    /// `currentDigestVersion`, or every stored binding stops matching.
    @Test func goldenDigestsPinTheCanonicalInputPerProvider() {
        #expect(AccountIdentity.currentDigestVersion == 1)
        #expect(AccountIdentity.codex(accountID: accountID)?.digest
            == "d4e55d6154381be06a4c5e458111308e675a37a1a82c35662e68aa7f44ac68c2")
        #expect(AccountIdentity.grok(email: "work@example.com")?.digest
            == "ac96731af188e4101d81e6a2856a4d2a715d8feef69bdcef8140da78736dac6f")
        #expect(AccountIdentity.cursor(email: "work@example.com")?.digest
            == "f216692e06878976abbc04917870243fb4d4da671bf95d7e95b9aa384ff03cde")
        #expect(AccountIdentity.copilot(login: "octo-user")?.digest
            == "5af2d8cdd7b420d76e14e8d910be37b267ff6046fef2350495aa24f97a75ae00")
    }

    @Test func caseAndSurroundingWhitespaceDoNotChangeTheDigest() {
        #expect(AccountIdentity.codex(accountID: "  \(accountID.uppercased())\n")
            == AccountIdentity.codex(accountID: accountID))
        #expect(AccountIdentity.grok(email: " Work@Example.COM ") == AccountIdentity.grok(email: "work@example.com"))
    }

    @Test func strengthFollowsWhatTheClientExposes() {
        #expect(AccountIdentity.codex(accountID: accountID)?.strength == .strong)
        #expect(AccountIdentity.grok(email: "a@example.com")?.strength == .weak)
        #expect(AccountIdentity.cursor(email: "a@example.com")?.strength == .weak)
        #expect(AccountIdentity.copilot(login: "octo")?.strength == .weak)
    }

    @Test func aMissingOrEmptyValueYieldsNoIdentity() {
        #expect(AccountIdentity.codex(accountID: nil) == nil)
        #expect(AccountIdentity.codex(accountID: "   ") == nil)
        #expect(AccountIdentity.grok(email: nil) == nil)
    }

    @Test func theSameValueUnderTwoProvidersIsTwoIdentities() {
        #expect(AccountIdentity.grok(email: "a@example.com") != AccountIdentity.cursor(email: "a@example.com"))
    }

    @Test func theDigestNeverContainsTheRawIdOrEmail() throws {
        let codex = try #require(AccountIdentity.codex(accountID: accountID))
        let grok = try #require(AccountIdentity.grok(email: "work@example.com"))
        let encoded = String(decoding: try JSONEncoder().encode([codex, grok]), as: UTF8.self)
        #expect(!encoded.contains(accountID))
        #expect(!encoded.contains("work@example.com"))
        #expect(!encoded.contains("6f1c2a34"))
    }

    @Test func bracketingAgreesOnlyWhenBothReadsNameOneAccount() throws {
        let a = try #require(AccountIdentity.codex(accountID: "a"))
        let b = try #require(AccountIdentity.codex(accountID: "b"))
        #expect(AccountIdentityOutcome.bracketing(before: .identity(a, email: nil), after: .identity(a, email: nil)) == .known(a))
        #expect(AccountIdentityOutcome.bracketing(before: .identity(a, email: nil), after: .identity(b, email: nil)) == .unreadable)
        #expect(AccountIdentityOutcome.bracketing(before: .absent, after: .absent) == .absent)
        #expect(AccountIdentityOutcome.bracketing(before: .identity(a, email: nil), after: .absent) == .unreadable)
        #expect(AccountIdentityOutcome.bracketing(before: .absent, after: .identity(a, email: nil)) == .unreadable)
        #expect(AccountIdentityOutcome.bracketing(before: .unreadable, after: .identity(a, email: nil)) == .unreadable)
        #expect(AccountIdentityOutcome.bracketing(before: .unreadable, after: .absent) == .unreadable)
        // Unreadable on both sides is a steady state, not a change in progress.
        #expect(AccountIdentityOutcome.bracketing(before: .unreadable, after: .unreadable) == .absent)
    }

    // MARK: Grok fetch (U2)

    private static let grokBody = Data("""
    {"config":{"creditUsagePercent":12,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","start":"2026-07-01T00:00:00Z","end":"2026-07-08T00:00:00Z"}}}
    """.utf8)

    private func grokProvider(_ reads: [GrokAccountStatus]?) -> GrokProvider {
        GrokProvider(
            source: MockGrokSource(result: .payload(Self.grokBody, transport: .stdio)),
            accountStatus: reads.map(ScriptedGrokIdentity.init),
            now: { Date(timeIntervalSince1970: 1_800_000_000) }
        )
    }

    @Test func grokReadingIsKnownAndTakesItsEmailFromTheSameReadPair() async {
        let result = await grokProvider([.signedIn(email: "a@example.com"), .signedIn(email: "a@example.com")]).fetchResult()
        #expect(result.discard == nil)
        #expect(result.snapshot.identity == .known(AccountIdentity.grok(email: "a@example.com")!))
        #expect(result.snapshot.accountEmail == "a@example.com")
    }

    @Test func grokReadingTakenAcrossALoginChangeIsRefused() async {
        let result = await grokProvider([.signedIn(email: "a@example.com"), .signedIn(email: "b@example.com")]).fetchResult()
        #expect(result.discard == .identityUnreadable)
    }

    @Test func grokStatusFailureOnOneSideIsRefused() async {
        #expect(await grokProvider([.unreadable, .signedIn(email: "a@example.com")]).fetchResult().discard == .identityUnreadable)
        #expect(await grokProvider([.signedIn(email: "a@example.com"), .unreadable]).fetchResult().discard == .identityUnreadable)
        // Keep a successful usage read without identity when neither status check works.
        let steady = await grokProvider([.unreadable, .unreadable]).fetchResult()
        #expect(steady.discard == nil)
        #expect(steady.snapshot.freshness == .live)
        #expect(steady.snapshot.identity == .absent)
        #expect(steady.snapshot.accountEmail == nil)
        let absent = await grokProvider([.signedIn(email: nil), .signedIn(email: nil)]).fetchResult()
        #expect(absent.discard == nil)
        #expect(absent.snapshot.identity == .absent)
        #expect(absent.snapshot.freshness == .live)
    }

    @Test func grokWithNoReaderReportsNoIdentity() async {
        let result = await grokProvider(nil).fetchResult()
        #expect(result.discard == nil)
        #expect(result.snapshot.identity == nil)
        #expect(result.snapshot.freshness == .live)
    }
}

/// Returns its reads in order, repeating the last one.
private final class ScriptedGrokIdentity: GrokAccountStatusReading, @unchecked Sendable {
    private let lock = NSLock()
    private var reads: [GrokAccountStatus]

    init(_ reads: [GrokAccountStatus]) { self.reads = reads }

    func readAccountStatus() async -> GrokAccountStatus {
        lock.withLock { reads.count > 1 ? reads.removeFirst() : reads[0] }
    }
}
