import Foundation

// P3/P4 package 2: pace banner copy (§3.6 as amended by R3) and the banner's action payload
// (§3.9, R8, R12). Plain facts, no exclamation marks; fast bodies give the projected run-out;
// W3 says "reports 0% left" unless the source says the limit is reached; a clock time only
// when the deadline's precision supports one.

/// One limit inside a proposed or submitted banner (R2). Everything the copy, the flush
/// recheck and the commit need, captured at the live merge that proposed it.
public struct PaceCoachMember: Sendable, Equatable {
    public let ref: PaceLimitRef
    public let moment: PaceCoachMoment
    public let cycleIndex: Int
    public let stintStartedAt: Date?
    public let evidenceAt: Date
    public let kind: WindowKind
    public let providerName: String
    /// Nil unless the provider shows more than one account (KTD8).
    public let accountLabel: String?
    public let reading: PaceCoachReading
    /// The stint's direction for P2 copy ("slowed" or "caught up").
    public let direction: MenuBarPace.Direction?
    public let revision: UInt64

    public init(
        ref: PaceLimitRef, moment: PaceCoachMoment, cycleIndex: Int, stintStartedAt: Date?, evidenceAt: Date,
        kind: WindowKind, providerName: String, accountLabel: String?, reading: PaceCoachReading,
        direction: MenuBarPace.Direction?, revision: UInt64
    ) {
        self.ref = ref
        self.moment = moment
        self.cycleIndex = cycleIndex
        self.stintStartedAt = stintStartedAt
        self.evidenceAt = evidenceAt
        self.kind = kind
        self.providerName = providerName
        self.accountLabel = accountLabel
        self.reading = reading
        self.direction = direction
        self.revision = revision
    }

    /// Deterministic and opaque (R2, R12): the owner token is random or a digest, never a path.
    public var id: String {
        let stint = stintStartedAt.map { String(Int64($0.timeIntervalSince1970)) } ?? "cycle"
        return "\(moment.rawValue).\(ref.owner.raw).\(ref.windowID).\(cycleIndex).\(stint)"
    }

    /// "Claude weekly", the popover's spoken name with the provider.
    public var limitName: String { UseItUpEvaluator.limitName(for: kind, providerName: providerName) }

    /// "Claude weekly (Work)", as the use-it-up reminders name a limit.
    public var subject: String { accountLabel.map { "\(limitName) (\($0))" } ?? limitName }
}

/// What a banner action carries (§3.9, R8): the limits it covers, by opaque owner token, window
/// id and cycle, so a click can be revalidated against the current owner and cycle. No label,
/// email or path. Serialized into the request's userInfo as one string.
public struct PaceBannerPayload: Sendable, Equatable, Codable {
    public struct Limit: Sendable, Equatable, Codable, Hashable {
        public let owner: String
        public let windowID: String
        public let cycleIndex: Int

        public init(owner: String, windowID: String, cycleIndex: Int) {
            self.owner = owner
            self.windowID = windowID
            self.cycleIndex = cycleIndex
        }
    }

    public let limits: [Limit]

    public init(limits: [Limit]) { self.limits = limits }

    public static let userInfoKey = "pace"

    public var userInfoValue: String {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    public init?(userInfoValue: String) {
        guard let data = userInfoValue.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(Self.self, from: data), !decoded.limits.isEmpty
        else { return nil }
        self = decoded
    }
}

/// The banner action sets (§3.9). A single-limit banner mutes directly; a grouped one opens a
/// chooser, because a notification action cannot ask which limit.
public enum PaceBannerCategory {
    public static let single = "pace.single"
    public static let grouped = "pace.grouped"

    public enum Action {
        public static let mute = "pace.mute"
        public static let chooseMute = "pace.mute.choose"
        public static let adjustLimits = "pace.adjust"
        public static let notificationSettings = "pace.settings"
    }

    public static let muteTitle = "Mute until reset"
    public static let chooseMuteTitle = "Mute until reset…"
    public static let adjustLimitsTitle = "Adjust pace limits…"
    public static let notificationSettingsTitle = "Notification Settings…"
}

public enum PaceCoachContent {
    /// §3.5: pace banners share one thread; reminders and banked notices keep their own.
    public static let threadIdentifier = "pace"
    /// §3.5: list at most three limits, then "and N more".
    public static let listedNames = 3

