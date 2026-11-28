import Foundation
import Testing
@testable import PacemarkCore

/// P3/P4 R1 (ownership) and R13.1 (recording) through the real store: a series follows the
/// account behind a row across default-login changes, crashes, relaunches, the KTD11 merge
/// and removal, and is written only from accepted live merges.
@MainActor
struct UsageHistoryOwnershipTests {
    let a = "acct-a"
    let b = "acct-b"
    var extraKey: AccountKey { AccountKey(providerID: .codex, accountID: AccountID("account 2")) }

    func tenths(_ series: HistorySeries?) -> [UInt16] { series?.tail.map(\.tenths) ?? [] }

    // MARK: What is recorded

    @Test func onlyAcceptedLiveMergesRecordAndOnlyTheirLiveWindows() async {
        let rig = DefaultLoginRig()
        await rig.read(rig.reading(a, weeklyUsed: 10))
        #expect(tenths(rig.series()) == [100])
        #expect(tenths(rig.series(window: "fiveHour")) == [990])

        // A failed poll keeps the windows on screen and records nothing.
        rig.advance(300)
        await rig.read(rig.blip)
        #expect(rig.series()?.tail.first?.livePolls == 1)
        rig.advance(300)
        await rig.read(rig.signedOut)
        #expect(rig.series()?.tail.first?.livePolls == 1)

        // A live snapshot's retained stale window is not recorded.
        rig.advance(300)
        var mixed = rig.reading(a, weeklyUsed: 11)
        mixed = mixed.replacingWindows(mixed.windows + [
            UsageWindow(kind: .other("Spare 5h"), utilization: 4, resetsAt: DefaultLoginRig.start.addingTimeInterval(3_600),
                        freshness: .stale(observedAt: DefaultLoginRig.start)),
        ])
        await rig.read(mixed)
        #expect(rig.history.series(owner: rig.store.historyOwner(for: rig.key)!, windowID: "other:Spare 5h") == nil)
        #expect(tenths(rig.series()).last == 110)
    }

    @Test func aLaunchRestoreRecordsNothing() async {
        let rig = DefaultLoginRig()
        await rig.read(rig.reading(a, weeklyUsed: 10))
        await rig.relaunch()
        // The restored row is on screen as last known; history has not moved.
        #expect(rig.snapshot.windows.isEmpty == false)
        #expect(rig.series()?.tail.first?.livePolls == 1)
    }

    @Test func aCapabilityFailureRecordsNothing() async {
        let clock = MutableDateSource(DefaultLoginRig.start)
        let provider = CapabilityFailingProvider()
        let history = UsageHistoryStore(persistence: InMemoryUsageHistoryPersistence(), now: clock.now)
        let store = UsageStore(providers: [provider], preferences: Preferences(defaults: DemoMemoryDefaults()),
                               usageHistory: history, now: clock.now)
        await store.refreshAll()
        #expect(history.state.series.isEmpty)
    }

    @Test func storesWithoutAHistoryRecordNothing() async {
        let store = UsageStore(providers: [CapabilityFailingProvider()], preferences: Preferences(defaults: DemoMemoryDefaults()))
        #expect(!store.keepsUsageHistory)
        _ = await store.forgetUsageHistory()
        store.systemDidWake()
    }

    /// R1: OpenCode and Antigravity report no identity and are recorded under their key.
    @Test(arguments: [ProviderID.opencode, .antigravity])
    func providersWithoutIdentityRecordUnderTheirAccountKey(_ providerID: ProviderID) async {
        let clock = MutableDateSource(DefaultLoginRig.start)
        let provider = NoIdentityStubProvider(id: providerID, snapshot: .live(providerID, windows: [
            UsageWindow(kind: .weekly, utilization: 30, resetsAt: DefaultLoginRig.start.addingTimeInterval(86_400)),
        ], at: DefaultLoginRig.start))
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        if let surface = UsageSurface.subscription(for: providerID) { preferences.setSurfaceEnabled(true, for: surface) }
        let history = UsageHistoryStore(persistence: InMemoryUsageHistoryPersistence(), now: clock.now)
        let store = UsageStore(providers: [provider], preferences: preferences,
                               defaultLoginRecords: DemoDefaultLoginRecordStore(), usageHistory: history, now: clock.now)
        await store.refreshAll()
        let key = AccountKey(providerID: providerID, accountID: .primary)
        #expect(history.series(owner: .accountKey(key), windowID: "weekly")?.tail.map(\.tenths) == [300])
        #expect(store.defaultLoginState?.slot(for: key) == nil)
    }

