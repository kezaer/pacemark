import AppKit
import Foundation
import SwiftUI
import PacemarkCore
import Testing
@testable import Pacemark

/// PA10: the popover has one status slot, and the audit caught it contradicting the card it
/// labels — an expired session, a denied read and a misplaced sign-in all read "Sign in to Codex
/// to begin" over cards saying "Sign in to Codex again" or that signing in again will not help.
/// These pin the derivation to the same `CodexConnectionAction` the card switches on, and pin
/// the one verb ("Waiting for …") that the cards and account rows already use.
@Suite(.sharedAppState)
struct PopoverSetupStatusTests {
    @Test func everyCodexActionGetsItsOwnFooterLine() {
        #expect(PopoverSetupStatusText.codex(action: .connect, isWaiting: false)
            == "Sign in to Codex to begin")
        #expect(PopoverSetupStatusText.codex(action: .reconnect, isWaiting: false)
            == "Sign in to Codex again")
        #expect(PopoverSetupStatusText.codex(action: .showPrivacyGuidance, isWaiting: false)
            == "Codex needs file access")
        #expect(PopoverSetupStatusText.codex(action: .resolveStorage, isWaiting: false)
            == "Codex sign-in can’t be read")
    }

    /// The four lines are distinct — the whole point of PA10 is that the slot stops
    /// collapsing four states into one sentence.
    @Test func noTwoCodexActionsShareALine() {
        let actions: [CodexConnectionAction] = [
            .connect, .reconnect, .showPrivacyGuidance, .resolveStorage,
        ]
        let lines = Set(actions.map { PopoverSetupStatusText.codex(action: $0, isWaiting: false) })
        #expect(lines.count == actions.count)
    }

    /// An open handoff outranks the action: whatever sent the user to Terminal, the footer's
    /// job while they are there is to say Pacemark is still watching.
    @Test func anOpenHandoffOverridesEveryCodexAction() {
        for action in [
            CodexConnectionAction.connect, .reconnect, .showPrivacyGuidance, .resolveStorage,
        ] {
            #expect(PopoverSetupStatusText.codex(action: action, isWaiting: true)
                == "Waiting for Codex sign-in…")
        }
    }

    @Test func claudeKeepsItsTwoStagesPerOutcome() {
        #expect(PopoverSetupStatusText.claude(outcome: .claudeLoginRequired, isWaiting: false)
            == "Sign in to Claude to begin")
        #expect(PopoverSetupStatusText.claude(outcome: .claudeTrustRequired, isWaiting: false)
            == "Sign in to Claude to begin")
        #expect(PopoverSetupStatusText.claude(outcome: .claudeLoginRequired, isWaiting: true)
            == "Waiting for Claude sign-in…")
        #expect(PopoverSetupStatusText.claude(outcome: .claudeTrustRequired, isWaiting: true)
            == "Waiting for approval…")
    }

    /// PA10: "Watching for …" is retired everywhere. The cards and account rows say "Waiting
    /// for …" and the footer now matches them.
    @Test func theFooterNeverSaysWatching() {
        var lines = [
            PopoverSetupStatusText.claude(outcome: .claudeLoginRequired, isWaiting: true),
            PopoverSetupStatusText.claude(outcome: .claudeTrustRequired, isWaiting: true),
            PopoverSetupStatusText.claude(outcome: .claudeLoginRequired, isWaiting: false),
            PopoverSetupStatusText.claude(outcome: .claudeTrustRequired, isWaiting: false),
        ]
        for action in [
            CodexConnectionAction.connect, .reconnect, .showPrivacyGuidance, .resolveStorage,
        ] {
            lines.append(PopoverSetupStatusText.codex(action: action, isWaiting: true))
            lines.append(PopoverSetupStatusText.codex(action: action, isWaiting: false))
        }
        #expect(lines.allSatisfy { !$0.contains("Watching") })
    }
}

