import Foundation

/// Which popover limits take their pace color. An unticked limit always draws in the
/// neutral ink, whatever its pace or remaining quota.
public enum PopoverPaceColoring {
    /// The choice a limit has until the user ticks or unticks it: weekly limits color by
    /// pace, short and per-model limits stay neutral. An account with no weekly limit colors
    /// every limit except the 5-hour one, so its billing period still shows its pace.
    public static func colorsByDefault(_ kind: WindowKind, among kinds: [WindowKind]) -> Bool {
        if isWeekly(kind) { return true }
        guard !kinds.contains(where: isWeekly) else { return false }
        return !isFiveHour(kind)
    }

    static func isWeekly(_ kind: WindowKind) -> Bool {
        kind == .weekly || AntigravityRowLabels.parse(kind)?.window == .weekly
    }

    static func isFiveHour(_ kind: WindowKind) -> Bool {
        kind == .fiveHour || AntigravityRowLabels.parse(kind)?.window == .fiveHour
    }

    /// Saved choices hold only departures from the default, bounded like hidden limits.
    static let limit = 32
}
