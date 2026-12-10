import Foundation

/// One meter a Compact account row draws. The window keeps its own per-window freshness, so
/// a retained stale row stays stale and an unavailable one keeps its label but no value.
public struct CompactAccountRowWindow: Sendable, Equatable {
    public let window: UsageWindow
    /// R11: the row's visible window name — "5h", "wk", a Cursor pool or a Grok period.
    public let shortLabel: String
    /// KTD6.2: the printed integer in the chosen mode, from the same `UsageMeterReading`
    /// every popover row reads. Nil when the row hides its value (unavailable, non-finite).
    public let displayedPercentage: Int?

    public init(window: UsageWindow, shortLabel: String, displayedPercentage: Int?) {
        self.window = window
        self.shortLabel = shortLabel
        self.displayedPercentage = displayedPercentage
    }
}

/// KTD7: what one account's Compact row shows. Pure and SwiftUI-free; the popover lays it out.
///
/// R15: an account that is not showing live or stale usage keeps its Standard section, so
/// Compact never hides an action. Snapshot states that render an action in Standard are
/// decided here; app-only state the snapshot cannot carry (an active setup session, provider
/// capability recovery) arrives as `requiresStandardSection`.
public struct CompactAccountRowRecipe: Sendable, Equatable {
    public enum Content: Sendable, Equatable {
        case meters
        /// The first reading has not landed and no session owns the row.
        case skeleton
        case standardFallback
    }

    /// R11: at most two meters per row.
    public static let maximumShownWindows = 2

    public let content: Content
    private let shownCells: [PlacedCell]
    public var shownWindows: [CompactAccountRowWindow] { shownCells.map(\.window) }
    /// R12: the "+N" count — windows the row has no room for.
    public let overflowCount: Int
    /// R14: the Micro twin of the user's meter style.
    public let meterStyle: MeterStyle
    /// A transient-stale snapshot draws its meters dimmed, as Standard's `bars(dimmed:)` does.
    public let isDimmed: Bool
    /// R12/R13: every window, overflowed ones included, one per line with its reset text.
    /// Empty when the row draws no meters.
    public let tooltip: String
    /// R12/R13: every window with its value, state and reset text. Empty when the row draws
    /// no meters.
    public let accessibilityValue: String
    /// Default-login plan U8 (R7): set only on a remembered account's row, where it takes the
    /// place of "Stale" in the tooltip and VoiceOver label. Nil on every engine row.
    public let lastReadLabel: String?
    /// U8: true for a remembered account's row, whatever its freshness.
    public let isRemembered: Bool

    public var fallsBackToStandard: Bool { content == .standardFallback }

    /// A cached window past its reset no longer holds its amount, so every surface prints no
    /// number for it (the reset cell says "Reset …" instead), even before the aging pass has
    /// turned it unavailable. Applies to a remembered row (U8, R8) and to a stale or failed
    /// reading alike; a live window is the engine's to refresh. An unused pool keeps its value:
    /// a full pool is still full after its reset, and its reset cell names no deadline either
    /// (`PaceEligibility.effectiveDeadline`).
    static func hidingPassedValue(_ window: UsageWindow, reading: ReadingHealth, now: Date) -> UsageWindow {
        let cached = reading.isRemembered || reading.failure != nil || !window.freshness.isLive
        guard cached, !window.freshness.isUnavailable,
              let deadline = PaceEligibility.effectiveDeadline(for: window, now: now), !(deadline > now)
        else { return window }
        return window.withFreshness(.unavailable(since: deadline))
    }

    /// The row's one state word for its tooltip and VoiceOver label: "Last read …" on a
    /// remembered row (U8, R7), "Stale" on a dimmed engine row, nil otherwise. A remembered
    /// row never says "Stale".
    public var rowStateLabel: String? {
        guard content == .meters else { return nil }
        if isRemembered { return lastReadLabel }
        return isDimmed ? AccountHealth.staleLabel : nil
    }