@Suite(.sharedAppState)
struct PopoverFooterStatusTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func status(
        _ setup: PopoverSetupStatus = .init(),
        oldestLive: Date? = nil,
        newestCheck: Date? = nil
    ) -> PopoverFooterStatus {
        PopoverFooterStatus.resolve(
            setup: setup, anchors: .init(oldestLive: oldestLive, newestCheck: newestCheck),
            now: now, clock: now
        )
    }

    @Test func theFooterMapsEveryCoreStampOntoItsOwnSlot() {
        #expect(status(oldestLive: now.addingTimeInterval(-8 * 60))
            == PopoverFooterStatus(kind: .updated, text: "8m ago", rollValue: 8))
        #expect(status(newestCheck: now.addingTimeInterval(-12 * 60))
            == PopoverFooterStatus(kind: .lastChecked, text: "Checked 12m ago", rollValue: 12))
        #expect(status() == PopoverFooterStatus(kind: .never, text: "Not checked yet", rollValue: nil))
    }

    @Test func setupTemporarilyReplacesTheFreshnessStamp() {
        let capture = now.addingTimeInterval(-8 * 60)
        #expect(status(.init(text: "Sign in to Claude to begin"), oldestLive: capture)
            == PopoverFooterStatus(kind: .setup, text: "Sign in to Claude to begin", rollValue: nil))
        #expect(status(oldestLive: capture).kind == .updated)
    }

    /// The Ledger footer names up to two stale accounts and keeps a count as the shorter fallback.
    @MainActor @Test func theLedgerFooterNamesStaleAccounts() {
        let updated = status(oldestLive: now.addingTimeInterval(-60))
        #expect(PopoverFooter.freshnessLines(updated, staleNames: []) == ["Updated 1m ago"])
        #expect(PopoverFooter.freshnessLines(updated, staleNames: ["Grok"])
            == ["Updated 1m ago · Grok stale", "Updated 1m ago · 1 stale"])
        #expect(PopoverFooter.freshnessLines(updated, staleNames: ["Grok", "Cursor"])
            == ["Updated 1m ago · Grok, Cursor stale", "Updated 1m ago · 2 stale"])
        #expect(PopoverFooter.freshnessLines(updated, staleNames: ["Grok", "Cursor", "Claude Work"])
            == ["Updated 1m ago · 3 stale"])
        #expect(PopoverFooter.freshnessLines(updated, staleNames: nil) == ["1m ago"])
        let setup = status(.init(text: "1 needs sign-in"), oldestLive: now)
        #expect(PopoverFooter.freshnessLines(setup, staleNames: ["Grok"]) == ["1 needs sign-in"])
    }

    @Test func anOpenHandoffWithAKnownStartShowsElapsedTime() {
        let waiting = PopoverSetupStatus(text: "Waiting for approval…", waitingStart: now.addingTimeInterval(-45))
        #expect(status(waiting, oldestLive: now)
            == PopoverFooterStatus(kind: .waiting, text: "Waiting · 0:45", rollValue: nil))
    }
}

/// R2M12: an open-ended wait needs a clock (Apple §16 status). The Connect card is explicit
/// about "Takes about 20 seconds" and the waiting state used to drop the thread entirely.
@Suite(.sharedAppState)
struct PopoverWaitingClockTests {
    @Test func secondsReadPlainlyForTheFirstMinute() {
        #expect(PopoverSetupStatusText.waiting(elapsed: 0) == "Waiting · 0:00")
        #expect(PopoverSetupStatusText.waiting(elapsed: 45) == "Waiting · 0:45")
        #expect(PopoverSetupStatusText.waiting(elapsed: 59.9) == "Waiting · 0:59")
    }

    /// Zero-padded past the minute so the digits roll in place instead of the column
    /// jittering one glyph wider every ten seconds.
    @Test func pastAMinuteTheSecondsArePadded() {
        #expect(PopoverSetupStatusText.waiting(elapsed: 60) == "Waiting · 1:00")
        #expect(PopoverSetupStatusText.waiting(elapsed: 125) == "Waiting · 2:05")
        #expect(PopoverSetupStatusText.waiting(elapsed: 3_599) == "Waiting · 59:59")
    }

