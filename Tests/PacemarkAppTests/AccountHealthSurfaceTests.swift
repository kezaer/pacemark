#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import Foundation
import Testing
@testable import Pacemark
@testable import PacemarkCore

@MainActor
@Suite(.sharedAppState)
struct AccountHealthSurfaceTests {
    private let now = DemoFixture.now

    @Test func accountsColumnsFitTheirWidestSingleLineLabels() throws {
        let columns = AccountsSettingsMetrics.widths().columns(scale: 1)
        let plan = columns.resolve(width: columns.minimumWidth(for: .inline))
        let source = try #require(plan[.source]).width
        let lastRead = try #require(plan[.lastRead]).width
        let headingFont = NSFont.monospacedDigitSystemFont(ofSize: PDS.Typography.secondarySize, weight: .semibold)
        let actionFont = NSFont.systemFont(ofSize: PDS.SetupChip.fontSize, weight: .semibold)
        let chipFont = NSFont.monospacedDigitSystemFont(ofSize: PDS.Typography.smallControlSize, weight: .semibold)
        func width(_ label: String, in font: NSFont) -> CGFloat {
            ceil((label as NSString).size(withAttributes: [.font: font]).width)
        }

        let sourcePadding = 2 * PDS.SetupChip.smallHorizontalPadding
        for label in ["T3 Code + CLI", "Separate + CLI", "\(AccountRegistry.testedEnvelope) sources"] {
            #expect(width(label, in: actionFont) + sourcePadding <= source)
        }
        #expect(width("Source and plan", in: headingFont) <= source)

        let noPlan = try #require(UsageSnapshot.PlanStatus.noActivePlan.recoveryPresentation(for: .opencode))
        let lastReadStatuses: [AccountHealth] = [
            .transientStale(.transient("Offline")), .signedOut(.notLoggedIn("Sign in")),
            .needsAction(.reading(.scopeDenied("Usage access denied"))),
            .planStatus(noPlan),
        ]
        for status in lastReadStatuses {
            #expect(status.showsLastReadStatus)
            #expect(width(status.shortLabel, in: chipFont) + 2 * PDS.Space.xs <= lastRead)
        }
        #expect(width("Last read", in: headingFont) <= lastRead)
    }

    @Test(arguments: DemoFixture.registeredProviderOrder, [DisplayAccountKind.engine, .remembered])
    func allProviderOutcomesReachLedgerAccountsAndMenuBar(provider: ProviderID, kind: DisplayAccountKind) async throws {
        let fixture = DemoFixture.multiFixture(for: .loading)
        let client = try #require(fixture.providers.first { $0.id == provider })
        let original = await client.fetchSnapshot()
        let windows = original.windows.isEmpty ? [weekly] : original.windows
        let preferences = preferences(for: provider)
        let store = UsageStore(providers: [client], preferences: preferences)
        let rememberedKey = AccountKey(providerID: provider, accountID: AccountID("remembered"))
        if kind == .remembered {
            store.rememberedAccountRows[provider] = [
                .init(id: rememberedKey.accountID, providerID: provider, label: "Remembered",
                      email: nil, snapshot: original, lastReadAt: now, isHidden: false)
            ]
        }
        let failures: [FailureReason] = [
            .transient("Offline"), .needsReauth("Sign in again"), .scopeDenied("Usage access denied"),
            .decode("Unreadable response"), .notLoggedIn("Sign in to begin"),
        ] + ProviderSetupOutcome.allCases.map(FailureReason.providerSetup)

        for freshness in [Freshness.live, .pending] + failures.map(Freshness.stale) {
            let snapshot = UsageSnapshot(providerID: provider, windows: freshness == .pending ? [] : windows,
                                         planLabel: nil, capturedAt: now, freshness: freshness)
            let row = try #require(store.displayAccounts(for: provider).first { $0.kind == kind })
            if kind == .remembered {
                store.rememberedDisplaySnapshots[rememberedKey] = snapshot
            } else {
                store.snapshots[row.key] = snapshot
            }

            let (ledger, status, text) = try presentations(for: row, in: store)
            let detail = Comment(rawValue: "\(provider.raw), \(kind), \(freshness)")
            #expect(ledger.health == status.health, detail)
            #expect(ledger.showsStaleBadge == (status.health.shortLabel == "Stale"), detail)
            if row.isRemembered {
                #expect(status.health == .remembered, detail)
                #expect(text == nil, detail)
                #expect(!store.menuBarMeters(at: now).contains { $0.sourceAccountKey == row.key }, detail)
                #expect(!store.popoverMeter(for: row, at: now).isLiveReading, detail)
            } else {
                let meter = try #require(store.menuBarMeters(at: now).first { $0.sourceAccountKey == row.key })
                #expect(meter.health == status.health, detail)
                #expect(meter.summary.needsAttention == ledger.needsSetupAttention, detail)
                if status.health.confirmsSignOut {
                    #expect(text == status.health.sentence(for: provider), detail)
                    #expect(meter.accessibilityReading?.contains("signed out") == true, detail)
                    #expect(!meter.isLiveReading, detail)
                    if meter.fill != nil {
                        #expect(meter.accessibilityReading?.contains("last reading,") == true, detail)
                    }
                }
            }
        }
    }

