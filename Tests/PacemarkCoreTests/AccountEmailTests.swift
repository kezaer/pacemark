import Foundation
import Testing
@testable import PacemarkCore

/// A real-shaped `.claude.json`: the official CLI writes `oauthAccount.emailAddress`
/// alongside a large amount of unrelated state, none of which Pacemark decodes.
private let claudeAccountFileFixture = """
{
  "numStartups": 412,
  "installMethod": "native",
  "oauthAccount": {
    "accountUuid": "00000000-0000-0000-0000-000000000000",
    "emailAddress": "personal@example.com",
    "organizationName": "Personal"
  },
  "projects": { "/Users/test/repo": { "allowedTools": [] } }
}
"""

/// Upstream identities the detector will accept: it trusts UUID-syntactic values only.
private func claudeID(_ accountUUID: String?, organization: String? = nil) -> AccountIdentity? {
    AccountIdentity.claude(accountUUID: accountUUID, organizationUUID: organization)
}

private let sharedLoginUUID = "11111111-2222-3333-4444-555555555555"
private let otherLoginUUID = "99999999-8888-7777-6666-555555555555"

private let usagePanel = """
Current session
██████ 12% used
Resets 10:10am (America/Los_Angeles)
Current week (all models)
███████████ 38% used
Resets Jul 2 at 10am (America/Los_Angeles)
"""

struct ClaudeAccountEmailTests {
    @Test func decodesOAuthAccountEmail() {
        #expect(ClaudeAccountBlob.email(in: Data(claudeAccountFileFixture.utf8)) == "personal@example.com")
    }

    @Test func missingOrBlankEmailYieldsNil() {
        for json in [
            "{}",                                        // no oauthAccount at all
            #"{ "oauthAccount": {} }"#,                  // signed out / key absent
            #"{ "oauthAccount": { "emailAddress": "  " } }"#,
            #"{ "oauthAccount": { "emailAddress": 42 } }"#,
            "not json at all",
        ] {
            #expect(ClaudeAccountBlob.email(in: Data(json.utf8)) == nil)
        }
    }

    @Test func fileReaderReturnsNilWhenFileIsMissing() {
        let reader = ClaudeAccountEmailFileReader(
            path: URL(fileURLWithPath: "/redacted/.claude.json"),
            readData: { _ in throw CocoaError(.fileNoSuchFile) }
        )
        #expect(reader.readAccountEmail() == nil)
    }

    @Test func fileReaderReadsTheAccountFileAtTheConfigHomeRoot() {
        // Built-in account: `~/.claude.json` at the home root, NOT inside `~/.claude/`.
        let home = URL(fileURLWithPath: "/Users/test")
        #expect(
            ClaudeAccountEmailFileReader.accountFileURL(configDirectory: nil, userHome: home).path
                == "/Users/test/.claude.json"
        )
        // Extra account: the root of its own CLAUDE_CONFIG_DIR.
        let configDirectory = URL(fileURLWithPath: "/Users/test/Accounts/claude/work/config")
        #expect(
            ClaudeAccountEmailFileReader.accountFileURL(configDirectory: configDirectory).path
                == "/Users/test/Accounts/claude/work/config/.claude.json"
        )
    }

    @Test func forAccountRoutesPrimaryToHomeRootAndExtrasToTheirConfigHome() {
        // `forAccount` is the resolver the Settings duplicate badge reads through — the
        // branch below decides which account's identity a row is checked under, so both
        // sides are pinned.
        let home = FileManager.default.homeDirectoryForCurrentUser
        #expect(
            ClaudeAccountEmailFileReader.forAccount(.primary).accountFilePath
                == home.appendingPathComponent(".claude.json").path
        )
        let extra = ClaudeAccountEmailFileReader.forAccount(AccountID("claude-work")).accountFilePath
        #expect(extra.hasSuffix("/\(AccountStorage.sharedSupportFolder)/Accounts/claude/claude-work/config/.claude.json"))
    }

    @Test func providerPopulatesAccountEmailOnLiveSnapshots() async {
        let provider = ClaudeProvider(
            source: MockClaudeSource(result: .panel(text: usagePanel, planHint: "Max")),
            emailSource: StubClaudeEmailSource(email: "personal@example.com"),
            now: { Date(timeIntervalSince1970: 1_000_000) }
        )
        let snapshot = await provider.fetchSnapshot()

        #expect(snapshot.freshness == .live)
        #expect(snapshot.accountEmail == "personal@example.com")
    }

    @Test func providerStillReportsUsageWhenTheEmailIsUnreadable() async {
        let provider = ClaudeProvider(
            source: MockClaudeSource(result: .panel(text: usagePanel, planHint: "Max")),
            emailSource: StubClaudeEmailSource(email: nil),
            now: { Date(timeIntervalSince1970: 1_000_000) }
        )
        let snapshot = await provider.fetchSnapshot()

        #expect(snapshot.freshness == .live)
        #expect(snapshot.windows.count == 2)
        #expect(snapshot.accountEmail == nil)
    }

    @Test func failedCaptureCarriesNoEmail() async {
        let provider = ClaudeProvider(
            source: MockClaudeSource(result: .loginRequired),
            emailSource: StubClaudeEmailSource(email: "personal@example.com")
        )
        #expect(await provider.fetchSnapshot().accountEmail == nil)
    }
}