    @Test func anAbandonedHandoffDegradesToHoursAndMinutes() {
        #expect(PopoverSetupStatusText.waiting(elapsed: 3_600) == "Waiting · 1h")
        #expect(PopoverSetupStatusText.waiting(elapsed: 3_900) == "Waiting · 1h 5m")
        #expect(PopoverSetupStatusText.waiting(elapsed: 7_980) == "Waiting · 2h 13m")
        #expect(PopoverSetupStatusText.waiting(elapsed: 30 * 3_600) == "Waiting · 1d 6h")
    }

    /// VoiceOver hears the clock in words while the row keeps the compact stopwatch.
    @Test func theClockIsSpokenInWords() {
        #expect(PopoverSetupStatusText.spokenWaiting(elapsed: 125) == "Waiting, 2 minutes 5 seconds")
        #expect(PopoverSetupStatusText.spokenWaiting(elapsed: 45) == "Waiting, 45 seconds")
        #expect(PopoverSetupStatusText.spokenWaiting(elapsed: 60) == "Waiting, 1 minute")
        #expect(PopoverSetupStatusText.spokenWaiting(elapsed: 0) == "Waiting, 0 seconds")
        #expect(PopoverSetupStatusText.spokenWaiting(elapsed: 3_900) == "Waiting, 1 hour 5 minutes")
        #expect(PopoverSetupStatusText.spokenClock(30 * 3_600) == "1 day 6 hours")
    }

    /// A clock is never negative, whatever the clock does behind it.
    @Test func aBackwardsClockNeverShowsNegativeTime() {
        #expect(PopoverSetupStatusText.waiting(elapsed: -30) == "Waiting · 0:00")
    }
}

/// R2M1: the card's second animation scope keys on this, so a retry counter that changes
/// nothing on screen must not restage the crossfade.
@Suite(.sharedAppState)
struct ProviderCardSessionKeyTests {
    @Test func retryAttemptsCollapseToOneWaitingKey() {
        #expect(providerCardSessionKey(.waiting(attempt: 0)) == .waiting(attempt: 0))
        #expect(providerCardSessionKey(.waiting(attempt: 7)) == .waiting(attempt: 0))
    }

    @Test func everyOtherStateIsItsOwnKey() {
        let states: [SetupSessionState] = [
            .idle, .preparing, .verifying, .blockedByOpenHandoff, .connected,
            .cancelled, .removing, .removalFailed, .removed,
            .failed(.retryExhausted),
        ]
        for state in states {
            #expect(providerCardSessionKey(state) == state)
        }
        // The states the card actually swaps bodies between stay distinguishable.
        #expect(providerCardSessionKey(.idle) != providerCardSessionKey(.waiting(attempt: 3)))
        #expect(
            providerCardSessionKey(.failed(.terminalRejected))
                != providerCardSessionKey(.failed(.retryExhausted))
        )
    }

    /// KTD11 (2026-09-19 sign-in plan): the waiting phase is not carried inside
    /// `.waiting(attempt:)` precisely because this key flattens it. Every phase the surfaces
    /// distinguish therefore has to land on its own key, or a crossfade would be skipped.
    @Test func everyWaitingPhaseLandsOnItsOwnSessionKey() {
        let phaseStates: [SetupSessionState] = [
            .preparing, .waiting(attempt: 0), .verifying, .failed(.waitingTimedOut),
        ]
        let keys = phaseStates.map { providerCardSessionKey($0) }
        for (index, key) in keys.enumerated() {
            for other in keys[(index + 1)...] {
                #expect(key != other, "\(key) and \(other) share one animation key")
            }
        }
        // And the retry counter inside one phase still changes nothing.
        #expect(
            providerCardSessionKey(.waiting(attempt: 0))
                == providerCardSessionKey(.waiting(attempt: 9))
        )
    }
}