    /// M7: windows are recorded before any display filter: Antigravity's other-model pool with
    /// its toggle off, and Codex's Spark counters, are kept.
    @Test func windowsAreRecordedBeforeDisplayFiltering() async {
        let clock = MutableDateSource(DefaultLoginRig.start)
        let reset = DefaultLoginRig.start.addingTimeInterval(3_600)
        let provider = NoIdentityStubProvider(id: .antigravity, snapshot: .live(.antigravity, windows: [
            UsageWindow(kind: AntigravityProvider.windowKind(.gemini, .fiveHour), utilization: 20, resetsAt: reset),
            UsageWindow(kind: AntigravityProvider.windowKind(.claudeAndGPT, .fiveHour), utilization: 30, resetsAt: reset),
        ], at: DefaultLoginRig.start))
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.setSurfaceEnabled(true, for: UsageSurface.subscription(for: .antigravity)!)
        preferences.showsAntigravityOtherModels = false
        let history = UsageHistoryStore(persistence: InMemoryUsageHistoryPersistence(), now: clock.now)
        let store = UsageStore(providers: [provider], preferences: preferences,
                               defaultLoginRecords: DemoDefaultLoginRecordStore(), usageHistory: history, now: clock.now)
        await store.refreshAll()
        #expect(!store.showsAntigravityOtherModels)
        let key = AccountKey(providerID: .antigravity, accountID: .primary)
        #expect(history.series(owner: .accountKey(key)).count == 2)

        let rig = DefaultLoginRig()
        var reading = rig.reading(a, weeklyUsed: 10)
        reading = reading.replacingWindows(reading.windows + [
            UsageWindow(kind: .other("GPT-5-Codex-Spark 5h"), utilization: 4, resetsAt: DefaultLoginRig.start.addingTimeInterval(3_600)),
        ])
        await rig.read(reading)
        #expect(rig.series(window: "other:GPT-5-Codex-Spark 5h") != nil)
    }

    // MARK: Default-login changes

    /// R1 test: A → B → A on the built-in row.
    @Test func aToBToAKeepsEachAccountsOwnSeries() async {
        let rig = DefaultLoginRig()
        await rig.read(rig.reading(a, weeklyUsed: 10))
        rig.advance(300)
        await rig.read(rig.reading(a, weeklyUsed: 12))
        let ownerA = rig.store.historyOwner(for: rig.key)

        rig.advance(300)
        await rig.read(rig.reading(b, weeklyUsed: 50))
        let ownerB = rig.store.historyOwner(for: rig.key)
        #expect(ownerB != ownerA)
        #expect(tenths(rig.series()) == [500])
        // A is remembered with its owner parked beside its reminders.
        #expect(rig.rows.first?.reminders.historyOwner == ownerA)
        #expect(tenths(rig.history.series(owner: ownerA!, windowID: "weekly")) == [100, 120])

        rig.advance(300)
        await rig.read(rig.reading(a, weeklyUsed: 13))
        #expect(rig.store.historyOwner(for: rig.key) == ownerA)
        #expect(tenths(rig.series()) == [100, 120, 130])
        // B is remembered now, with its own series.
        #expect(rig.state.remembered.first { $0.identity == rig.identity(b) }?.reminders.historyOwner == ownerB)
        #expect(tenths(rig.history.series(owner: ownerB!, windowID: "weekly")) == [500])
    }

    /// R1 test: another digest version means "adopt again", never another account.
    @Test func aDigestVersionReadoptionKeepsTheOwner() async {
        let rig = DefaultLoginRig()
        await rig.read(rig.reading(a, weeklyUsed: 10))
        let owner = rig.store.historyOwner(for: rig.key)
        let identity = rig.identity(a)
        let readopted = AccountIdentity(providerID: .codex, strength: .strong, digest: "re-\(identity.digest)",
                                        digestVersion: identity.digestVersion + 1)
        rig.advance(300)
        await rig.read(rig.reading(a, weeklyUsed: 11, identity: .some(.known(readopted))))
        #expect(rig.slot?.binding == readopted)
        #expect(rig.store.historyOwner(for: rig.key) == owner)
        #expect(tenths(rig.series()) == [100, 110])
    }