struct ClaudeDuplicateLoginTests {
    @Test func decodesOAuthAccountIdentity() {
        let read = ClaudeAccountBlob.identityRead(in: Data(claudeAccountFileFixture.utf8))
        #expect(read.identity == claudeID("00000000-0000-0000-0000-000000000000"))
        #expect(read.email == "personal@example.com")
    }

    @Test func missingBlankOrNonUUIDAccountIdYieldsNoIdentity() {
        for json in [
            "{}",
            #"{ "oauthAccount": {} }"#,
            #"{ "oauthAccount": { "accountUuid": "  " } }"#,
            #"{ "oauthAccount": { "accountUuid": "not-a-uuid" } }"#,
            #"{ "oauthAccount": { "accountUuid": 42 } }"#,
        ] {
            #expect(ClaudeAccountBlob.identityRead(in: Data(json.utf8)) == .absent, "\(json)")
        }
        #expect(ClaudeAccountBlob.identityRead(in: Data("not json at all".utf8)) == .unreadable)
    }

    /// Every other detector test stubs the read closure, so nothing else covers the
    /// production path that opens `<CLAUDE_CONFIG_DIR>/.claude.json` off disk.
    @Test func fileBackedIdentityReadReturnsTheIdentityWrittenInTheConfigHome() throws {
        let directory = try temporaryConfigHome()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(claudeAccountFileFixture.utf8)
            .write(to: directory.appendingPathComponent(".claude.json"))

        let reader = ClaudeAccountEmailFileReader(configDirectory: directory)
        #expect(reader.readAccountIdentity().identity == claudeID("00000000-0000-0000-0000-000000000000"))
        // Same file, same real read: identity and email come out of one capture.
        #expect(reader.readAccountEmail() == "personal@example.com")
    }

    @Test func fileBackedIdentityReadFailsSafeForMissingMalformedAndKeylessFiles() throws {
        let directory = try temporaryConfigHome()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent(".claude.json")
        let reader = ClaudeAccountEmailFileReader(configDirectory: directory)

        // A fresh config home: the CLI hasn't written the file yet.
        #expect(reader.readAccountIdentity() == .absent)

        try Data("{ not json at all".utf8).write(to: file)
        #expect(reader.readAccountIdentity() == .unreadable)

        for contents in [
            #"{ "oauthAccount": { "emailAddress": "personal@example.com" } }"#,
            #"{ "oauthAccount": { "accountUuid": "not-a-uuid" } }"#,
            #"{ "oauthAccount": {} }"#,
            "{}",
        ] {
            try Data(contents.utf8).write(to: file)
            #expect(reader.readAccountIdentity() == .absent, "\(contents)")
        }
    }

    private func temporaryConfigHome() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pacemark-claude-account-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @Test func sameUpstreamLoginBadgesTheLaterRow() {
        let main = ProviderAccount.builtIn(for: .claude)
        let extra = ProviderAccount(id: AccountID("extra-1"), providerID: .claude, label: "New")
        let detector = ClaudeDuplicateLoginDetector(readIdentity: { _ in claudeID(sharedLoginUUID) })
        // Registry order decides the original: the earlier row keeps its plain
        // identity, the later duplicate carries the badge.
        #expect(detector.duplicateLabels(for: [main, extra]) == [extra.key: "Main"])
    }

