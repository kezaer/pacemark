import Foundation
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
            == "Codex sign-in needs relocating")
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
            == PopoverFooterStatus(kind: .updated, text: "8 min ago", rollValue: 8))
        #expect(status(newestCheck: now.addingTimeInterval(-12 * 60))
            == PopoverFooterStatus(kind: .lastChecked, text: "Checked 12 min ago", rollValue: 12))
        #expect(status() == PopoverFooterStatus(kind: .never, text: "Not checked yet", rollValue: nil))
    }

    @Test func setupTemporarilyReplacesTheFreshnessStamp() {
        let capture = now.addingTimeInterval(-8 * 60)
        #expect(status(.init(text: "Sign in to Claude to begin"), oldestLive: capture)
            == PopoverFooterStatus(kind: .setup, text: "Sign in to Claude to begin", rollValue: nil))
        #expect(status(oldestLive: capture).kind == .updated)
    }

    @Test func anOpenHandoffWithAKnownStartShowsElapsedTime() {
        let waiting = PopoverSetupStatus(text: "Waiting for approval…", waitingStart: now.addingTimeInterval(-45))
        #expect(status(waiting, oldestLive: now)
            == PopoverFooterStatus(kind: .waiting, text: "Waiting 45s", rollValue: nil))
    }
}

/// R2M12: an open-ended wait needs a clock (Apple §16 status). The Connect card is explicit
/// about "Takes about 20 seconds" and the waiting state used to drop the thread entirely.
@Suite(.sharedAppState)
struct PopoverWaitingClockTests {
    @Test func secondsReadPlainlyForTheFirstMinute() {
        #expect(PopoverSetupStatusText.waiting(elapsed: 0) == "Waiting 0s")
        #expect(PopoverSetupStatusText.waiting(elapsed: 45) == "Waiting 45s")
        #expect(PopoverSetupStatusText.waiting(elapsed: 59.9) == "Waiting 59s")
    }

    /// Zero-padded past the minute so the digits roll in place instead of the column
    /// jittering one glyph wider every ten seconds.
    @Test func pastAMinuteTheSecondsArePadded() {
        #expect(PopoverSetupStatusText.waiting(elapsed: 60) == "Waiting 1m 00s")
        #expect(PopoverSetupStatusText.waiting(elapsed: 125) == "Waiting 2m 05s")
        #expect(PopoverSetupStatusText.waiting(elapsed: 3_599) == "Waiting 59m 59s")
    }

    @Test func anAbandonedHandoffDegradesToHoursAndMinutes() {
        #expect(PopoverSetupStatusText.waiting(elapsed: 3_600) == "Waiting 1h 00m")
        #expect(PopoverSetupStatusText.waiting(elapsed: 7_980) == "Waiting 2h 13m")
    }

    /// A clock is never negative, whatever the clock does behind it.
    @Test func aBackwardsClockNeverShowsNegativeTime() {
        #expect(PopoverSetupStatusText.waiting(elapsed: -30) == "Waiting 0s")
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
