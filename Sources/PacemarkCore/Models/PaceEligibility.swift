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

    /// The meter's pace for `window`, or nil when the window has none: not live, an unused
    /// pool, or a deadline that has already passed.
    public static func pace(for window: UsageWindow, now: Date, paceTolerance: PaceTolerance) -> MenuBarPace? {
        guard window.freshness.isLive, !isUnusedPool(window, now: now),
              window.resetSchedule.deadline.map({ $0 > now }) ?? true
        else { return nil }
        return MenuBarPace(window: window, now: now, paceTolerance: paceTolerance)
    }

    /// The summary tiles keep listing an unused pool (it is the most available limit), with
    /// its value and no pace tier, exactly as before the extraction. Every other window uses
    /// `pace(for:)`.
    public static func summaryPace(for window: UsageWindow, now: Date, paceTolerance: PaceTolerance) -> MenuBarPace? {
        if let pace = pace(for: window, now: now, paceTolerance: paceTolerance) { return pace }
        guard window.freshness.isLive, isUnusedPool(window, now: now) else { return nil }
        return MenuBarPace(window: window.withResetSchedule(.unresolved(.elapsed)), now: now, paceTolerance: paceTolerance)
    }
}
