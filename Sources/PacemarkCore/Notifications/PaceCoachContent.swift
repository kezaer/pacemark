import Foundation

// P3/P4 package 2: pace banner copy (§3.6 as amended by R3) and the banner's action payload
// (§3.9, R8, R12). Plain facts, no exclamation marks; fast bodies give the projected run-out;
// W3 says "reports 0% left" unless the source says the limit is reached; a clock time only
// when the deadline's precision supports one. Fix round 1: every grouped item carries its own
// fact (M5), durations round by size with one hedge word (V9), mixed groups get a category
// title (V10) and every list puts "and" before its last item (L5).

/// One limit inside a proposed or submitted banner (R2). Everything the copy, the flush
/// recheck and the commit need, captured at the live merge that proposed it.
public struct PaceCoachMember: Sendable, Equatable {
    public let ref: PaceLimitRef
    public let moment: PaceCoachMoment
    /// A5: the coach record's lifetime token; a member from an earlier lifetime never commits.
    public let lifetime: String
    public let cycleIndex: Int
    public let stintStartedAt: Date?
    public let evidenceAt: Date
    public let kind: WindowKind
    public let providerName: String
    /// Nil unless the provider shows more than one account (KTD8). A3: refreshed from the
    /// display immediately before submission.
    public let accountLabel: String?
    public let reading: PaceCoachReading
    /// The stint's direction for P2 copy ("slowed" or "caught up").
    public let direction: MenuBarPace.Direction?
    public let revision: UInt64

    public init(
        ref: PaceLimitRef, moment: PaceCoachMoment, lifetime: String = "", cycleIndex: Int, stintStartedAt: Date?,
        evidenceAt: Date, kind: WindowKind, providerName: String, accountLabel: String?, reading: PaceCoachReading,
        direction: MenuBarPace.Direction?, revision: UInt64
    ) {
        self.ref = ref
        self.moment = moment
        self.lifetime = lifetime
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
    /// Fix round 2 (M1): carries the record lifetime, so a mute or withdrawal for one lifetime
    /// never matches a member of another.
    public var id: String {
        let stint = stintStartedAt.map { String(Int64($0.timeIntervalSince1970)) } ?? "cycle"
        return "\(moment.rawValue).\(ref.owner.raw).\(ref.windowID).\(lifetime).\(cycleIndex).\(stint)"
    }

    /// H1: the same member with the current reading, for copy written at flush.
    public func withReading(_ current: PaceCoachReading) -> PaceCoachMember {
        PaceCoachMember(ref: ref, moment: moment, lifetime: lifetime, cycleIndex: cycleIndex, stintStartedAt: stintStartedAt,
                        evidenceAt: evidenceAt, kind: kind, providerName: providerName, accountLabel: accountLabel,
                        reading: current, direction: direction, revision: revision)
    }

    /// "Claude Weekly", the popover's spoken name with the provider.
    public var limitName: String { UseItUpEvaluator.limitName(for: kind, providerName: providerName) }

    /// "Claude Weekly (Work)", as the use-it-up reminders name a limit.
    public var subject: String { accountLabel.map { "\(limitName) (\($0))" } ?? limitName }

    /// A3: the same member named as the display names its row now.
    public func relabelled(_ label: String?) -> PaceCoachMember {
        PaceCoachMember(ref: ref, moment: moment, lifetime: lifetime, cycleIndex: cycleIndex, stintStartedAt: stintStartedAt,
                        evidenceAt: evidenceAt, kind: kind, providerName: providerName, accountLabel: label,
                        reading: reading, direction: direction, revision: revision)
    }
}

/// What a banner action carries (§3.9, R8): the limits it covers, by opaque owner token, window
/// id, record lifetime and cycle, so a click can be revalidated against the current owner,
/// record and cycle. No label, email or path. Serialized into the request's userInfo as one
/// string.
public struct PaceBannerPayload: Sendable, Equatable, Codable {
    public struct Limit: Sendable, Equatable, Codable, Hashable {
        public let owner: String
        public let windowID: String
        public let cycleIndex: Int
        /// A5: the record lifetime the banner was about.
        public let lifetime: String