    /// U10: the merged row already stands for the built-in it hides, so it is not badged
    /// "Same login as Main" naming a row that is not shown.
    @Test func aRowWhoseOnlyDuplicateIsMergedIntoItIsNotBadged() {
        let main = ProviderAccount.builtIn(for: .claude)
        let extra = ProviderAccount(id: AccountID("extra-1"), providerID: .claude, label: "New")
        let detector = ClaudeDuplicateLoginDetector(readIdentity: { _ in claudeID(sharedLoginUUID) })
        #expect(detector.duplicateLabels(for: [main, extra], mergedAway: [main.key: extra.key]).isEmpty)

        // A third shown row on the same login is still badged, naming the shown row.
        let third = ProviderAccount(id: AccountID("extra-2"), providerID: .claude, label: "Spare")
        #expect(
            detector.duplicateLabels(for: [main, extra, third], mergedAway: [main.key: extra.key])
                == [third.key: "New"]
        )
    }

    @Test func distinctLoginsProduceNoBadges() {
        let main = ProviderAccount.builtIn(for: .claude)
        let extra = ProviderAccount(id: AccountID("extra-1"), providerID: .claude, label: "New")
        let detector = ClaudeDuplicateLoginDetector(
            readIdentity: { claudeID($0 == .primary ? sharedLoginUUID : otherLoginUUID) }
        )
        #expect(detector.duplicateLabels(for: [main, extra]).isEmpty)
    }

    @Test func unreadableIdentityNeverBadges() {
        let main = ProviderAccount.builtIn(for: .claude)
        let extra = ProviderAccount(id: AccountID("extra-1"), providerID: .claude, label: "New")
        // A missing/unreadable `.claude.json` (signed out, fresh config home) must fail
        // safe to "no claim", never to "same account".
        let detector = ClaudeDuplicateLoginDetector(readIdentity: { _ in claudeID(nil) })
        #expect(detector.duplicateLabels(for: [main, extra]).isEmpty)
    }

    @Test func uuidComparisonIsCaseInsensitive() {
        let main = ProviderAccount.builtIn(for: .claude)
        let extra = ProviderAccount(id: AccountID("extra-1"), providerID: .claude, label: "New")
        let detector = ClaudeDuplicateLoginDetector(
            readIdentity: { claudeID($0 == .primary ? sharedLoginUUID.uppercased() : sharedLoginUUID) }
        )
        #expect(detector.duplicateLabels(for: [main, extra]) == [extra.key: "Main"])
    }

    @Test func onlyUUIDSyntacticIdentityCanBadgeARow() {
        let main = ProviderAccount.builtIn(for: .claude)
        let extra = ProviderAccount(id: AccountID("extra-1"), providerID: .claude, label: "New")

        #expect(
            ClaudeDuplicateLoginDetector(readIdentity: { _ in claudeID(sharedLoginUUID) })
                .duplicateLabels(for: [main, extra]) == [extra.key: "Main"]
        )
        // `.claude.json` is a local plaintext file: an empty or hand-edited
        // `accountUuid` must not let two unrelated homes match.
        for identity in ["", "   ", "same-account", "not-a-uuid", "11111111-2222-3333-4444"] {
            let detector = ClaudeDuplicateLoginDetector(readIdentity: { _ in claudeID(identity) })
            #expect(detector.duplicateLabels(for: [main, extra]).isEmpty)
        }
    }

    @Test func nonClaudeAccountsAreIgnored() {
        let codexMain = ProviderAccount.builtIn(for: .codex)
        let codexExtra = ProviderAccount(id: AccountID("extra-1"), providerID: .codex, label: "Work")
        let detector = ClaudeDuplicateLoginDetector(readIdentity: { _ in claudeID(sharedLoginUUID) })
        #expect(detector.duplicateLabels(for: [codexMain, codexExtra]).isEmpty)
    }

    @Test func threeWayDuplicatesAllPointAtTheFirstRow() {
        let main = ProviderAccount.builtIn(for: .claude)
        let second = ProviderAccount(id: AccountID("extra-1"), providerID: .claude, label: "New")
        let third = ProviderAccount(id: AccountID("extra-2"), providerID: .claude, label: "Newer")
        let detector = ClaudeDuplicateLoginDetector(readIdentity: { _ in claudeID(sharedLoginUUID) })
        #expect(detector.duplicateLabels(for: [main, second, third])
                == [second.key: "Main", third.key: "Main"])
    }
}