@MainActor
@Suite(.sharedAppState, .serialized)
struct PopoverFooterShortcutTests {
    @Test(arguments: [
        (nil, nil, "Refill eligible limits with one banked reset."),
        (.manual, "Fixture (CLI folder)", "Refill eligible limits for Fixture (CLI folder) with one banked reset."),
        (.t3Instance(instanceID: "100", displayName: "100"), "Fixture (T3 Code)",
         "Refill eligible limits for Fixture (T3 Code) with one banked reset."),
    ] as [(BorrowedHomeSource?, String?, String)])
    func resetConfirmationNamesTheAttachedSource(source: BorrowedHomeSource?, name: String?, message: String) throws {
        let path = try #require(CanonicalHomePath(trustedCanonical: "/fixture/codex"))
        let account = source.map {
            ProviderAccount(borrowing: .init(path: path, source: $0), providerID: .codex, label: "Stored label")
        } ?? .builtIn(for: .codex)
        let accountName = LedgerResetConfirmation.accountName(for: account, title: "Fixture")
        #expect(accountName == name)
        #expect(LedgerResetConfirmation(accountName: accountName, cancel: {}, confirm: {}).message == message)
    }

    @Test func resetConfirmationReservesHeightForWrappedCopy() {
        let short = NSHostingView(rootView: LedgerResetConfirmation(cancel: {}, confirm: {})).fittingSize
        let long = LedgerResetConfirmation(accountName: "billing-team@example.com (CLI folder)", cancel: {}, confirm: {})
        let ideal = NSHostingView(rootView: long).fittingSize
        let proposed = NSHostingController(rootView: long).sizeThatFits(in: short)

        #expect(ideal.width == PopoverCardMetrics.cardWidth)
        #expect(ideal.height > short.height)
        #expect(proposed == ideal)
    }

    @MainActor
    private final class Hosted {
        let window: NSWindow
        let hosting: NSHostingView<AnyView>

        init<Content: View>(_ view: Content) {
            let frame = NSRect(x: -20_000, y: -20_000, width: 384, height: 360)
            hosting = NSHostingView(rootView: AnyView(view))
            window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            window.contentView = hosting
            window.orderFrontRegardless()
        }

        func settle(until ready: () -> Bool = { true }) async throws {
            for _ in 0..<200 {
                try await Task.sleep(for: .milliseconds(5))
                hosting.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                if ready() { return }
            }
            Issue.record("Hosted footer did not reach the expected state")
        }

        func pressCommand(_ character: String, keyCode: UInt16) throws -> Bool {
            window.performKeyEquivalent(with: try keyEvent(character, keyCode: keyCode, modifiers: .command))
        }

        func pressKey(_ character: String, keyCode: UInt16) throws {
            let event = try keyEvent(character, keyCode: keyCode)
            if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
        }