        public init(owner: String, windowID: String, cycleIndex: Int, lifetime: String = "") {
            self.owner = owner
            self.windowID = windowID
            self.cycleIndex = cycleIndex
            self.lifetime = lifetime
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            owner = try c.decode(String.self, forKey: .owner)
            windowID = try c.decode(String.self, forKey: .windowID)
            cycleIndex = try c.decode(Int.self, forKey: .cycleIndex)
            lifetime = try c.decodeIfPresent(String.self, forKey: .lifetime) ?? ""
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

    public static let muteTitle = "Mute Until Reset"
    public static let chooseMuteTitle = "Mute Until Reset…"
    public static let adjustLimitsTitle = "Adjust Pace Tolerance…"
    public static let notificationSettingsTitle = "Notification Settings…"
}

public enum PaceCoachContent {
    /// §3.5: pace banners share one thread; reminders and banked notices keep their own.
    public static let threadIdentifier = "pace"
    /// §3.5: list at most three limits, then "and N more".
    public static let listedNames = 3

    /// The identifier a banner for `members` is posted under (R2): deterministic, opaque.
    public static func identifier(for members: [PaceCoachMember]) -> String? {
        guard let first = members.first else { return nil }
        let ids = members.map(\.id).sorted()
        return "pace.\(first.moment.category.rawValue).\(stableHash(ids.joined(separator: "|")))"
    }

    /// One banner for `members` (all one category). N2: active if any member is.
    public static func banner(
        _ members: [PaceCoachMember], now: Date, timeZone: TimeZone = .current, locale: Locale = .current
    ) -> NotificationContent? {
        // Copy follows the engine's account order, so it never depends on random owner tokens.
        let presented = members.sorted { ($0.ref.slot.description, $0.ref.windowID) < ($1.ref.slot.description, $1.ref.windowID) }
        guard let first = presented.first, let id = Self.identifier(for: members) else { return nil }
        let singleLimit = presented.count == 1
        let text = singleLimit
            ? single(first, now: now, timeZone: timeZone, locale: locale)
            : grouped(presented, now: now, timeZone: timeZone, locale: locale)
        let payload = PaceBannerPayload(limits: presented.map {
            PaceBannerPayload.Limit(owner: $0.ref.owner.raw, windowID: $0.ref.windowID, cycleIndex: $0.cycleIndex,
                                    lifetime: $0.lifetime)
        })
        return NotificationContent(
            identifier: id,
            threadIdentifier: threadIdentifier,
            title: text.title,
            body: text.body,
            level: presented.contains { $0.moment.level == .active } ? .active : .passive,
            categoryIdentifier: singleLimit ? PaceBannerCategory.single : PaceBannerCategory.grouped,
            payload: payload,
            target: singleLimit ? .init(account: first.ref.slot, windowID: first.ref.windowID) : nil,
            calloutText: singleLimit ? calloutText(first) : nil,
            calloutExpiresAt: singleLimit ? first.reading.deadline : nil,
            calloutPaceMoment: singleLimit ? first.moment : nil
        )
    }

    public static func individualAlerts(
        _ members: [PaceCoachMember], now: Date, timeZone: TimeZone = .current, locale: Locale = .current
    ) -> [NotificationContent] {
        members.sorted { ($0.ref.slot.description, $0.ref.windowID) < ($1.ref.slot.description, $1.ref.windowID) }
            .compactMap { banner([$0], now: now, timeZone: timeZone, locale: locale) }
    }

    private static func calloutText(_ member: PaceCoachMember) -> String {
        let limit = member.kind.compactName
        switch member.moment {
        case .usingVeryFast:
            guard let projection = runOut(member.reading) else { return "\(limit) is running out fast" }
            let time = compactEstimate(projection.empty).replacingOccurrences(of: "\u{00A0}", with: " ")
            return "\(limit) runs out in about \(time)"
        case .outOfQuotaEarly:
            return member.reading.isLimited ? "\(limit) limit reached" : "\(limit) reports 0% left"
        case .backOnPace:
            return "\(limit) is back on pace"
        case .usingVerySlowly:
            return "\(limit) is barely used"
        }
    }