struct AccountEmailContinuityTests {
    private let key = AccountKey(providerID: .claude, accountID: .primary)
    private let capturedAt = Date(timeIntervalSince1970: 2_000_000)

    private func priorSnapshot() -> UsageSnapshot {
        UsageSnapshot(
            providerID: .claude,
            windows: [
                UsageWindow(
                    kind: .weekly,
                    utilization: 40,
                    resetsAt: Date(timeIntervalSince1970: 2_500_000),
                    resetLabel: "Resets Jul 2 at 10am"
                ),
            ],
            planLabel: "Max",
            accountEmail: "personal@example.com",
            capturedAt: capturedAt,
            freshness: .live
        )
    }

    @Test func staleMergePreservesLastKnownEmail() {
        let merged = UsageContinuityPolicy.mergedSnapshot(
            .stale(for: .claude, reason: .transient("Couldn’t reach Claude")),
            with: priorSnapshot(),
            at: capturedAt.addingTimeInterval(300)
        )

        #expect(merged.planLabel == "Max")
        #expect(merged.accountEmail == "personal@example.com")
        #expect(merged.windows.count == 1)
    }

    /// Pins the settled semantics: identity mirrors `planLabel` exactly, so a live
    /// capture is always authoritative — a nil email on a good capture clears the
    /// line (rather than carrying a possibly signed-out address forward), and a
    /// fresh email always replaces the prior one.
    @Test func liveCaptureIsAuthoritativeForEmail() {
        let liveWithNilEmail = UsageSnapshot(
            providerID: .claude,
            windows: priorSnapshot().windows,
            planLabel: "Max",
            accountEmail: nil,
            capturedAt: capturedAt.addingTimeInterval(300),
            freshness: .live
        )
        let mergedNil = UsageContinuityPolicy.mergedSnapshot(
            liveWithNilEmail, with: priorSnapshot(), at: capturedAt.addingTimeInterval(300)
        )
        #expect(mergedNil.accountEmail == nil)

        let liveWithNewEmail = UsageSnapshot(
            providerID: .claude,
            windows: priorSnapshot().windows,
            planLabel: "Max",
            accountEmail: "work@example.com",
            capturedAt: capturedAt.addingTimeInterval(300),
            freshness: .live
        )
        let mergedNew = UsageContinuityPolicy.mergedSnapshot(
            liveWithNewEmail, with: priorSnapshot(), at: capturedAt.addingTimeInterval(300)
        )
        #expect(mergedNew.accountEmail == "work@example.com")
    }

    @Test func markedStalePreservesEmail() {
        #expect(priorSnapshot().markedStale(.transient("retrying")).accountEmail == "personal@example.com")
    }

    @Test func launchRestorationPreservesEmail() {
        let restored = UsageContinuityPolicy.restoredSnapshot(
            priorSnapshot(),
            for: .claude,
            at: capturedAt.addingTimeInterval(600)
        )
        #expect(restored.accountEmail == "personal@example.com")
    }

    @Test func cacheRoundTripPreservesEmail() {
        let defaults = DemoMemoryDefaults()
        let cache = UsageContinuityCache(defaults: defaults)
        cache.save(priorSnapshot(), for: key)

        #expect(UsageContinuityCache(defaults: defaults).load()[key]?.accountEmail == "personal@example.com")
    }

}

// MARK: - Grok

/// A real-shaped `auth.json`: the official `grok` CLI keys each session record by
/// issuer + account uuid and writes `email` beside the token material. Addresses and
/// token values here are redacted placeholders.
/// A successful usage result for testing the provider’s account label.
private let grokBillingBody = Data("""
{"config":{"creditUsagePercent":12,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY",
"start":"2026-07-01T00:00:00Z","end":"2026-07-08T00:00:00Z"}},"subscriptionTier":"SuperGrok"}
""".utf8)

struct GrokAccountEmailTests {
    @Test func defaultInitializerHasNoAccountStatus() async {
        for accountID in [AccountID.primary, AccountID("grok-work")] {
            let provider = GrokProvider(
                source: MockGrokSource(result: .payload(grokBillingBody, transport: .stdio)),
                accountID: accountID,
                now: { Date(timeIntervalSince1970: 1_000_000) }
            )
            let snapshot = await provider.fetchSnapshot()
            #expect(snapshot.freshness == .live)
            #expect(snapshot.accountEmail == nil)
        }
    }