    @Test func missingClaudeCLIUsesAnAccountWaitStatus() async throws {
        let provider = FixtureProvider(id: .claude)
        provider.result = .init(snapshot: .pending(for: .claude), capability: .confirmedAbsent)
        let store = UsageStore(providers: [provider], preferences: preferences(for: provider.id))
        await store.refreshAll()
        let row = try #require(store.displayAccounts(for: .claude).first)
        let (ledger, status, text) = try presentations(for: row, in: store)
        let meter = try #require(artwork(for: store).meters.first)
        #expect(status.health == .needsAction(.capability(.confirmedAbsent)))
        #expect(text == "Waiting for Claude Code…")
        #expect(ledger.needsSetupAttention && !ledger.showsStaleBadge)
        #expect(meter.health == status.health && !meter.isLiveReading)
    }

    @Test func settledPlanAndFormatFailureReachThePopoverAndMenuBar() throws {
        let provider = FixtureProvider(id: .opencode)
        let store = UsageStore(providers: [provider], preferences: preferences(for: provider.id))
        let row = try #require(store.displayAccounts(for: .opencode).first)
        let noPlan = UsageSnapshot(providerID: .opencode, windows: [], planLabel: nil,
                                   capturedAt: now, freshness: .live, planStatus: .noActivePlan)
        let formatChanged = noPlan.markedStale(.providerSetup(.opencodeFormatChanged))
        for (snapshot, label, action) in [
            (noPlan, "No Go plan", SetupRecoveryAction.seeOpenCodeGoPlans),
            (formatChanged, "Needs action", SetupRecoveryAction.contactSupport),
        ] {
            store.snapshots[row.key] = snapshot
            let (ledger, status, text) = try presentations(for: row, in: store)
            let meter = try #require(artwork(for: store).meters.first)
            let actions = settingsRecoveryActions(snapshot: snapshot, account: row.account, setupState: .idle)
            #expect(actions?.primaryAction == action)
            #expect(meter.health == status.health)
            #expect(ledger.health == status.health && ledger.needsSetupAttention && !ledger.showsStaleBadge)
            #expect(status.health.shortLabel == label)
            #expect(text == status.health.sentence(for: .opencode))
            #expect(ledger.recovery.message != nil)
        }
    }

    @Test func blockedRemovalShowsRefusalAndKeepsLiveQuota() throws {
        let provider = FixtureProvider(id: .grok)
        let store = UsageStore(providers: [provider], preferences: preferences(for: provider.id))
        let row = try #require(store.displayAccounts(for: .grok).first)
        let account = row.account
        store.snapshots[row.key] = liveSnapshot(for: .grok)
        let before = try #require(artwork(for: store).image.tiffRepresentation)
        let coordinator = makeSetupCoordinator(keys: [row.key])
        coordinator.restoreActiveHandoff(row.key)
        store.attachSetupCoordinator(coordinator)
        defer { coordinator.forceCancel(row.key) }
        store.accountRemovalStates[row.key] = .setupActive

        try SetupSessions.withCoordinator(coordinator) {
            #expect(SetupSessions.waitingPhase(for: account) != nil)
            let (ledger, status, text) = try presentations(for: row, in: store)
            let after = artwork(for: store)
            let meter = try #require(after.meters.first)
            #expect(status.health == .needsAction(.setupOpen))
            #expect(text == SetupSessionCopy.closeSetup)
            #expect(ledger.recovery.message == text)
            #expect(ledger.recipe.primary?.pace != nil && ledger.recipe.primary?.reset.deadline != nil)
            #expect(!ledger.recipe.isDimmed && !ledger.showsStaleBadge)
            #expect(store.summaryCandidates(at: now).contains { $0.key == row.key })
            #expect(meter.isLiveReading && meter.fill != nil && meter.reset?.deadline != nil)
            #expect(!after.accessibilityLabel.contains("last reading"))
            #expect(after.image.tiffRepresentation == before)
        }
    }

