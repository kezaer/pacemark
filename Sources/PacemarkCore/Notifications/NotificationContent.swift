import Foundation

public enum SignOutBanner {
    public static let category = "account-sign-out"
    public static let action = "account-sign-out.sign-in"

    static func identifier(for episode: UUID) -> String { "\(category).\(episode.uuidString)" }

    /// "Claude signed out", or "Claude (Work) signed out" when the provider shows several
    /// accounts; the caller passes a label only then.
    public static func content(
        for account: AccountKey, accountLabel: String?, outcome: ProviderSetupOutcome, episode: UUID
    ) -> NotificationContent {
        let name = account.providerID.displayName
        return NotificationContent(
            identifier: identifier(for: episode),
            threadIdentifier: NotificationContent.threadIdentifier(for: account),
            title: "\(accountLabel.map { "\(name) (\($0))" } ?? name) signed out",
            body: outcome.message,
            categoryIdentifier: category,
            target: .init(account: account),
            calloutText: "Signed out, sign in again"
        )
    }
}

/// How a banner interrupts (P3/P4 §3.5, revising KTD10 for pace levels only). The app maps
/// it to `UNNotificationInterruptionLevel` and to the sound, and the foreground delegate
/// reads it back, so a silent level stays silent end to end (R2).
public enum NotificationLevel: String, Sendable, Equatable {
    /// With sound: reminders, banked resets and pace warnings.
    case active
    /// Silent: pace praise.
    case passive

    public var playsSound: Bool { self == .active }
}

/// A notification request, free of UserNotifications types so Core can build and test
/// it (KTD1). Payloads carry display names only (KTD12).
public struct NotificationContent: Sendable, Equatable {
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
    /// KTD12: `<provider>.<account>`, so Notification Center groups per account.
    public let threadIdentifier: String
    public let title: String
    public let body: String
    public let level: NotificationLevel
    /// The banner's action set (`PaceBannerCategory`), nil for none.
    public let categoryIdentifier: String?
    /// R8/R12: what a banner action needs, opaque (account keys, window ids and numbers only).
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
        level: NotificationLevel = .active, categoryIdentifier: String? = nil, payload: PaceBannerPayload? = nil,
        target: Target? = nil, calloutText: String? = nil,
        calloutExpiresAt: Date? = nil, calloutPaceMoment: PaceCoachMoment? = nil
    ) {
        self.identifier = identifier
        self.threadIdentifier = threadIdentifier
        self.title = title
        self.body = body
        self.level = level
        self.categoryIdentifier = categoryIdentifier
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
            calloutText: "\(proposal.percentLeft)% of \(proposal.kind.compactName) is still unused",
            calloutExpiresAt: proposal.deadline
        )
    }

    /// A sample of the first rule at its lead time, using the tightest reading the rule can cover.
    /// Fix round 2 (L3, VM2): rolling windows never sample a reminder, and `namesAccount: false`
    /// names the limit the way the pace previews do ("50% of Claude Weekly is still unused").
    public static func reminderPreview(
        rule: ReminderRule, scope: Set<ReminderScope>, candidates: [PopoverSummaryRecipe.Candidate], now: Date,
        paceTolerance: PaceTolerance = .default, namesAccount: Bool = true
    ) -> NotificationContent? {
        let eligible = candidates.filter { candidate in
            guard candidate.window.behavior == .scheduled else { return false }
            let kind = candidate.window.kind
            guard let family = UseItUpEvaluator.scope(for: kind, providerID: candidate.key.providerID),
                  scope.contains(family) else { return false }
            return UseItUpEvaluator.length(of: kind).map { $0 > rule.leadInterval } ?? true
        }
        guard let reading = PopoverSummaryRecipe.tightest(candidates: eligible, now: now, paceTolerance: paceTolerance)
        else { return nil }
        let candidate = reading.candidate
        let kind = candidate.window.kind
        let deadline = now.addingTimeInterval(rule.leadInterval)
        let percent = max(rule.threshold, Int(candidate.window.percentRemaining.rounded()))
        let entry = UseItUpLedgerEntry(
            account: candidate.key, windowID: kind.persistentID, deadline: deadline, firedKeys: [rule.firingKey]
        )
        let proposal = UseItUpProposal(
            account: candidate.key, kind: kind, deadline: deadline, percentLeft: percent, dueRules: [rule], ledgerEntry: entry
        )
        return useItUp(proposal, providerName: candidate.key.providerID.displayName,
                       accountLabel: namesAccount ? candidate.title : nil, now: now)
    }

    /// Fix round 3 (L1): a reminder sample at exactly the rule's threshold and lead time, named
    /// like the pace previews ("50% of Claude Weekly is still unused").
    public static func reminderSample(rule: ReminderRule, kind: WindowKind, account: AccountKey, now: Date) -> NotificationContent {
        let deadline = now.addingTimeInterval(rule.leadInterval)
        let entry = UseItUpLedgerEntry(account: account, windowID: kind.persistentID, deadline: deadline, firedKeys: [rule.firingKey])
        let proposal = UseItUpProposal(account: account, kind: kind, deadline: deadline, percentLeft: rule.threshold,
                                       dueRules: [rule], ledgerEntry: entry)
        return useItUp(proposal, providerName: account.providerID.displayName, accountLabel: nil, now: now)
    }

    /// R16: "Codex banked a reset" / "{Account} now has N banked resets." With one Codex
    /// account (`accountLabel` nil) the body reads "You now have N banked resets."
    public static func bankedReset(_ proposal: BankedResetProposal, accountLabel: String?) -> NotificationContent {
        let noun = proposal.count == 1 ? "banked reset" : "banked resets"
        let body = accountLabel.map { "\($0) now has \(proposal.count) \(noun)." }
            ?? "You now have \(proposal.count) \(noun)."
        return NotificationContent(
            identifier: "codex-banked.\(proposal.account.accountID.raw).\(proposal.count)",
            threadIdentifier: threadIdentifier(for: proposal.account),
            title: "Codex banked a reset",
            body: body,
            target: .init(account: proposal.account),
            calloutText: "Banked a reset, \(proposal.count) now"
        )
    }
}