    /// - Parameters:
    ///   - snapshot: the account's snapshot. Order does not matter; Spark filtering is
    ///     re-applied here so an unfiltered snapshot cannot leak a row Standard hides.
    ///   - showsCodexSparkCounters: the caller’s display preference, the flag
    ///     `appDisplaySnapshot(for:)` filters the Standard bars with.
    ///   - showsAntigravityFiveHourWindows: the compatibility flag, the
    ///     other switch `appDisplaySnapshot(for:)` filters with.
    ///   - isRemembered: U8, the row is an account the default login left. Its tooltip
    ///     names when it was last read and, per window, its reset (`ResetPresentation`).
    ///   - lastReadAt: U8, when a remembered account was last read; the snapshot's capture
    ///     time stands in when absent.
    public init(
        snapshot: UsageSnapshot,
        meterStyle: MeterStyle,
        percentageMode: UsagePercentageMode,
        now: Date,
        requiresStandardSection: Bool,
        showsCodexSparkCounters: Bool,
        showsAntigravityFiveHourWindows: Bool = true,
        isRemembered: Bool = false,
        lastReadAt: Date? = nil,
        timeZone: TimeZone = .current,
        locale: Locale = .current
    ) {
        let reading = ReadingHealth(snapshot: snapshot, isRemembered: isRemembered)
        self.meterStyle = Self.microTwin(of: meterStyle)
        self.isDimmed = !reading.isLive
        self.isRemembered = isRemembered
        self.lastReadLabel = isRemembered
            ? Countdown.lastReadLabel(capturedAt: lastReadAt ?? snapshot.capturedAt, now: now)
            : nil

        var windows = Self.visibleWindows(
            in: snapshot,
            showsCodexSparkCounters: showsCodexSparkCounters,
            showsAntigravityFiveHourWindows: showsAntigravityFiveHourWindows
        )
        windows = windows.map { Self.hidingPassedValue($0, reading: reading, now: now) }

        let content = Self.content(
            health: reading.status, hasWindows: !windows.isEmpty, requiresStandardSection: requiresStandardSection
        )
        guard content == .meters else {
            self.content = content
            self.shownCells = []
            self.overflowCount = 0
            self.tooltip = ""
            self.accessibilityValue = ""
            return
        }

        self.content = content
        let shown = snapshot.providerID == .antigravity
            ? Self.onePerAntigravityPool(from: windows)
            : Self.shownWindows(from: windows)
        self.overflowCount = windows.count - shown.count

        let dimmed = isDimmed
        func reset(for window: UsageWindow) -> ResetPresentation {
            ResetPresentation(window: window, now: now, health: reading,
                              timeZone: timeZone, locale: locale)
        }
        shownCells = shown.map { window in
            let cell = CompactAccountRowWindow(
                window: window,
                shortLabel: Self.shortLabel(for: window.kind),
                displayedPercentage: UsageMeterReading(window: window).roundedPercentage(for: percentageMode)
            )
            return PlacedCell(window: cell, ownLabel: nil, reset: reset(for: window))
        }
        let resets = windows.map { reset(for: $0) }
        let lines = zip(windows, resets).map { window, reset in
            Self.windowDescription(window, reset: reset, percentageMode: percentageMode, dimmed: dimmed)
        }
        self.tooltip = lines.map(\.tooltip).joined(separator: "\n")
        self.accessibilityValue = lines.map(\.spoken).joined(separator: "; ")
    }

    /// One Compact cell under a header column. `ownLabel` is set when the window sits under a
    /// column that names another kind (a neighbour's row chose the header), so the cell names
    /// itself instead of reading as the column's window (KTD15: a limit can move a window
    /// into a slot its neighbours don't show).
    public struct PlacedCell: Sendable, Equatable {
        public let window: CompactAccountRowWindow
        public let ownLabel: String?
        public let reset: ResetPresentation
    }

