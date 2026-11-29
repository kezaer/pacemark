import Foundation

/// P3/P4 §0.1 and fix round 1 (M4): the one rule for when a window has a pace, shared by the
/// Ledger row, the popover summary tiles and the pace coach, so a banner can never disagree
/// with the meter. Extracted from `LedgerRowRecipe`.
public enum PaceEligibility {
    /// Antigravity reports an elapsed reset for a full pool nobody has used yet ("Available").
    /// A later reported deadline stays valid even when the pool is full.
    public static func isUnusedPool(_ window: UsageWindow, now: Date) -> Bool {
        AntigravityRowLabels.parse(window.kind) != nil
            && window.utilization == 0
            && !(window.resetSchedule.deadline.map { $0 > now } ?? false)
    }

    /// The deadline the meter uses: none for an unused pool, else the reported one.
    public static func effectiveDeadline(for window: UsageWindow, now: Date) -> Date? {
        isUnusedPool(window, now: now) ? nil : window.resetSchedule.deadline
    }

    /// R7 (fix round 3, replacing round 2's M14 choice): the one rolling-window policy. A
    /// rolling window (OpenCode's 5-hour) has no pace tier anywhere, on the meter or in the pace
    /// coach. It never ends a cycle, so "elapsed" against its moving deadline means nothing
    /// (28% used read as red fast at e = 0), a mute until reset would never lift, and per-cycle
    /// caps would become lifetime caps. The meter colours it by the fixed severity bands, as
    /// any window without pace evidence; its weekly and monthly siblings keep their tiers.
    public static func allowsTier(_ behavior: WindowBehavior) -> Bool {
        switch behavior {
        case .scheduled: true
        case .rolling: false
        }
    }

    /// The meter's pace for `window`, or nil when the window has none: not live, rolling, an
    /// unused pool, or a deadline that has already passed.
    public static func pace(for window: UsageWindow, now: Date, paceTolerance: PaceTolerance) -> MenuBarPace? {
        guard window.freshness.isLive, allowsTier(window.behavior), !isUnusedPool(window, now: now),
              window.resetSchedule.deadline.map({ $0 > now }) ?? true
        else { return nil }
        return MenuBarPace(window: window, now: now, paceTolerance: paceTolerance)
    }

    /// The raw-quota and countdown selection (Auto, Tightest, Next reset) keeps listing an
    /// unused pool (it is the most available limit) and, F1 (fix round 4), a live rolling
    /// window, both with their value and no pace tier. Without a tier there is no rate
    /// projection, so a rolling window ranks by remaining quota, and an exhausted one still
    /// projects as empty now. Every other window uses `pace(for:)`.
    public static func summaryPace(for window: UsageWindow, now: Date, paceTolerance: PaceTolerance) -> MenuBarPace? {
        if let pace = pace(for: window, now: now, paceTolerance: paceTolerance) { return pace }
        guard window.freshness.isLive, isUnusedPool(window, now: now) || !allowsTier(window.behavior) else { return nil }
        return MenuBarPace(window: window.withResetSchedule(.unresolved(.elapsed)), now: now, paceTolerance: paceTolerance)
    }
}