        private func keyEvent(_ character: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: keyCode
            ))
            return event
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }

    private struct SpendProbe: APISpendProvider {
        let id = ProviderID.codex
        let displayName = "Demo spend"
        let checkpoint = LoadingDemoCheckpoint()
        let fails: Bool

        func fetchSpend(period: APISpendPeriod) async -> APISpendSnapshot {
            await checkpoint.enter()
            if fails {
                return .stale(providerID: id, displayName: displayName, periodLabel: period.label, reason: .transient("Offline"))
            }
            return DemoFixture.openAISpend
        }
    }

    @Test func resetConfirmationCancelsOnReturnAndEscape() async throws {
        var cancellations = 0
        var resets = 0
        let hosted = Hosted(LedgerResetConfirmation(cancel: { cancellations += 1 }, confirm: { resets += 1 }))
        defer { hosted.close() }
        try await hosted.settle()
        try hosted.pressKey("\r", keyCode: 36)
        #expect(cancellations == 1)
        try hosted.pressKey("\u{1b}", keyCode: 53)
        #expect(cancellations == 2)
        #expect(resets == 0)
    }

    private func store(for probe: SpendProbe, layout: AccountLayout = .ledger) -> UsageStore {
        let prefs = Preferences(defaults: DemoMemoryDefaults())
        prefs.setSurfaceEnabled(true, for: .openAIAPI)
        return UsageStore(providers: [], apiSpendProviders: [probe], preferences: prefs, previewAccountLayout: layout)
    }

    @Test(arguments: [false, true])
    func footerActionClosesPopoverBeforeOpeningGeneral(windowIsOpen: Bool) throws {
        let navigation = SettingsNavigation(pane: .menuBar)
        let hosted = Hosted(EmptyView())
        defer { hosted.close() }
        var openActions: [SettingsNavigation.OpenAction] = []

        #expect(hosted.window.isVisible)
        PopoverView.openGeneralSettings(from: hosted.window) { pane in
            #expect(!hosted.window.isVisible)
            openActions.append(navigation.open(pane: pane, windowIsOpen: windowIsOpen))
        }

        #expect(navigation.pane == .general)
        #expect(openActions.count == 1)
        let action = try #require(openActions.first)
        if windowIsOpen {
            #expect(action == .focus)
        } else if case .start = action {
            #expect(navigation.paneSwitchIsInstant)
        } else {
            Issue.record("Expected a new Settings window to start opening")
        }
    }

    @Test(arguments: [false, true])
    func emptyPopoverSetupActionOpensAccounts(windowIsOpen: Bool) {
        let navigation = SettingsNavigation(pane: .menuBar)
        var actions: [SettingsNavigation.OpenAction] = []
        let tile = LedgerEmptyTile { pane in
            actions.append(navigation.open(pane: pane, windowIsOpen: windowIsOpen))
        }

        tile.openAccounts()
        #expect(actions.count == 1)
        #expect(navigation.pane == .accounts)
        #expect(navigation.paneSwitchIsInstant == !windowIsOpen)
    }

    @Test(arguments: AccountLayout.allCases)
    func popoverAllowsSettingsAndRefreshShortcuts(layout: AccountLayout) async throws {
        let probe = SpendProbe(fails: false)
        let store = store(for: probe, layout: layout)
        var settingsOpens = 0
        let hosted = Hosted(PopoverView(store: store, onOpenSettings: { pane in
            #expect(pane == nil)
            settingsOpens += 1
        }))
        defer { hosted.close() }

        try await hosted.settle()
        #expect(try hosted.pressCommand(",", keyCode: 43))
        #expect(settingsOpens == 1)
        // The Settings callback dismisses a real popover. Test the refresh shortcut on reopen.
        hosted.window.orderFrontRegardless()
        try await hosted.settle()
        #expect(try hosted.pressCommand("r", keyCode: 15))
        try await hosted.settle { store.lastFullRefreshCompletedAt != nil }
        #expect(await probe.checkpoint.entries == 1)
    }

    @Test(arguments: [false, true])
    func refreshShortcutIsDisabledDuringSpendAndReenabledAfterCompletion(fails: Bool) async throws {
        let probe = SpendProbe(fails: fails)
        let store = store(for: probe)
        var refreshActions = 0
        let hosted = Hosted(ObservedActions(store: store, refresh: { refreshActions += 1 }))
        defer { hosted.close() }

        try await hosted.settle()
        #expect(try hosted.pressCommand("r", keyCode: 15))
        #expect(refreshActions == 1)
        await probe.checkpoint.hold()
        let work = Task { await store.refreshAPISpendOnly() }
        do {
            try await hosted.settle { store.visibleRefreshWork.isInFlight }
            try await hosted.settle()
            _ = try hosted.pressCommand("r", keyCode: 15)
            #expect(refreshActions == 1)
        } catch {
            await probe.checkpoint.release()
            await work.value
            throw error
        }
        await probe.checkpoint.release()
        await work.value

        try await hosted.settle { !store.visibleRefreshWork.isInFlight }
        #expect(try hosted.pressCommand("r", keyCode: 15))
        #expect(refreshActions == 2)
        let freshness = store.apiSpendSnapshot(for: probe.id).freshness
        #expect(freshness == (fails ? .stale(.transient("Offline")) : .live))
    }

    private struct ObservedActions: View {
        let store: UsageStore
        let refresh: () -> Void

        var body: some View {
            PopoverFooterActions(isRefreshing: store.visibleRefreshWork.isInFlight, refresh: refresh,
                                 openGeneralSettings: {}, settingsShortcut: {})
        }
    }
}