    /// The shown windows under the card header's columns: each under its own kind, then any
    /// left over in the first empty column, so nothing the recipe shows is dropped. With no
    /// columns, the shown windows in order with no labels of their own.
    public func placedWindows(columns: [WindowKind]) -> [PlacedCell?] {
        guard !columns.isEmpty else { return shownCells.map(Optional.some) }
        var placed = columns.map { kind in
            shownCells.first { $0.window.window.kind.persistentID == kind.persistentID }
        }
        let used = Set(placed.compactMap { $0?.window.window.kind.persistentID })
        for cell in shownCells where !used.contains(cell.window.window.kind.persistentID) {
            if let gap = placed.firstIndex(where: { $0 == nil }) {
                placed[gap] = PlacedCell(window: cell.window, ownLabel: cell.window.shortLabel, reset: cell.reset)
            }
        }
        return placed
    }

    // MARK: - Decisions

    /// R14: format Micro, the shape the user currently *sees* — a stored Full + Tube renders
    /// as Chip (`GaugeShape.resolved(for:)`), so its twin is a Micro Chip, matching
    /// `InAppDisplayTile` — and the fill unchanged.
    public static func microTwin(of style: MeterStyle) -> MeterStyle {
        MeterStyle(format: .micro, shape: style.resolvedShape, fill: style.fill)
    }

    private static func content(
        health: AccountHealth,
        hasWindows: Bool,
        requiresStandardSection: Bool
    ) -> Content {
        if requiresStandardSection { return .standardFallback }
        switch health {
        case .pending:
            // `AccountSectionView.sessionOwnedRow`: with no session owning it, a pending row
            // is the skeleton. A session-owned pending row arrives with the app flag set.
            return .skeleton
        case .signedOut, .needsAction, .planStatus, .transientStale(.providerSetup):
            // Recovery controls need the Standard row.
            return .standardFallback
        case .live, .transientStale, .remembered:
            // Standard's "No usage data" line has no Compact equivalent to draw.
            return hasWindows ? .meters : .standardFallback
        }
    }

    /// KTD15: two windows in source order, except that a live or stale window at 100% used
    /// (a limited one included) takes a shown slot from the shown window with the most room.
    /// With nothing at its limit this is exactly the first two, so labels never move until a
    /// limit is hit. Unavailable windows never take a slot, and a window at its limit is never
    /// displaced. The chosen pair keeps source order. The row stays one line either way: a
    /// usage state never sends it to the Standard section.
    static func shownWindows(from windows: [UsageWindow]) -> [UsageWindow] {
        var shown = Array(windows.indices.prefix(maximumShownWindows))
        for candidate in windows.indices.dropFirst(maximumShownWindows) where isAtLimit(windows[candidate]) {
            let replaceable = shown.indices.filter { !isAtLimit(windows[shown[$0]]) }
            // An unavailable shown window has no number to keep, so it counts as all room.
            guard let roomiest = replaceable.max(by: { room(windows[shown[$0]]) < room(windows[shown[$1]]) })
            else { break }
            shown[roomiest] = candidate
        }
        return shown.sorted().map { windows[$0] }
    }

    /// Antigravity's two pools each report a 5-hour and a weekly row, and the provider emits
    /// each pool's tighter row first. Compact shows that first row of each pool, so the two
    /// meters are the two pools rather than one pool's pair. The rows in one pool share a
    /// limit, so its tighter row is also the one at its limit first: no swap is needed.
    static func onePerAntigravityPool(from windows: [UsageWindow]) -> [UsageWindow] {
        var pools: Set<String> = []
        let shown = windows.filter { window in
            guard let pool = antigravityPool(of: window.kind) else { return false }
            return pools.insert(pool).inserted
        }
        return Array(shown.prefix(maximumShownWindows))
    }

    private static func antigravityPool(of kind: WindowKind) -> String? {
        guard case .other(let label) = kind else { return nil }
        return AntigravityRowLabels.parse(label)?.pool.rawValue
    }

