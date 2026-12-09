import Foundation

public enum SignOutCallout {
    static let prefix = "account-sign-out."
    public static let calloutText = "\(AccountHealth.signedOutLabel), sign in again"

    static func identifier(for episode: UUID) -> String { prefix + episode.uuidString }

    /// "Claude signed out", or "Claude (Work) signed out" when the provider shows several
    /// accounts; the caller passes a label only then.
    public static func content(
        for account: AccountKey, accountLabel: String?, outcome: ProviderSetupOutcome, episode: UUID
    ) -> NotificationContent {
        content(for: account, accountLabel: accountLabel,
                health: .signedOut(.providerSetup(outcome)), episode: episode)
    }

    static func content(
        for account: AccountKey, accountLabel: String?, health: AccountHealth, episode: UUID, providerName: String? = nil
    ) -> NotificationContent {
        let name = providerName ?? account.providerID.displayName
        return NotificationContent(
            identifier: identifier(for: episode),
            threadIdentifier: NotificationContent.threadIdentifier(for: account),
            title: "\(accountLabel.map { "\(name) (\($0))" } ?? name) \(health.shortLabel.lowercased())",
            body: health.sentence(for: account.providerID),
            target: .init(account: account),
            calloutText: calloutText
        )
    }
}

/// Distinguishes warnings from praise in replay output.
public enum NotificationLevel: String, Sendable, Equatable {
    case active
    case passive

}

/// The text and target of a menu-bar callout and its live validation data.
public struct NotificationContent: Sendable, Equatable {
    public enum ResetOutcome: String, CaseIterable, Sendable {
        case expiringUsed, expiringFailed, manualUsed

        public var text: String {
            switch self {
            case .expiringUsed: "Used a reset before it expired"
            case .expiringFailed: "Couldn’t use an expiring reset"
            case .manualUsed: "Used a reset"
            }
        }
    }

    public struct Target: Sendable, Equatable {
        public let account: AccountKey
        public let windowID: String?

        public init(account: AccountKey, windowID: String? = nil) {
            self.account = account
            self.windowID = windowID
        }

        public func matches(_ meter: MenuBarMeter) -> Bool {
            meter.sourceAccountKey == account && (windowID == nil || meter.sourceWindowID == windowID)
        }
    }

    /// KTD12: deterministic, so a repost replaces its banner instead of stacking.
    public let identifier: String
    /// Groups callouts by account in replay output.
    public let threadIdentifier: String
    public let title: String
    public let body: String
    public let level: NotificationLevel
    /// The identity and reset cycle used to withdraw stale pace callouts.
    public let payload: PaceBannerPayload?
    public let target: Target?
    public let calloutText: String
    public var calloutAnnouncement: String {
        calloutText.split(separator: " ").map { Countdown.spokenDuration(String($0)) }.joined(separator: " ")
    }
    public let calloutExpiresAt: Date?
    public let calloutPaceMoment: PaceCoachMoment?

    public init(
        identifier: String, threadIdentifier: String, title: String, body: String,
        level: NotificationLevel = .active, payload: PaceBannerPayload? = nil,
        target: Target? = nil, calloutText: String? = nil,
        calloutExpiresAt: Date? = nil, calloutPaceMoment: PaceCoachMoment? = nil
    ) {
        self.identifier = identifier
        self.threadIdentifier = threadIdentifier
        self.title = title
        self.body = body
        self.level = level
        self.payload = payload
        self.target = target
        self.calloutText = calloutText ?? title
        self.calloutExpiresAt = calloutExpiresAt
        self.calloutPaceMoment = calloutPaceMoment
    }

    public static func threadIdentifier(for account: AccountKey) -> String {
        "\(account.providerID.raw).\(account.accountID.raw)"
    }

    /// R13: "{N}% of {limit} is still unused" / "Resets in {time left}, {clock}."
    /// `accountLabel` is nil unless the provider shows more than one account; the caller
    /// decides, because only the store knows the visible account count.
    public static func useItUp(
        _ proposal: UseItUpProposal,
        providerName: String,
        accountLabel: String?,
        now: Date,
        timeZone: TimeZone = .current,
        locale: Locale = .current,
        calendar: Calendar = Calendar(identifier: .gregorian)
    ) -> NotificationContent {
        let limit = UseItUpEvaluator.limitName(for: proposal.kind, providerName: providerName)
        let subject = accountLabel.map { "\(limit) (\($0))" } ?? limit
        let clock = ResetClockFormatter.phrase(
            for: proposal.deadline,
            now: now,
            timeZone: timeZone,
            locale: locale,
            calendar: calendar
        )
        let account = proposal.account
        let epochMinutes = Int(proposal.deadline.timeIntervalSince1970 / 60)
        return NotificationContent(
            identifier: "use-it-up.\(account.providerID.raw).\(account.accountID.raw).\(proposal.windowID).\(epochMinutes)",
            threadIdentifier: threadIdentifier(for: account),
            title: "\(proposal.percentLeft)% of \(subject) is still unused",
            body: "Resets in \(Countdown.spelledDuration(Countdown.string(to: proposal.deadline, now: now))), \(clock).",
            target: .init(account: proposal.account, windowID: proposal.windowID),
            calloutText: unusedResetText(percent: proposal.percentLeft, kind: proposal.kind),
            calloutExpiresAt: proposal.deadline
        )
    }

    public static func unusedResetText(percent: Int, kind: WindowKind) -> String {
        "\(percent)% of \(kind.compactName) is still unused"
    }

    /// Fix round 3 (L1): a reminder sample at exactly the rule's threshold and lead time, named
    /// like the pace previews ("50% of Claude Weekly is still unused").
    public static func reminderSample(rule: ReminderRule, kind: WindowKind, account: AccountKey, now: Date) -> NotificationContent {
        let deadline = now.addingTimeInterval(rule.leadInterval)
        let entry = UseItUpLedgerEntry(account: account, windowID: kind.persistentID, deadline: deadline, firedKeys: [rule.firingKey])
        let proposal = UseItUpProposal(account: account, kind: kind, deadline: deadline, resetPrecision: .exact,
                                       percentLeft: rule.threshold,
                                       dueRules: [rule], ledgerEntry: entry)
        return useItUp(proposal, providerName: account.providerID.displayName, accountLabel: nil, now: now)
    }

    /// R16: "ChatGPT banked a reset" / "{Account} now has N banked resets." With one ChatGPT
    /// account (`accountLabel` nil) the body reads "You now have N banked resets."
    public static func bankedReset(_ proposal: BankedResetProposal, accountLabel: String?) -> NotificationContent {
        let noun = proposal.count == 1 ? "banked reset" : "banked resets"
        let body = accountLabel.map { "\($0) now has \(proposal.count) \(noun)." }
            ?? "You now have \(proposal.count) \(noun)."
        return NotificationContent(
            identifier: "codex-banked.\(proposal.account.accountID.raw).\(proposal.count)",
            threadIdentifier: threadIdentifier(for: proposal.account),
            title: "\(ProviderID.codex.displayName) banked a reset",
            body: body,
            target: .init(account: proposal.account),
            calloutText: bankedResetText(count: proposal.count)
        )
    }

    public static func bankedResetText(count: Int) -> String { "Banked a reset, \(count) now" }
}