    @Test func tightestFallbackSkipsAccountsActivelySettingUp() {
        let claude = FixtureProvider(id: .claude)
        let codex = FixtureProvider(id: .codex)
        let store = UsageStore(providers: [claude, codex], preferences: preferences(for: .claude))
        let waiting = ProviderAccount.builtIn(for: .claude).key
        let fallback = ProviderAccount.builtIn(for: .codex).key
        let setup = makeSetupCoordinator(keys: [waiting])
        setup.restoreActiveHandoff(waiting)
        store.attachSetupCoordinator(setup)
        defer { setup.forceCancel(waiting) }
        store.snapshots[waiting] = liveSnapshot(for: .claude).markedStale(.transient("Offline"))
        store.setMenuBarMode(.tightest)
        #expect(store.menuBarMeters(at: now).map(\.sourceAccountKey) == [fallback])
    }

    @Test func signOutAndRearmFollowTheAcceptedReadUnderOverlay() async throws {
        let provider = FixtureProvider(id: .opencode)
        let recorder = FixturePoster()
        let notifications = NotificationCoordinator(poster: recorder)
        let store = UsageStore(providers: [provider], preferences: preferences(for: provider.id),
                               notificationCoordinator: notifications, now: { DemoFixture.now })
        let row = try #require(store.displayAccounts(for: .opencode).first)
        let reason = FailureReason.notLoggedIn("Sign in again")
        let signedOut = UsageSnapshot.stale(for: .opencode, reason: reason)

        provider.result = .init(snapshot: liveSnapshot(for: .opencode))
        await store.refreshAll()

        store.accountRemovalStates[row.key] = .failed
        provider.result = .init(snapshot: signedOut)
        await store.refreshAll()
        await notifications.waitForPendingPosts()
        let first = try #require(recorder.posts.first)
        let (ledger, status, text) = try presentations(for: row, in: store)
        #expect(ledger.health == status.health && text == "Couldn’t remove")
        #expect(ledger.recipe.readingHealth.needsLoginReset)
        let retained = try #require(artwork(for: store).meters.first)
        #expect(retained.drawsDottedGauge)
        #expect(retained.accessibilityReading?.contains("needs action, last reading") == true)
        #expect(first.title == "OpenCode signed out")
        #expect(first.target?.account == row.key)

        // A failed read carrying old no-plan evidence cannot withdraw or re-arm the episode.
        provider.result = .init(snapshot: UsageSnapshot(providerID: .opencode, windows: [],
            planLabel: nil, capturedAt: now, freshness: .stale(.transient("Offline")), planStatus: .noActivePlan))
        await store.refreshAll()
        await notifications.waitForPendingPosts()
        #expect(recorder.withdrawn.isEmpty)

        provider.result = .init(snapshot: liveSnapshot(for: .opencode))
        await store.refreshAll()
        await notifications.waitForPendingPosts()
        #expect(recorder.withdrawn == [first.identifier])
        #expect(store.menuBarMeters(at: now).first?.isLiveReading == true)

        provider.result = .init(snapshot: signedOut)
        await store.refreshAll()
        await notifications.waitForPendingPosts()
        #expect(recorder.posts.count == 2)
    }