    @Test func providerPopulatesAccountEmailOnLiveSnapshots() async {
        let provider = GrokProvider(
            source: MockGrokSource(result: .payload(grokBillingBody, transport: .stdio)),
            accountStatus: StubGrokEmailSource(email: "personal@example.com"),
            now: { Date(timeIntervalSince1970: 1_000_000) }
        )
        let snapshot = await provider.fetchSnapshot()

        #expect(snapshot.freshness == .live)
        #expect(snapshot.accountEmail == "personal@example.com")
    }

    @Test func providerStillReportsUsageWhenTheEmailIsUnreadable() async {
        let provider = GrokProvider(
            source: MockGrokSource(result: .payload(grokBillingBody, transport: .stdio)),
            accountStatus: StubGrokEmailSource(email: nil),
            now: { Date(timeIntervalSince1970: 1_000_000) }
        )
        let snapshot = await provider.fetchSnapshot()

        #expect(snapshot.freshness == .live)
        #expect(snapshot.windows.count == 1)
        #expect(snapshot.accountEmail == nil)
    }

    @Test func failedFetchCarriesNoEmail() async {
        let provider = GrokProvider(
            source: MockGrokSource(result: .failure(.providerSetup(.grokTransientCapture))),
            accountStatus: StubGrokEmailSource(email: "personal@example.com")
        )
        #expect(await provider.fetchSnapshot().accountEmail == nil)
    }
}

// MARK: - Cursor

/// A real-shaped `cursor-agent status --format json` report, redacted. Only
/// `userInfo.email` is ever decoded.
private let cursorStatusFixture = """
{
  "status": "authenticated",
  "version": "2026.07.30-abcdef",
  "userInfo": {
    "email": "personal@example.com",
    "name": "Redacted"
  }
}
"""

struct CursorAccountEmailTests {
    private func usagePanel() throws -> String {
        let url = try #require(Bundle.module.url(forResource: "cursor-usage", withExtension: "txt"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test func decodesUserInfoEmail() {
        #expect(CursorStatusBlob.email(in: Data(cursorStatusFixture.utf8)) == "personal@example.com")
    }

    @Test func everyFailureShapeYieldsNil() {
        for json in [
            #"{ "status": "unauthenticated" }"#,                   // signed out: no userInfo
            #"{ "status": "authenticated", "userInfo": {} }"#,     // no email key
            #"{ "status": "authenticated", "userInfo": { "email": "  " } }"#,
            #"{ "status": "authenticated", "userInfo": { "email": 42 } }"#,
            #"{ "status": "authenticated", "userInfo": null }"#,
            "cursor-agent: command failed",                        // non-zero exit output
            "",                                                    // timeout / no output
        ] {
            #expect(CursorStatusBlob.email(in: Data(json.utf8)) == nil)
        }
    }

    @Test func probeReturnsNilWhenTheCLIIsMissing() async {
        let probe = CursorStatusEmailProbe(cursorPath: nil)
        #expect(await probe.readAccountEmail() == nil)

        let absent = CursorStatusEmailProbe(cursorPath: "/redacted/does-not-exist/cursor-agent")
        #expect(await absent.readAccountEmail() == nil)
    }

    @Test func probeRecoversWhenCursorAgentIsInstalledAfterProbeCreation() async {
        let executable = FileManager.default.temporaryDirectory
            .appendingPathComponent("pacemark-late-cursor-email-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: executable) }
        let path = MutableCursorEmailExecutablePath()
        let probe = CursorStatusEmailProbe(cursorPathResolver: { path.value }, timeout: 30)

        #expect(await probe.readAccountEmail() == nil)

        let script = """
        #!/bin/sh
        printf '%s' '{"userInfo":{"email":"personal@example.com"}}'
        """
        #expect(FileManager.default.createFile(
            atPath: executable.path,
            contents: Data(script.utf8),
            attributes: [.posixPermissions: 0o700]
        ))
        path.value = executable.path