    /// A4: a reading nobody can name is not recorded at all, and the login comes back whole.
    @Test func aDetachedReadingIsNotRecordedAndTheLoginComesBackWhole() async {
        let rig = DefaultLoginRig()
        await rig.read(rig.reading(a, weeklyUsed: 10))
        let ownerA = rig.store.historyOwner(for: rig.key)
        let before = rig.history.state.owners
        rig.advance(300)
        await rig.read(rig.reading(nil, weeklyUsed: 70))
        #expect(rig.slot?.phase == .detached)
        #expect(rig.history.state.owners == before)
        #expect(!rig.history.state.series.values.flatMap(\.tail).contains { $0.tenths == 700 })
        rig.advance(300)
        await rig.read(rig.reading(a, weeklyUsed: 11))
        #expect(rig.store.historyOwner(for: rig.key) == ownerA)
        #expect(tenths(rig.series()) == [100, 110])
    }

    /// R1 test: a crash after any step of the change record order (commit with the pending
    /// mirror, registry label, reminder entries, continuity record) leaves the history owned
    /// correctly at the next launch.
    @Test(arguments: 1...4) func aCrashAfterAnyStepOfAChangeKeepsHistoryOwnership(step: Int) async {
        let rig = DefaultLoginRig()
        await rig.read(rig.reading(a, weeklyUsed: 10))
        rig.store.renameAccount(rig.key, to: "Work")
        let ownerA = rig.store.historyOwner(for: rig.key)
        await rig.history.flushAndWait()

        var state = rig.state
        _ = DefaultLoginTransition.apply(
            DefaultLoginReading(rig.reading(b))!,
            for: rig.key,
            context: DefaultLoginSlotContext(
                isBuiltIn: true, label: "Work", defaultLabel: "Main", snapshot: rig.snapshot,
                reminders: ParkedReminders(useItUp: rig.ledger.entries(), bankedBaseline: nil, bankedAcknowledged: nil),
                launchSnapshot: nil, otherReaders: []
            ),
            to: &state
        )
        // Step 1: the single record commit carries the new owner and A's parked one.
        rig.records.write(DefaultLoginRecordsCodec.encode(state)!)
        if step >= 2 { rig.registry.renameAccount(rig.key, to: "Main") }
        if step >= 3 { rig.ledger.purge(for: rig.key) }
        if step >= 4 { rig.continuity.remove(for: rig.key) }

        rig.launch()

        let ownerB = rig.store.historyOwner(for: rig.key)
        #expect(ownerB != nil)
        #expect(ownerB != ownerA)
        #expect(rig.rows.first?.reminders.historyOwner == ownerA)
        #expect(tenths(rig.history.series(owner: ownerA!, windowID: "weekly")) == [100])
        rig.advance(300)
        await rig.read(rig.reading(b, weeklyUsed: 40))
        #expect(rig.store.historyOwner(for: rig.key) == ownerB)
        #expect(tenths(rig.series()) == [400])
        #expect(tenths(rig.history.series(owner: ownerA!, windowID: "weekly")) == [100])
    }

    /// A crash before the commit: nothing changed, so the readings stay A's.
    @Test func aCrashBeforeTheCommitChangesNothing() async {
        let rig = DefaultLoginRig()
        await rig.read(rig.reading(a, weeklyUsed: 10))
        let ownerA = rig.store.historyOwner(for: rig.key)
        await rig.relaunch()
        #expect(rig.store.historyOwner(for: rig.key) == ownerA)
        rig.advance(300)
        await rig.read(rig.reading(a, weeklyUsed: 11))
        #expect(tenths(rig.series()) == [100, 110])
    }

