import Foundation

/// An unset choice prefers a readable weekly window and reports the limit the meter uses.
/// Auto ranks limits by projected run-out. An explicit limit keeps its identity during fallback.
public struct MenuBarWindowResolver: Sendable {
    public let ledger: LedgerRowRecipe
    public let savedChoice: MenuBarMeterWindow?
    public let selected: LedgerRowRecipe.Window?
    public let reportedLimit: LedgerRowRecipe.Window?
    public let isMissingLimit: Bool

    public init(
        snapshot: UsageSnapshot, choice: MenuBarMeterWindow?, ledgerChoice: MenuBarWindowChoice,
        percentageMode: UsagePercentageMode, now: Date, showsCodexSparkCounters: Bool,
        showsAntigravityFiveHourWindows: Bool, paceTolerance: PaceTolerance = .default,
        isRemembered: Bool = false, lastReadAt: Date? = nil
    ) {
        savedChoice = choice
        ledger = LedgerRowRecipe(snapshot: snapshot, percentageMode: percentageMode, now: now,
                                 paceTolerance: paceTolerance, windowChoice: ledgerChoice,
                                 showsCodexSparkCounters: showsCodexSparkCounters,
                                 showsAntigravityFiveHourWindows: showsAntigravityFiveHourWindows,
                                 isRemembered: isRemembered, lastReadAt: lastReadAt)
        let leastLeft = ledger.windows.filter { $0.value.displayedPercentage != nil }
            .min { $0.value.window.percentRemaining < $1.value.window.percentRemaining }
        switch choice {
        case nil:
            let weekly = ledger.windows.first { $0.value.window.kind == .weekly }
                ?? ledger.windows.first(where: Self.isWeekly)
            selected = weekly?.value.displayedPercentage != nil ? weekly : leastLeft ?? weekly ?? ledger.primary
            reportedLimit = selected
            isMissingLimit = false
        case .auto:
            let key = AccountKey(providerID: snapshot.providerID, accountID: .primary)
            let candidates = PopoverSummaryRecipe.Candidate.readings(key: key, title: "", row: ledger)
            let tightest = PopoverSummaryRecipe.tightest(candidates: candidates, now: now, paceTolerance: paceTolerance)
            let kind = tightest?.candidate.window.kind
            selected = ledger.windows.first { $0.value.window.kind == kind } ?? leastLeft
            reportedLimit = nil
            isMissingLimit = false
        case .limit(let id):
            let reported = ledger.windows.first { $0.value.window.kind.persistentID == id }
            reportedLimit = reported
            isMissingLimit = reported?.value.displayedPercentage == nil
            selected = isMissingLimit ? leastLeft ?? reported : reported
        }
    }

    private static func isWeekly(_ cell: LedgerRowRecipe.Window) -> Bool {
        let kind = cell.value.window.kind
        if case .billingPeriod(let label, _) = kind { return label == WindowKind.weekly.shortLabel }
        return MenuBarPace.duration(for: kind) == MenuBarPace.duration(for: .weekly)
    }
}