    // MARK: Single limit

    static func single(_ member: PaceCoachMember, now: Date, timeZone: TimeZone, locale: Locale) -> (title: String, body: String) {
        let reading = member.reading
        switch member.moment {
        case .usingVeryFast:
            return ("\(member.subject) is running out fast", veryFastBody(reading))
        case .outOfQuotaEarly:
            let title = reading.isLimited ? "\(member.subject): limit reached" : "\(member.subject) reports 0% left"
            return (title, resetSentence(reading, now: now, timeZone: timeZone, locale: locale))
        case .backOnPace:
            let lead = member.direction == .slow ? "Usage caught up with an even rate." : "Usage slowed to an even rate."
            return ("\(member.subject) is back on pace", "\(lead) \(leftSentence(reading, now: now, timeZone: timeZone, locale: locale))")
        case .usingVerySlowly:
            return ("\(member.subject) is barely used", leftSentence(reading, now: now, timeZone: timeZone, locale: locale))
        }
    }

    /// The cycle-average projection the Ledger uses (PaceProjection's formula), so the banner
    /// matches the popover. Nil when it does not run out before the reset.
    static func runOut(_ reading: PaceCoachReading) -> (empty: TimeInterval, beforeReset: TimeInterval)? {
        let remaining = Double(reading.remainingTenths) / 1_000
        guard let deadline = reading.deadline, let elapsed = reading.elapsed, elapsed > 0, remaining > 0, remaining < 1 else {
            return nil
        }
        let timeToEmpty = reading.duration * elapsed * remaining / (1 - remaining)
        let left = deadline.timeIntervalSince(reading.observedAt)
        guard timeToEmpty < left else { return nil }
        return (timeToEmpty, left - timeToEmpty)
    }

    /// "At this rate it runs out in about 1 day 22 hours, about 2 days 23 hours before it resets."
    static func veryFastBody(_ reading: PaceCoachReading) -> String {
        guard let runOut = runOut(reading) else { return "\(percent(reading.remainingTenths)) left." }
        return "At this rate it runs out in about \(estimate(runOut.empty)), about \(estimate(runOut.beforeReset)) before it resets."
    }

    /// "It resets Thursday at 9:00 AM, in 2 days 5 hours." A day-only deadline names the day (R3).
    static func resetSentence(_ reading: PaceCoachReading, now: Date, timeZone: TimeZone, locale: Locale) -> String {
        guard let deadline = reading.deadline else { return "It resets later." }
        if reading.resetPrecision == .day {
            return "It resets \(dayPhrase(deadline, now: now, timeZone: timeZone, locale: locale))."
        }
        let when = ResetClockFormatter.phrase(for: deadline, now: now, timeZone: timeZone, locale: locale,
                                              includesTimeOnDistantDates: true)
        return "It resets \(when), in \(countdown(to: deadline, now: now))."
    }