    /// R1 test: records written before this build have no owner fields; they decode and the
    /// next reading gets an owner.
    @Test func oldRecordsWithoutHistoryFieldsDecodeAndGetAnOwner() async throws {
        let rig = DefaultLoginRig()
        await rig.read(rig.reading(a, weeklyUsed: 10))
        rig.advance(300)
        await rig.read(rig.reading(b, weeklyUsed: 50))
        let data = try #require(rig.records.read())
        var json = try #require(String(data: data, encoding: .utf8))
        json = json.replacingOccurrences(of: #","historyOwner":"[^"]*""#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #""historyOwner":"[^"]*","#, with: "", options: .regularExpression)
        #expect(!json.contains("historyOwner"))
        rig.records.write(Data(json.utf8))
        await rig.history.flushAndWait()

        rig.launch()
        #expect(rig.slot?.historyOwner == nil)
        #expect(rig.rows.first?.reminders.historyOwner == nil)
        rig.advance(300)
        await rig.read(rig.reading(b, weeklyUsed: 51))
        let minted = try #require(rig.slot?.historyOwner)
        #expect(tenths(rig.history.series(owner: minted, windowID: "weekly")) == [510])
        // A's parked owner was lost with the old record, so A's series is orphaned and dropped.
        #expect(rig.history.state.owners == [minted])

        let decoded = try JSONDecoder().decode(ParkedReminders.self, from: Data(#"{"useItUp":[],"bankedBaseline":3}"#.utf8))
        #expect(decoded.historyOwner == nil)
        #expect(decoded.bankedBaseline == 3)
    }

    /// R1: two visible rows reading the same account stay two series.
    @Test func twoVisibleRowsWithTheSameDigestStayTwoSeries() async {
        let rig = DefaultLoginRig(extraLabels: ["One", "Two"])
        let one = AccountKey(providerID: .codex, accountID: AccountID("one"))
        let two = AccountKey(providerID: .codex, accountID: AccountID("two"))
        rig.extras[0].set(rig.reading("shared", weeklyUsed: 20))
        rig.extras[1].set(rig.reading("shared", weeklyUsed: 21))
        await rig.read(rig.reading(a, weeklyUsed: 10))
        #expect(rig.store.displayAccounts(for: .codex).count == 3)
        let ownerOne = rig.store.historyOwner(for: one)
        let ownerTwo = rig.store.historyOwner(for: two)
        #expect(ownerOne != ownerTwo)
        #expect(tenths(rig.series(one)) == [200])
        #expect(tenths(rig.series(two)) == [210])
    }

    /// KTD3: an extra that reads another account starts a new series; the old one goes.
    @Test func anExtraThatChangesAccountDropsItsPreviousSeries() async {
        let rig = DefaultLoginRig(extraLabels: ["One"])
        let one = AccountKey(providerID: .codex, accountID: AccountID("one"))
        rig.extras[0].set(rig.reading("x", weeklyUsed: 20))
        await rig.read(rig.reading(a, weeklyUsed: 10))
        let before = rig.store.historyOwner(for: one)
        rig.extras[0].set(rig.reading("y", weeklyUsed: 30))
        rig.advance(300)
        await rig.read(rig.reading(a, weeklyUsed: 11))
        #expect(rig.store.historyOwner(for: one) != before)
        #expect(tenths(rig.series(one)) == [300])
        #expect(!rig.history.state.owners.contains(before!))
    }

    // MARK: Removal and reset

    @Test func theResetBoundaryPurgesTheRowsHistory() async {
        let rig = DefaultLoginRig()
        await rig.read(rig.reading(a, weeklyUsed: 10))
        let owner = rig.store.historyOwner(for: rig.key)!
        rig.store.invalidateUsageForAccountReset(rig.key)
        #expect(rig.history.series(owner: owner).isEmpty)
        rig.advance(300)
        await rig.read(rig.reading(a, weeklyUsed: 11))
        #expect(rig.store.historyOwner(for: rig.key) != owner)
        #expect(tenths(rig.series()) == [110])
    }

    @Test func removingAnExtraPurgesItsHistory() async {
        let rig = DefaultLoginRig(extraLabels: ["One"])
        let one = AccountKey(providerID: .codex, accountID: AccountID("one"))
        rig.extras[0].set(rig.reading("x", weeklyUsed: 20))
        await rig.read(rig.reading(a, weeklyUsed: 10))
        let owner = rig.store.historyOwner(for: one)!
        #expect(await rig.store.removeAccount(one) == .removed)
        #expect(rig.history.series(owner: owner).isEmpty)
        #expect(!tenths(rig.series()).isEmpty)
    }

    // MARK: KTD11 one-row merge

    /// Merge begins: the shown extra takes the built-in's series (hidden → shown).
    @Test func theMergeBeginningHandsTheBuiltInsSeriesToTheShownRow() async {
        let rig = DefaultLoginRig(extraLabels: ["Account 2"])
        rig.extras[0].set(rig.signedOut)
        await rig.read(rig.reading("gmail", weeklyUsed: 30))
        rig.advance(300)
        await rig.read(rig.reading("gmail", weeklyUsed: 31))
        #expect(tenths(rig.series()) == [300, 310])

        rig.extras[0].set(rig.reading("gmail", weeklyUsed: 32))
        rig.advance(300)
        await rig.read(rig.reading("gmail", weeklyUsed: 32))
        #expect(rig.store.displayProjection(for: .codex).mergeMap == [rig.key: extraKey])
        #expect(tenths(rig.series(extraKey)) == [300, 310, 320])
        #expect(rig.store.historyOwner(for: extraKey) != rig.store.historyOwner(for: rig.key))
    }

    /// While merged, only the shown row records; merge ends: the built-in takes the series.
    @Test func theMergeEndingHandsTheShownRowsSeriesBack() async {
        let rig = DefaultLoginRig(extraLabels: ["Account 2"])
        rig.extras[0].set(rig.reading("gmail", weeklyUsed: 30))
        await rig.read(rig.reading("gmail", weeklyUsed: 30))
        #expect(rig.store.displayProjection(for: .codex).mergeMap == [rig.key: extraKey])
        let builtIn = tenths(rig.series())
        for used in [31.0, 33] {
            rig.advance(300)
            rig.extras[0].set(rig.reading("gmail", weeklyUsed: used))
            await rig.read(rig.reading("gmail", weeklyUsed: used))
        }
        // Merged away: the built-in recorded nothing while merged.
        #expect(tenths(rig.series()) == builtIn)
        #expect(tenths(rig.series(extraKey)).suffix(2) == [310, 330])

        rig.extras[0].set(rig.signedOut)
        rig.advance(300)
        await rig.read(rig.reading("gmail", weeklyUsed: 34))
        #expect(rig.store.displayProjection(for: .codex).mergeMap.isEmpty)
        // The built-in merged first in that poll, still hidden, so its reading was not
        // recorded; the extra's sign-out ended the merge and handed the series back.
        #expect(tenths(rig.series()).suffix(2) == [310, 330])
        rig.advance(300)
        await rig.read(rig.reading("gmail", weeklyUsed: 35))
        #expect(tenths(rig.series()).suffix(3) == [310, 330, 350])
    }

    /// R1: removing the shown extra must not purge the history the hidden built-in reads too.
    @Test func removingTheShownExtraKeepsTheHiddenBuiltInsHistory() async {
        let rig = DefaultLoginRig(extraLabels: ["Account 2"])
        rig.extras[0].set(rig.reading("gmail", weeklyUsed: 30))
        await rig.read(rig.reading("gmail", weeklyUsed: 30))
        for used in [31.0, 33] {
            rig.advance(300)
            rig.extras[0].set(rig.reading("gmail", weeklyUsed: used))
            await rig.read(rig.reading("gmail", weeklyUsed: used))
        }
        let shownOwner = rig.store.historyOwner(for: extraKey)!
        #expect(await rig.store.removeAccount(extraKey) == .removed)
        #expect(rig.history.series(owner: shownOwner).isEmpty)
        #expect(tenths(rig.series()).suffix(2) == [310, 330])
        rig.advance(300)
        await rig.read(rig.reading("gmail", weeklyUsed: 34))
        #expect(tenths(rig.series()).suffix(3) == [310, 330, 340])
    }

    // MARK: Fix round 1 (A2–A5)

    /// A2: an external login switch on the shown extra while merged must not take the
    /// readings it recorded for the shared login with it: the built-in keeps 30 → 37 → 41%.
    @Test func aLoginSwitchOnTheShownExtraKeepsItsReadingsOnTheBuiltIn() async {
        let rig = DefaultLoginRig(extraLabels: ["Account 2"])
        rig.extras[0].set(rig.reading("gmail", weeklyUsed: 30))
        await rig.read(rig.reading("gmail", weeklyUsed: 30))
        #expect(rig.store.displayProjection(for: .codex).mergeMap == [rig.key: extraKey])
        for used in [37.0, 41] {
            rig.advance(300)
            rig.extras[0].set(rig.reading("gmail", weeklyUsed: used))
            await rig.read(rig.reading("gmail", weeklyUsed: used))
        }
        #expect(tenths(rig.series(extraKey)).suffix(3) == [300, 370, 410])

        rig.advance(300)
        rig.extras[0].set(rig.reading("elsewhere", weeklyUsed: 5))
        // The built-in merges first, still hidden, so its 42% is not recorded; then the
        // extra's switch ends the merge and hands its readings back. Ordered, not raced.
        await rig.read(rig.reading("gmail", weeklyUsed: 42), inOrder: [rig.key, extraKey])
        #expect(rig.store.displayProjection(for: .codex).mergeMap.isEmpty)
        #expect(tenths(rig.series()).suffix(3) == [300, 370, 410])
        rig.advance(300)
        await rig.read(rig.reading("gmail", weeklyUsed: 43))
        #expect(tenths(rig.series()).suffix(4) == [300, 370, 410, 430])
        #expect(tenths(rig.series(extraKey)) == [50])
    }

    /// A2: removing a borrowed shown extra ends the merge first, exactly like an owned one.
    @Test func removingABorrowedShownExtraKeepsTheHiddenBuiltInsHistory() async {
        let rig = DefaultLoginRig(extraLabels: ["Borrowed"], borrowedExtras: true)
        let borrowed = rig.extras[0].accountKey
        rig.extras[0].set(rig.reading("gmail", weeklyUsed: 30))
        await rig.read(rig.reading("gmail", weeklyUsed: 30))
        #expect(rig.store.displayProjection(for: .codex).mergeMap == [rig.key: borrowed])
        for used in [31.0, 33] {
            rig.advance(300)
            rig.extras[0].set(rig.reading("gmail", weeklyUsed: used))
            await rig.read(rig.reading("gmail", weeklyUsed: used))
        }
        let shownOwner = rig.store.historyOwner(for: borrowed)!
        #expect(await rig.store.removeAccount(borrowed) == .removed)
        #expect(rig.history.series(owner: shownOwner).isEmpty)
        #expect(tenths(rig.series()).suffix(2) == [310, 330])
    }

    /// A3: the exact crash point. A → B → A with A's history on disk; the app stops after the
    /// commit that clears the pending mirror and before A's fresh continuity record is saved.
    @Test func aCrashAfterThePendingMirrorIsClearedKeepsTheReturningLoginsHistory() async throws {
        let journal = JournalingRecordStore(rig: nil)
        let rig = DefaultLoginRig()
        journal.base = rig.records
        rig.launch(recordStore: journal)
        await rig.read(rig.reading(a, weeklyUsed: 10))
        rig.advance(300)
        await rig.read(rig.reading(b, weeklyUsed: 50))
        let ownerA = try #require(rig.rows.first?.reminders.historyOwner)
        await rig.history.flushAndWait()

        journal.writes = []
        rig.advance(300)
        await rig.read(rig.reading(a, weeklyUsed: 11))
        await rig.history.flushAndWait()
        // The write right after the one that carried A's pending mirror is the clear commit.
        let states = journal.writes.compactMap(DefaultLoginRecordsCodec.decode)
        let pendingIndex = try #require(states.firstIndex { $0.slot(for: rig.key)?.pendingMirror != nil })
        let cleared = states[pendingIndex + 1]
        #expect(cleared.slot(for: rig.key)?.pendingMirror == nil)
        #expect(cleared.slot(for: rig.key)?.continuityRemoved == true)

        // Crash there: records as of the clear commit, no continuity record for A yet.
        rig.records.write(DefaultLoginRecordsCodec.encode(cleared)!)
        rig.continuity.remove(for: rig.key)
        rig.launch()
        #expect(rig.store.historyOwner(for: rig.key) == ownerA)
        #expect(tenths(rig.history.series(owner: ownerA, windowID: "weekly")) == [100, 110])
        rig.advance(300)
        await rig.read(rig.reading(a, weeklyUsed: 12))
        #expect(tenths(rig.series()) == [100, 110, 120])
    }

    /// A4: after a login change, a reading with no identity evidence is not recorded under
    /// the login the slot was bound to.
    @Test func aReadingWithNoIdentityAfterALoginChangeIsNotRecordedUnderTheOldLogin() async {
        let rig = DefaultLoginRig()
        await rig.read(rig.reading(a, weeklyUsed: 10))
        let ownerA = rig.store.historyOwner(for: rig.key)!
        rig.advance(300)
        await rig.read(rig.reading(b, weeklyUsed: 50, identity: .some(nil)))
        rig.advance(300)
        await rig.read(rig.reading(b, weeklyUsed: 51, identity: .some(.unreadable)))
        #expect(tenths(rig.history.series(owner: ownerA, windowID: "weekly")) == [100])
        rig.advance(300)
        await rig.read(rig.reading(b, weeklyUsed: 52))
        #expect(tenths(rig.series()) == [520])
        #expect(tenths(rig.history.series(owner: ownerA, windowID: "weekly")) == [100])
    }

    /// A4: a login's first binding does not adopt anything recorded before it.
    @Test func aFirstBindingStartsFresh() async {
        let rig = DefaultLoginRig()
        await rig.read(rig.reading(nil, weeklyUsed: 70, identity: .some(nil)))
        #expect(rig.history.state.series.isEmpty)
        rig.advance(300)
        await rig.read(rig.reading(a, weeklyUsed: 71))
        #expect(tenths(rig.series()) == [710])
        #expect(rig.store.historyOwner(for: rig.key) != .accountKey(rig.key))
    }

    /// A5: removing a remembered login removes its history; label and reminders stay.
    @Test func removingARememberedLoginPurgesItsHistory() async throws {
        let rig = DefaultLoginRig()
        await rig.read(rig.reading(a, weeklyUsed: 10))
        rig.store.renameAccount(rig.key, to: "Work")
        rig.advance(300)
        await rig.read(rig.reading(b, weeklyUsed: 50))
        let remembered = try #require(rig.rows.first)
        let ownerA = try #require(remembered.reminders.historyOwner)
        #expect(rig.store.removeRememberedAccount(remembered.key))
        #expect(rig.history.series(owner: ownerA).isEmpty)
        #expect(rig.state.remembered.first { $0.id == remembered.id }?.label == "Work")
        await rig.relaunch()
        rig.advance(300)
        await rig.read(rig.reading(a, weeklyUsed: 12))
        #expect(rig.label == "Work")
        #expect(tenths(rig.series()) == [120])
        #expect(rig.store.historyOwner(for: rig.key) != ownerA)
    }

    // MARK: Forget History

    @Test func forgetHistoryThroughTheStoreErasesEverySeries() async {
        let rig = DefaultLoginRig()
        await rig.read(rig.reading(a, weeklyUsed: 10))
        _ = await rig.store.forgetUsageHistory()
        #expect(rig.history.state.series.isEmpty)
        await rig.relaunch()
        #expect(rig.history.state.series.isEmpty)
        rig.advance(300)
        await rig.read(rig.reading(a, weeklyUsed: 11))
        #expect(tenths(rig.series()) == [110])
    }

    @Test func aWakeThroughTheStoreBreaksTheNextReading() async {
        let rig = DefaultLoginRig()
        await rig.read(rig.reading(a, weeklyUsed: 10))
        rig.advance(120)
        rig.store.systemDidWake()
        rig.advance(120)
        await rig.read(rig.reading(a, weeklyUsed: 10))
        #expect(rig.series()?.tail.map(\.afterGap) == [false, true])
    }
}

/// A provider that, like OpenCode and Antigravity, cannot name the login behind a reading.
private struct NoIdentityStubProvider: UsageProvider {
    let id: ProviderID
    let snapshot: UsageSnapshot
    var displayName: String { id.displayName }
    var reportsAccountIdentity: Bool { false }
    func fetchSnapshot() async -> UsageSnapshot { snapshot }
}

/// Records every envelope the store commits, so a test can restore the one at a crash point.
final class JournalingRecordStore: DefaultLoginRecordStoring, @unchecked Sendable {
    var base: (any DefaultLoginRecordStoring)?
    var writes: [Data] = []
    init(rig: DefaultLoginRig?) { base = nil }
    func read() -> Data? { base?.read() }
    func write(_ data: Data) {
        writes.append(data)
        base?.write(data)
    }
}

private struct CapabilityFailingProvider: UsageProvider {
    let id = ProviderID.claude
    let displayName = "Claude"
    var reportsProviderCapability: Bool { true }
    func fetchSnapshot() async -> UsageSnapshot { Self.reading }
    func fetchResult() async -> UsageProviderFetchResult {
        UsageProviderFetchResult(snapshot: Self.reading, capability: .inconclusive(.shellTimeout))
    }
    private static let reading = UsageSnapshot.live(.claude, windows: [
        UsageWindow(kind: .weekly, utilization: 10, resetsAt: Date(timeIntervalSince1970: 1_790_442_000)),
    ], at: Date(timeIntervalSince1970: 1_790_355_600))
}
