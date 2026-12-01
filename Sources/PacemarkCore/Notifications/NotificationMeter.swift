import Foundation

/// A banner's reading at evaluation or flush time. The system request uses it only
/// for artwork, so it never becomes part of the banner's action payload.
public struct NotificationMeter: Sendable, Equatable {
    public let provider: ProviderID
    public let senderName: String
    public let remaining: UsageDisplayValue?
    public let pace: MenuBarPace?
    public let isSignedOut: Bool

    init(provider: ProviderID, kind: WindowKind? = nil, remaining: UsageDisplayValue? = nil, pace: MenuBarPace? = nil,
         isSignedOut: Bool = false) {
        self.provider = provider
        senderName = kind.map { UseItUpEvaluator.limitName(for: $0, providerName: provider.displayName) }
            ?? provider.displayName
        self.remaining = remaining
        self.pace = pace
        self.isSignedOut = isSignedOut
    }

    public init(provider: ProviderID, window: UsageWindow?, now: Date, tolerance: PaceTolerance = .default) {
        let live = window.flatMap { $0.freshness.isLive ? $0 : nil }
        self.init(provider: provider, kind: window?.kind, remaining: live.flatMap(UsageDisplayValue.init(window:)),
                  pace: live.flatMap { PaceEligibility.pace(for: $0, now: now, paceTolerance: tolerance) })
    }

    public func gauge(percentageMode: UsagePercentageMode) -> MenuBarMeter {
        let percentage = remaining.map { percentageMode == .used ? 100 - $0.percentRemaining : $0.percentRemaining }
        return MenuBarMeter(
            summary: MenuBarSummary(text: percentage.map { "\(Int($0.rounded()))%" } ?? "—", providerID: provider,
                                    detail: nil, isNeutral: percentage == nil, percentageMode: percentageMode,
                                    severity: remaining?.severity ?? .healthy, needsAttention: isSignedOut),
            fill: percentage.map { $0 / 100 }, isLiveReading: percentage != nil,
            glyph: .providerMark(provider), pace: pace
        )
    }

    static func bankedReset(
        snapshot: UsageSnapshot, account: AccountKey, now: Date, tolerance: PaceTolerance
    ) -> Self {
        let windows = snapshot.windows.filter {
            $0.freshness.isLive && PlanCapsulePresentation.resetsWithBankedCredit($0.kind)
                && UsageDisplayValue(window: $0) != nil
        }
        let candidates = windows.map { PopoverSummaryRecipe.Candidate(key: account, title: "", window: $0) }
        let window = PopoverSummaryRecipe.tightest(candidates: candidates, now: now, paceTolerance: tolerance)?.candidate.window
            ?? windows.min { $0.percentRemaining < $1.percentRemaining }
        return Self(provider: .codex, window: window, now: now, tolerance: tolerance)
    }
}

extension PaceCoachContent {
    static func meter(for members: [PaceCoachMember], tolerance: PaceTolerance) -> NotificationMeter? {
        // Exhaustion takes priority, then the earliest projected run-out. When there is
        // no projection (or a tie), the member with less remaining quota represents the group.
        func urgency(_ member: PaceCoachMember) -> (TimeInterval, Int) {
            let reading = member.reading
            let exhausted = reading.isLimited || reading.remainingTenths == 0
            return (exhausted ? 0 : runOut(reading)?.empty ?? .infinity, reading.remainingTenths)
        }
        guard let member = members.min(by: { urgency($0) < urgency($1) }) else { return nil }
        let reading = member.reading
        return NotificationMeter(provider: member.ref.slot.providerID, kind: member.kind,
                                 remaining: UsageDisplayValue(percentRemaining: Double(reading.remainingTenths) / 10),
                                 pace: reading.pace(tolerance))
    }
}
