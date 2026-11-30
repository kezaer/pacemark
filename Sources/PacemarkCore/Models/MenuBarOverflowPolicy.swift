import Foundation

/// Decides which strip to ask macOS to place. Widths are in artwork points, excluding native
/// button padding. A geometric width can be an upper bound: macOS can still decline the strip.
public struct MenuBarOverflowPolicy: Sendable {
    public enum Presentation: Equatable, Sendable {
        case full, compact, compactHidden

        public var usesCompactStrip: Bool { self != .full }

        public func drawsCompactArtwork(fullWidth: CGFloat, compactWidth: CGFloat) -> Bool {
            usesCompactStrip && compactWidth <= fullWidth
        }
    }

    public enum Placement: Equatable, Sendable {
        case unknown, visible, hidden
    }

    public struct Sample: Equatable, Sendable {
        public let placement: Placement
        public let availableWidth: CGFloat?

        public init(_ placement: Placement, availableWidth: CGFloat? = nil) {
            self.placement = placement
            self.availableWidth = availableWidth
        }
    }

    public enum Recheck: Equatable, Sendable {
        case periodic, layoutChange, reopen
    }

    public private(set) var presentation: Presentation = .full
    public var reportedPresentation: Presentation { observedRefusal ? presentation : .full }
    public var isSettling: Bool { pending != nil || (presentation == .compact && !observedRefusal) }

    private var pending: (target: Presentation, since: TimeInterval)?
    private var compactSince: TimeInterval = 0
    private var retryAt: TimeInterval = 0
    private var retryDelay: TimeInterval = 2
    private var fullVisibleSince: TimeInterval?
    private var expansionCapacity: CGFloat?
    private var observedRefusal = false
    private var overCapacitySince: TimeInterval?
    private var compactCheckUntil: TimeInterval?
    private var lastCheckAt: TimeInterval?

    // Give layout time to settle after a Space change or an image resize.
    private static let settleTime: TimeInterval = 0.35
    // Leave room for rounding, native spacing changes and small variations in the strip.
    private static let restoreMargin: CGFloat = 8
    private static let compactDwell: TimeInterval = 2
    private static let maximumRetryDelay: TimeInterval = 60
    private static let compactCheckDuration: TimeInterval = 3
    private static let periodicCheckInterval: TimeInterval = 60
    private static let layoutCheckInterval: TimeInterval = 20

    public init(startingCompact: Bool = false) {
        presentation = startingCompact ? .compact : .full
    }

    /// A new layout invalidates an unsettled sample. It does not erase refused expansions.
    public mutating func layoutChanged() {
        pending = nil
        overCapacitySince = nil
    }

    /// A remote proxy can look unchanged after losing placement. Temporarily request the
    /// smaller image to get a new placement anchor, without reporting a refusal yet.
    public mutating func recheck(_ reason: Recheck, at now: TimeInterval) {
        guard presentation == .full else { return }
        let elapsed = now - (lastCheckAt ?? now)
        let interval = reason == .layoutChange ? Self.layoutCheckInterval : Self.periodicCheckInterval
        guard reason == .reopen || elapsed >= interval else { return }
        presentation = .compact
        lastCheckAt = now
        compactCheckUntil = now + Self.compactCheckDuration
        fullVisibleSince = nil
        layoutChanged()
    }

    /// Call with a monotonic timestamp. Unknown samples cannot confirm a refusal.
    public mutating func update(
        _ sample: Sample, fullWidth: CGFloat, displayedWidth: CGFloat? = nil, at now: TimeInterval
    ) {
        if lastCheckAt == nil { lastCheckAt = now }
        if presentation == .compact, !observedRefusal {
            if compactCheckUntil == nil { compactCheckUntil = now + Self.compactCheckDuration }
            if sample.placement == .visible, let capacity = sample.availableWidth, capacity < fullWidth {
                let since = overCapacitySince ?? now
                overCapacitySince = since
                if now >= since + Self.settleTime { observedRefusal = true }
            } else {
                overCapacitySince = nil
            }
            // A missing or delayed sample does not justify keeping the short strip indefinitely.
            if !observedRefusal, let deadline = compactCheckUntil, now >= deadline,
               sample.placement != .hidden, overCapacitySince == nil {
                presentation = .full
                compactCheckUntil = nil
                layoutChanged()
                return
            }
        }

        if presentation == .full, sample.placement == .visible {
            let since = fullVisibleSince ?? now
            fullVisibleSince = since
            if now - since >= Self.compactDwell {
                retryDelay = Self.compactDwell
                expansionCapacity = nil
            }
        } else {
            fullVisibleSince = nil
        }

        let target = desiredPresentation(sample, fullWidth: fullWidth, displayedWidth: displayedWidth, at: now)
        guard target != presentation else {
            pending = nil
            return
        }
        guard let pending, pending.target == target else {
            self.pending = (target, now)
            return
        }
        guard now >= pending.since + Self.settleTime else { return }

        let previous = presentation
        presentation = target
        self.pending = nil
        switch target {
        case .full:
            lastCheckAt = now
            observedRefusal = false
            compactCheckUntil = nil
            if displayedWidth.map({ fullWidth > $0 }) ?? true {
                // If the compositor refuses this expansion, back off before trying again.
                retryDelay = min(retryDelay * 2, Self.maximumRetryDelay)
                expansionCapacity = sample.availableWidth
            }
        case .compact:
            if previous == .full {
                observedRefusal = true
                compactSince = now
                retryAt = now + retryDelay
            }
        case .compactHidden:
            observedRefusal = true
        }
    }

    private func desiredPresentation(
        _ sample: Sample, fullWidth: CGFloat, displayedWidth: CGFloat?, at now: TimeInterval
    ) -> Presentation {
        switch presentation {
        case .full:
            if sample.placement == .hidden || sample.availableWidth.map({ $0 < fullWidth }) == true { return .compact }
        case .compact:
            if sample.placement == .hidden { return .compactHidden }
            // A strip no wider than the visible compact meter has already proved it fits.
            let needsMoreWidth = displayedWidth.map { fullWidth > $0 } ?? true
            let margin = observedRefusal ? Self.restoreMargin : 0
            let hasSpareRoom = sample.availableWidth.map { $0 >= fullWidth + margin } ?? true
            let capacityImproved = sample.availableWidth.map { width in
                expansionCapacity.map { width >= $0 + Self.restoreMargin } ?? false
            } ?? false
            let canRetry = now >= retryAt || (capacityImproved && now >= compactSince + Self.compactDwell)
            if sample.placement == .visible, !needsMoreWidth || (canRetry && hasSpareRoom) { return .full }
        case .compactHidden:
            if sample.placement == .visible {
                return displayedWidth.map { fullWidth <= $0 } == true ? .full : .compact
            }
        }
        return presentation
    }
}