    /// One banner for `members` (all one category), with a deterministic identifier (R2).
    public static func banner(
        _ members: [PaceCoachMember], now: Date, timeZone: TimeZone = .current, locale: Locale = .current
    ) -> NotificationContent? {
        // Identifiers sort by member id (stable for the same members); copy follows the
        // engine's account order, so it never depends on the random owner tokens.
        let sorted = members.sorted { $0.id < $1.id }
        let presented = members.sorted { ($0.ref.slot.description, $0.ref.windowID) < ($1.ref.slot.description, $1.ref.windowID) }
        guard let first = presented.first else { return nil }
        let category = first.moment.category
        let text = presented.count == 1
            ? single(first, now: now, timeZone: timeZone, locale: locale)
            : grouped(presented)
        let payload = PaceBannerPayload(limits: presented.map {
            PaceBannerPayload.Limit(owner: $0.ref.owner.raw, windowID: $0.ref.windowID, cycleIndex: $0.cycleIndex)
        })
        return NotificationContent(
            identifier: "pace.\(category.rawValue).\(stableHash(sorted.map(\.id).joined(separator: "|")))",
            threadIdentifier: threadIdentifier,
            title: text.title,
            body: text.body,
            level: category.level,
            categoryIdentifier: sorted.count == 1 ? PaceBannerCategory.single : PaceBannerCategory.grouped,
            payload: payload
        )
    }

    // MARK: Single limit

    static func single(_ member: PaceCoachMember, now: Date, timeZone: TimeZone, locale: Locale) -> (title: String, body: String) {
        let reading = member.reading
        switch member.moment {
        case .usingVeryFast:
            return ("\(member.subject): using very fast", veryFastBody(reading))
        case .outOfQuotaEarly:
            let title = reading.isLimited ? "\(member.subject): limit reached" : "\(member.subject) reports 0% left"
            return (title, resetSentence(reading, now: now, timeZone: timeZone, locale: locale))
        case .backOnPace:
            let lead = member.direction == .slow ? "Usage caught up with an even rate." : "Usage slowed to an even rate."
            return ("\(member.subject) is back on pace", "\(lead) \(leftSentence(reading, now: now, timeZone: timeZone, locale: locale))")
        case .usingVerySlowly:
            return ("\(member.subject): using very slowly", leftSentence(reading, now: now, timeZone: timeZone, locale: locale))
        }
    }

    /// "At this rate it runs out in ~1d 4h, about 2d before it resets." The cycle-average
    /// projection the Ledger uses (PaceProjection's formula), so the banner matches the popover.
    static func veryFastBody(_ reading: PaceCoachReading) -> String {
        let remaining = Double(reading.remainingTenths) / 1_000
        guard let deadline = reading.deadline, let elapsed = reading.elapsed, elapsed > 0, remaining > 0, remaining < 1 else {
            return "\(percent(reading.remainingTenths)) left."
        }
        let used = 1 - remaining
        let timeToEmpty = reading.duration * elapsed * remaining / used
        let left = deadline.timeIntervalSince(reading.observedAt)
        guard timeToEmpty < left else { return "\(percent(reading.remainingTenths)) left." }
        return "At this rate it runs out in \(approximate(timeToEmpty)), about \(approximate(left - timeToEmpty, prefix: "")) before it resets."
    }

    /// "It resets Thursday at 09:00, in 2d 5h." A day-only deadline names the day (R3).
    static func resetSentence(_ reading: PaceCoachReading, now: Date, timeZone: TimeZone, locale: Locale) -> String {
        guard let deadline = reading.deadline else { return "It resets later." }
        if reading.resetPrecision == .day {
            return "It resets \(dayPhrase(deadline, now: now, timeZone: timeZone, locale: locale))."
        }
        let when = ResetClockFormatter.phrase(for: deadline, now: now, timeZone: timeZone, locale: locale,
                                              includesTimeOnDistantDates: true)
        return "It resets \(when), in \(Countdown.string(to: deadline, now: now))."
    }

    /// "46% left with 3d 2h to go." / "46% left until it resets on Thursday."
    static func leftSentence(_ reading: PaceCoachReading, now: Date, timeZone: TimeZone, locale: Locale) -> String {
        let left = percent(reading.remainingTenths)
        guard let deadline = reading.deadline else { return "\(left) left." }
        if reading.resetPrecision == .day {
            return "\(left) left until it resets \(dayPhrase(deadline, now: now, timeZone: timeZone, locale: locale))."
        }
        return "\(left) left with \(Countdown.string(to: deadline, now: now)) to go."
    }

    /// "today", "tomorrow", "on Thursday" or "on Dec 3": never a clock time.
    static func dayPhrase(_ date: Date, now: Date, timeZone: TimeZone, locale: Locale) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = locale
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? .max
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        formatter.locale = locale
        switch days {
        case 0: return "today"
        case 1: return "tomorrow"
        case 2...6:
            formatter.setLocalizedDateFormatFromTemplate("EEEE")
            return "on \(formatter.string(from: date))"
        default:
            formatter.setLocalizedDateFormatFromTemplate("MMMd")
            return "on \(formatter.string(from: date))"
        }
    }