    static func isAtLimit(_ window: UsageWindow) -> Bool {
        !window.freshness.isUnavailable && window.utilization.isFinite && window.utilization >= 100
    }

    private static func room(_ window: UsageWindow) -> Double {
        window.freshness.isUnavailable || !window.utilization.isFinite ? .infinity : window.percentRemaining
    }

    /// The Standard stack's display order: session, week or billing period, then model rows.
    /// Mac store callers supply snapshots with the Antigravity pool already filtered.
    static func visibleWindows(
        in snapshot: UsageSnapshot,
        showsCodexSparkCounters: Bool,
        showsAntigravityFiveHourWindows: Bool = true
    ) -> [UsageWindow] {
        let ordered = AntigravityFiveHourWindows.visibleWindows(
            snapshot.fiveHourFirst().windows,
            providerID: snapshot.providerID,
            showsFiveHourWindows: showsAntigravityFiveHourWindows
        )
        guard snapshot.providerID == .codex, !showsCodexSparkCounters else { return ordered }
        return ordered.filter { !$0.kind.isCodexSparkCounter }
    }

    /// R11: the visible label. 5-hour and weekly read "5h" and "wk". Cursor's pools take their
    /// provider-local names ("Models", "Other Models"), since
    /// the row's identity already says Cursor; "Included" is already short. Grok's billing
    /// periods shorten the same way weekly does ("wk", "mo"). Model rows and unknown windows
    /// keep the name the popover already prints (`compactName`: "Fable", "14d").
    public static func shortLabel(for kind: WindowKind) -> String {
        switch kind {
        case .fiveHour:
            return "5h"
        case .weekly:
            return "wk"
        case .billingPeriod(let label, _):
            switch label {
            case "Weekly": return "wk"
            case "Monthly": return "mo"
            default: return kind.poolDisplayName() ?? label
            }
        case .other(let label):
            return antigravityShortLabel(label) ?? kind.compactName
        }
    }

    /// Antigravity's pool rows, short enough for the 84pt Compact column and the Lock
    /// Screen rectangle, which the stored labels are not. "Other" is the Claude and GPT pool, as
    /// Cursor's "Other" is its other pool; tooltips and VoiceOver name each row in full.
    /// Nil for any other label.
    public static func antigravityShortLabel(_ label: String) -> String? {
        AntigravityRowLabels.parse(label).map { AntigravityRowLabels.short($0.pool, $0.window) }
    }

    // MARK: - Tooltip and VoiceOver

    private static func windowDescription(
        _ window: UsageWindow, reset: ResetPresentation, percentageMode: UsagePercentageMode, dimmed: Bool
    ) -> (tooltip: String, spoken: String) {
        let reading = UsageMeterReading(window: window)
        let pct = reading.roundedPercentage(for: percentageMode)
        let name = window.displayLabel ?? window.kind.spokenName
        if reset.isMissed {
            return (tooltip: "\(name): \(reset.help ?? reset.spoken)", spoken: "\(name): \(reset.spoken)")
        }

        var shown: [String] = []
        var spoken: [String] = []
        if let pct {
            shown.append("\(pct)% \(percentageMode.term)")
            spoken.append("\(pct) percent \(percentageMode.term)")
        }
        // U8 (R3, AP1): same gate as the red numeral — live and not dimmed.
        if reading.usesCriticalInk(dimmed: dimmed) {
            spoken.append("critical")
        }
        if window.freshness.isUnavailable {
            shown.append("Unavailable")
            spoken.append("Unavailable")
        }
        if let help = reset.help { shown.append(help) }
        spoken.append(reset.spoken)

        return (
            tooltip: shown.isEmpty ? name : "\(name): \(shown.joined(separator: " · "))",
            spoken: spoken.isEmpty ? name : "\(name): \(spoken.joined(separator: ", "))"
        )
    }
}