    /// "46% left with 3 days 2 hours to go." / "46% left until it resets on Thursday."
    static func leftSentence(_ reading: PaceCoachReading, now: Date, timeZone: TimeZone, locale: Locale) -> String {
        let left = percent(reading.remainingTenths)
        guard let deadline = reading.deadline else { return "\(left) left." }
        if reading.resetPrecision == .day {
            return "\(left) left until it resets \(dayPhrase(deadline, now: now, timeZone: timeZone, locale: locale))."
        }
        return "\(left) left with \(countdown(to: deadline, now: now)) to go."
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

    /// The reset as an item names it, by precision (M5): an exact or minute deadline keeps its
    /// clock time ("today at 4:00 PM", "Friday at 9:00 AM", "Jan 10 at 9:00 AM"); a day-only one
    /// names the day. Never a comma, so items list cleanly.
    static func resetPhrase(_ reading: PaceCoachReading, now: Date, timeZone: TimeZone, locale: Locale) -> String? {
        guard let deadline = reading.deadline else { return nil }
        if reading.resetPrecision == .day { return dayPhrase(deadline, now: now, timeZone: timeZone, locale: locale) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = locale
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: deadline)).day ?? .max
        guard days > 6 else {
            return ResetClockFormatter.phrase(for: deadline, now: now, timeZone: timeZone, locale: locale, calendar: calendar)
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        formatter.locale = locale
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        let day = formatter.string(from: deadline)
        formatter.setLocalizedDateFormatFromTemplate("jmm")
        return "\(day) at \(formatter.string(from: deadline))"
    }

    // MARK: Grouped

    /// §3.5, R2, M5: one banner for several limits. Limits are grouped per account (the account
    /// is named once, then each limit with its own fact), at most three limits in all, then
    /// "and N more"; "and" goes before the last item of every list (L5).
    static func grouped(_ members: [PaceCoachMember], now: Date, timeZone: TimeZone, locale: Locale) -> (title: String, body: String) {
        let moments = Set(members.map(\.moment))
        let count = members.count
        let title: String
        if moments == [.usingVeryFast] {
            title = "\(count) limits are running out fast"
        } else if moments == [.outOfQuotaEarly] {
            let limited = members.filter(\.reading.isLimited).count
            // M5: a group whose sources disagree never claims every member reports zero.
            // VN3 (fix round 3): no "limits … their limit".
            title = limited == count ? "\(count) limits ran out"
                : limited == 0 ? "\(count) limits report 0% left" : "\(count) limits ran out or report 0% left"
        } else if moments == [.backOnPace] {
            title = "\(count) limits are back on pace"
        } else {
            // V10: a mixed group is titled by its category.
            switch members[0].moment.category {
            case .warning: title = "\(count) limits need attention"
            case .praise: title = "\(count) limits are on track"
            case .info: title = "\(count) limit updates"
            }
        }
        var order: [AccountKey] = []
        var byAccount: [AccountKey: [PaceCoachMember]] = [:]
        for member in members {
            if byAccount[member.ref.slot] == nil { order.append(member.ref.slot) }
            byAccount[member.ref.slot, default: []].append(member)
        }
        var listed = 0
        var segments: [String] = []
        for account in order {
            let shown = (byAccount[account] ?? []).prefix(max(0, listedNames - listed))
            guard let first = shown.first else { break }
            listed += shown.count
            if shown.count == 1 {
                segments.append(item(first, name: first.subject, now: now, timeZone: timeZone, locale: locale))
            } else {
                let accountName = first.accountLabel.map { "\(first.providerName) (\($0))" } ?? first.providerName
                // Names as the popover rows show them ("5h", "Weekly"), so one sentence never mixes styles.
                let items = shown.map { item($0, name: $0.kind.bannerName, now: now, timeZone: timeZone, locale: locale) }
                segments.append("\(accountName): \(list(items, more: 0))")
            }
        }
        let extra = count - listed
        // L5 / VN1 (fix round 3): two parts join with " and "; three or more with semicolons, the
        // last with "; and". VN2: "2 more" never breaks between its words.
        let parts = segments + (extra > 0 ? ["\(extra)\u{00A0}more"] : [])
        let body: String = switch parts.count {
        case 0: ""
        case 1: parts[0]
        case 2: "\(parts[0]) and \(parts[1])"
        default: parts.dropLast().joined(separator: "; ") + "; and " + (parts.last ?? "")
        }
        return (title, body + ".")
    }

    /// One grouped item: the limit, named as given, and the fact its moment supports.
    static func item(_ member: PaceCoachMember, name: String, now: Date, timeZone: TimeZone, locale: Locale) -> String {
        let reading = member.reading
        switch member.moment {
        case .usingVeryFast:
            return runOut(reading).map { "\(name) runs out in about \(estimate($0.empty))" } ?? "\(name) is running out fast"
        case .outOfQuotaEarly:
            let state = reading.isLimited ? "is at its limit" : "reports 0% left"
            return resetPhrase(reading, now: now, timeZone: timeZone, locale: locale).map {
                reading.resetPrecision == .day ? "\(name) \(state) until it resets \($0)" : "\(name) \(state) until \($0)"
            } ?? "\(name) \(state)"
        case .backOnPace:
            return "\(name) has \(percent(reading.remainingTenths)) left"
        case .usingVerySlowly:
            return "\(name) is barely used"
        }
    }

    /// L5: "A and B", "A, B and C", "A, B, C and 2 more".
    static func list(_ items: [String], more: Int) -> String {
        let all = more > 0 ? items + ["\(more)\u{00A0}more"] : items
        guard all.count > 1 else { return all.first ?? "" }
        return all.dropLast().joined(separator: ", ") + " and " + (all.last ?? "")
    }

    // MARK: Formatting

    static func percent(_ remainingTenths: Int) -> String {
        remainingTenths % 10 == 0 ? "\(remainingTenths / 10)%" : String(format: "%.1f%%", Double(remainingTenths) / 10)
    }

    /// V9: under an hour, minutes to the nearest 5; under 6 hours, hours and minutes to the
    /// nearest 5; under a day, the nearest hour; then days and hours. Fix round 2 (L2, P2): each
    /// band rounds once, from seconds, and the band is chosen after rounding (59 min → "1 hour").
    /// Banner bodies are full sentences, so units are spelled out ("about 1 day 22 hours").
    static func estimate(_ interval: TimeInterval) -> String {
        Countdown.spelledDuration(compactEstimate(interval))
    }

    static func compactEstimate(_ interval: TimeInterval) -> String {
        let seconds = max(0, interval)
        let fives = max(1, Int((seconds / 300).rounded())) * 5
        if fives < 60 { return "\(fives)m" }
        if fives < 6 * 60 { return fives % 60 == 0 ? "\(fives / 60)h" : "\(fives / 60)h\u{00A0}\(fives % 60)m" }
        let hours = Int((seconds / 3_600).rounded())
        if hours < 24 { return "\(hours)h" }
        return hours % 24 == 0 ? "\(hours / 24)d" : "\(hours / 24)d\u{00A0}\(hours % 24)h"
    }

    /// VN2: a countdown ("2 days 16 hours") never breaks between its units.
    static func countdown(to deadline: Date, now: Date) -> String {
        Countdown.spelledDuration(Countdown.string(to: deadline, now: now))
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
    /// A representative member for `moment` on a `kind` limit. Never a real reading: the
    /// preview and the renderer only show copy.
    public static func sampleMember(
        _ moment: PaceCoachMoment, kind: WindowKind = .weekly, providerName: String = "Claude", accountLabel: String? = nil,
        account: AccountKey = AccountKey(providerID: .claude, accountID: .primary), now: Date,
        duration: TimeInterval = 7 * 86_400, precision: ResetPrecision = .exact, limited: Bool = true, owner: String = "t:sample",
        direction: MenuBarPace.Direction = .fast
    ) -> PaceCoachMember {
        let (elapsed, used): (Double, Double) = switch moment {
        case .usingVeryFast: (0.30, 52)
        case .outOfQuotaEarly: (0.62, 100)
        case .backOnPace: (0.42, 40)
        case .usingVerySlowly: (0.60, 20)
        }
        // Whole minutes and a deadline on the hour, so sample copy reads like a real reset.
        let deadline = Date(timeIntervalSince1970: ((now.timeIntervalSince1970 + duration * (1 - elapsed)) / 3_600).rounded() * 3_600)
        let reading = PaceCoachReading(observedAt: now, usedPercent: used, deadline: deadline, duration: duration,
                                       resetPrecision: precision, isLimited: moment == .outOfQuotaEarly && limited)
        return PaceCoachMember(
            ref: PaceLimitRef(slot: account, owner: HistoryOwner(raw: owner), windowID: kind.persistentID),
            moment: moment, lifetime: "sample", cycleIndex: 0, stintStartedAt: moment == .outOfQuotaEarly ? nil : now,
            evidenceAt: now, kind: kind, providerName: providerName, accountLabel: accountLabel, reading: reading,
            direction: moment == .backOnPace ? direction : nil, revision: 0
        )
    }
}