        #expect(await probe.readAccountEmail() == "personal@example.com")
    }

    @Test func providerPopulatesAccountEmailOnLiveSnapshots() async throws {
        let provider = CursorProvider(
            source: StubCursorPanelSource(result: .panel(try usagePanel())),
            emailSource: StubCursorEmailSource(email: "personal@example.com"),
            now: { ISO8601DateFormatter().date(from: "2026-08-01T12:00:00Z")! }
        )
        let snapshot = await provider.fetchSnapshot()

        #expect(snapshot.freshness == .live)
        #expect(snapshot.accountEmail == "personal@example.com")
        // Default-login KTD13: one weak identity per reading, from the same status read.
        #expect(snapshot.identity == .known(AccountIdentity.cursor(email: "personal@example.com")!))
        #expect(await provider.fetchResult().discard == nil)
    }

    @Test func providerStillReportsUsageWhenTheEmailSourceFails() async throws {
        let provider = CursorProvider(
            source: StubCursorPanelSource(result: .panel(try usagePanel())),
            emailSource: StubCursorEmailSource(email: nil),
            now: { ISO8601DateFormatter().date(from: "2026-08-01T12:00:00Z")! }
        )
        let snapshot = await provider.fetchSnapshot()

        #expect(snapshot.freshness == .live)
        #expect(snapshot.windows.count == 2)
        #expect(snapshot.planLabel == "Pro+")
        #expect(snapshot.accountEmail == nil)
        // A missed status read is no evidence: never a refusal, never "no account".
        #expect(snapshot.identity == nil)
        #expect(await provider.fetchResult().discard == nil)
    }

    @Test func failedCaptureCarriesNoEmail() async {
        let provider = CursorProvider(
            source: StubCursorPanelSource(result: .loginRequired),
            emailSource: StubCursorEmailSource(email: "personal@example.com")
        )
        #expect(await provider.fetchSnapshot().accountEmail == nil)
    }

}

private final class MutableCursorEmailExecutablePath: @unchecked Sendable {
    private let lock = NSLock()
    private var path: String?

    var value: String? {
        get { lock.withLock { path } }
        set { lock.withLock { path = newValue } }
    }
}

// MARK: - Normalization

/// Same address, as each CLI happens to have stored it. `.claude.json` keeps the casing
/// the user typed at login; Codex's `id_token` claim arrives already lowercased. Before
/// normalization the Accounts pane showed "Person@example.com" for Claude next to
/// "person@example.com" for Codex.
private let mixedCaseAddress = "Person@Example.COM"
private let normalizedAddress = "person@example.com"

struct AccountEmailNormalizationTests {
    @Test func normalizationTrimsAndLowercases() {
        #expect(AccountEmail.normalized("  \(mixedCaseAddress) \n") == normalizedAddress)
        #expect(AccountEmail.normalized(normalizedAddress) == normalizedAddress)
    }

    @Test func nothingDisplayableYieldsNil() {
        #expect(AccountEmail.normalized(nil) == nil)
        #expect(AccountEmail.normalized("") == nil)
        #expect(AccountEmail.normalized("   ") == nil)
    }

    @Test func claudeAccountFileEmailIsNormalized() {
        let json = #"{ "oauthAccount": { "emailAddress": " \#(mixedCaseAddress) " } }"#
        #expect(ClaudeAccountBlob.email(in: Data(json.utf8)) == normalizedAddress)
    }

    @Test func cursorStatusEmailIsNormalized() {
        let json = #"{ "status": "authenticated", "userInfo": { "email": " \#(mixedCaseAddress) " } }"#
        #expect(CursorStatusBlob.email(in: Data(json.utf8)) == normalizedAddress)
    }
}

/// Injected Claude identity for snapshot tests.
private struct StubClaudeEmailSource: ClaudeAccountEmailReading {
    let email: String?
    func readAccountEmail() -> String? { email }

    func readAccountIdentity() -> AccountIdentityRead {
        guard let email,
              let identity = AccountIdentity.claude(
                  accountUUID: "00000000-0000-4000-8000-000000000001",
                  organizationUUID: nil
              )
        else { return .absent }
        return .identity(identity, email: email)
    }
}

private struct StubGrokEmailSource: GrokAccountStatusReading {
    let email: String?
    func readAccountStatus() async -> GrokAccountStatus { .signedIn(email: email) }
}

/// Cursor email-source double — keeps the provider tests off the real `cursor-agent`.
private struct StubCursorEmailSource: CursorAccountEmailReading {
    let email: String?
    func readAccountEmail() async -> String? { email }
}

private struct StubCursorPanelSource: CursorUsageSource {
    let result: CursorPanelResult
    func capturePanel() async -> CursorPanelResult { result }
}