    @Test(arguments: [false, true])
    func setupFailureOrBlockedLoginDoesNotSuppressConfirmedSignOut(blocked: Bool) async throws {
        let provider = FixtureProvider(id: .codex)
        let recorder = FixturePoster()
        let notifications = NotificationCoordinator(poster: recorder)
        let store = UsageStore(providers: [provider], preferences: preferences(for: provider.id),
                               notificationCoordinator: notifications)
        let row = try #require(store.displayAccounts(for: .codex).first)
        provider.result = .init(snapshot: liveSnapshot(for: .codex))
        await store.refreshAll()

        let owner = AccountKey(providerID: .codex, accountID: AccountID("other"))
        let setup = makeSetupCoordinator(keys: [row.key, owner])
        store.attachSetupCoordinator(setup)
        defer {
            setup.forceCancel(row.key)
            setup.forceCancel(owner)
        }
        if blocked { setup.restoreActiveHandoff(owner) }
        setup.begin(for: row.account)
        if !blocked {
            for _ in 0..<100 {
                if setup.state(for: row.key) != .preparing { break }
                await Task.yield()
            }
            #expect(setup.state(for: row.key) == .failed(.stagingFailed))
        }

        let reason = FailureReason.providerSetup(.codexAuthAbsent)
        provider.result = .init(snapshot: UsageSnapshot.stale(for: .codex, reason: reason))
        await store.refreshAll()
        await notifications.waitForPendingPosts()

        let expected: AccountHealth = blocked ? .needsAction(.blockedByProviderLogin(.codex)) : .needsAction(.setupFailed)
        try SetupSessions.withCoordinator(setup) {
            let (ledger, status, text) = try presentations(for: row, in: store)
            let meter = try #require(artwork(for: store).meters.first)
            #expect(ledger.health == expected && status.health == expected && meter.health == expected)
            #expect(text == ledger.recovery.message)
            #expect(ledger.recipe.readingHealth.needsLoginReset)
        }
        #expect(recorder.posts.map(\.title) == ["ChatGPT signed out"])
    }

    private func preferences(for id: ProviderID) -> Preferences {
        let preferences = Preferences(defaults: DemoMemoryDefaults())
        preferences.useItUpRemindersEnabled = false
        if let surface = UsageSurface.subscription(for: id) { preferences.setSurfaceEnabled(true, for: surface) }
        return preferences
    }

    private func presentations(for row: DisplayAccount, in store: UsageStore) throws
        -> (LedgerAccountPresentation, AccountsSettingsTile.AccountStatus, String?) {
        let entry = try #require(PopoverView.accountEntries(for: row.key.providerID, in: store)
            .first { $0.account.key == row.key })
        let ledger = LedgerAccountPresentation(entry: entry, store: store, now: now)
        let snapshot = store.appDisplaySnapshot(for: row.key)
        let status = AccountsSettingsTile.AccountStatus(row: row, snapshot: snapshot, store: store)
        let capability = capabilityRecoveryPresentation(state: store.providerCapabilities[row.key.providerID]?.state,
                                                        hasActiveSetupSession: false)
        let capabilityRow = AccountsSettingsInteractions.capabilityRowPresentation(snapshot: snapshot, capability: capability)
        return (ledger, status, AccountsSettingsTile.accountStatus(capabilityRow, status: status, account: row.account))
    }

    private func artwork(for store: UsageStore) -> MenuBarStatusArtwork {
        var tuning = MenuBarMeterTuning.defaults
        tuning.showNumber = true
        return MenuBarStatusArtwork(store: store, renderer: .init(palette: .init(isDarkMenuBar: true), tuning: tuning),
                                    presentation: .full, date: now)
    }

    private var weekly: UsageWindow {
        UsageWindow(kind: .weekly, utilization: 65, resetsAt: now.addingTimeInterval(86_400))
    }

    private func liveSnapshot(for provider: ProviderID) -> UsageSnapshot {
        UsageSnapshot(providerID: provider, windows: [weekly], planLabel: nil, capturedAt: now, freshness: .live)
    }

    private func makeSetupCoordinator(keys: Set<AccountKey>) -> SetupSessionCoordinator {
        SetupSessionCoordinator(prepare: { _, _, _ in .failure(.stagingFailed) },
                                open: { _ in .failure(.stagingFailed) },
                                accountExists: { keys.contains($0) }, requestRefresh: { _ in })
    }

    @MainActor
    private final class FixtureProvider: UsageProvider {
        nonisolated let id: ProviderID
        nonisolated var displayName: String { id.displayName }
        nonisolated var reportsProviderCapability: Bool { id == .claude }
        var result: UsageProviderFetchResult

        init(id: ProviderID) {
            self.id = id
            result = .init(snapshot: .pending(for: id))
        }

        func fetchSnapshot() async -> UsageSnapshot { result.snapshot }
        func fetchResult() async -> UsageProviderFetchResult { result }
    }

    @MainActor
    private final class FixturePoster: NotificationPosting {
        var posts: [NotificationContent] = []
        var withdrawn: [String] = []

        func post(_ content: NotificationContent) async -> Bool {
            posts.append(content)
            return true
        }

        func remove(identifiers: [String]) async { withdrawn.append(contentsOf: identifiers) }
    }
}