    // MARK: Grouped

    /// §3.5 and R2: one banner for several limits, merged per account first ("Claude weekly and
    /// Opus weekly (Work)"), at most three names, then "and N more".
    static func grouped(_ members: [PaceCoachMember]) -> (title: String, body: String) {
        let moments = Set(members.map(\.moment))
        let count = members.count
        let title: String
        if moments == [.usingVeryFast] {
            title = "\(count) limits are using very fast"
        } else if moments == [.outOfQuotaEarly] {
            title = members.allSatisfy(\.reading.isLimited) ? "\(count) limits reached" : "\(count) limits report 0% left"
        } else if moments == [.backOnPace] {
            title = "\(count) limits are back on pace"
        } else {
            title = "\(count) limits need attention"
        }
        let mixed = moments.count > 1
        // Per account, in the order the account first appears.
        var order: [AccountKey] = []
        var byAccount: [AccountKey: [PaceCoachMember]] = [:]
        for member in members {
            if byAccount[member.ref.slot] == nil { order.append(member.ref.slot) }
            byAccount[member.ref.slot, default: []].append(member)
        }
        var listed = 0
        var segments: [String] = []
        for account in order {
            let accountMembers = byAccount[account] ?? []
            let shown = accountMembers.prefix(max(0, listedNames - listed))
            guard !shown.isEmpty else { break }
            listed += shown.count
            let names = shown.enumerated().map { index, member in
                let name = index == 0 ? member.limitName : member.kind.spokenName
                return mixed ? "\(name) (\(shortReason(member)))" : name
            }
            let joined = names.count > 1
                ? names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
                : names.first ?? ""
            segments.append(shown.first?.accountLabel.map { "\(joined) (\($0))" } ?? joined)
        }
        let extra = count - listed
        let list = segments.joined(separator: ", ") + (extra > 0 ? " and \(extra) more" : "")
        return (title, "\(list).")
    }

    static func shortReason(_ member: PaceCoachMember) -> String {
        switch member.moment {
        case .usingVeryFast: "very fast"
        case .outOfQuotaEarly: member.reading.isLimited ? "limit reached" : "0% left"
        case .backOnPace: "on pace"
        case .usingVerySlowly: "very slowly"
        }
    }

    // MARK: Formatting

    static func percent(_ remainingTenths: Int) -> String {
        remainingTenths % 10 == 0 ? "\(remainingTenths / 10)%" : String(format: "%.1f%%", Double(remainingTenths) / 10)
    }

    static func approximate(_ interval: TimeInterval, prefix: String = "~") -> String {
        let minutes = max(1, Int((interval / 60).rounded()))
        if minutes < 60 { return "\(prefix)\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "\(prefix)\(hours)h" }
        return hours % 24 == 0 ? "\(prefix)\(hours / 24)d" : "\(prefix)\(hours / 24)d \(hours % 24)h"
    }

    /// FNV-1a, 64-bit: stable across launches and platforms, unlike `Hasher`.
    static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }
}

// MARK: - Samples (Settings banner preview, `--render-notifications`)

extension PaceCoachContent {
    /// A representative member for `moment` on a `kind` limit, `elapsed` into the window that
    /// ends at `deadline`. Never a real reading: the preview and the renderer only show copy.
    public static func sampleMember(
        _ moment: PaceCoachMoment, kind: WindowKind = .weekly, providerName: String = "Claude", accountLabel: String? = nil,
        account: AccountKey = AccountKey(providerID: .claude, accountID: .primary), now: Date,
        duration: TimeInterval = 7 * 86_400, precision: ResetPrecision = .exact, limited: Bool = true, owner: String = "t:sample"
    ) -> PaceCoachMember {
        let (elapsed, used): (Double, Double) = switch moment {
        case .usingVeryFast: (0.30, 52)
        case .outOfQuotaEarly: (0.62, 100)
        case .backOnPace: (0.42, 40)
        case .usingVerySlowly: (0.60, 20)
        }
        let deadline = now.addingTimeInterval(duration * (1 - elapsed))
        let reading = PaceCoachReading(observedAt: now, usedPercent: used, deadline: deadline, duration: duration,
                                       resetPrecision: precision, isLimited: moment == .outOfQuotaEarly && limited)
        return PaceCoachMember(
            ref: PaceLimitRef(slot: account, owner: HistoryOwner(raw: owner), windowID: kind.persistentID),
            moment: moment, cycleIndex: 0, stintStartedAt: moment == .outOfQuotaEarly ? nil : now, evidenceAt: now,
            kind: kind, providerName: providerName, accountLabel: accountLabel, reading: reading,
            direction: moment == .backOnPace ? .fast : nil, revision: 0
        )
    }
}
