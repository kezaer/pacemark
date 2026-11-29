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

    public private(set) var presentation: Presentation = .full
    public var isSettling: Bool { pending != nil }

    private var pending: (target: Presentation, since: TimeInterval)?
    private var compactSince: TimeInterval = 0
    private var retryAt: TimeInterval = 0
    private var retryDelay: TimeInterval = 2
    private var fullVisibleSince: TimeInterval?
    private var expansionCapacity: CGFloat?

    // Give layout time to settle after a Space change or an image resize.
    private static let settleTime: TimeInterval = 0.35
    // Leave room for rounding, native spacing changes and small variations in the strip.
    private static let restoreMargin: CGFloat = 8
    private static let compactDwell: TimeInterval = 2
    private static let maximumRetryDelay: TimeInterval = 60

    public init(startingCompact: Bool = false) {
        presentation = startingCompact ? .compact : .full
    }

    /// A new layout invalidates an unsettled sample. It does not erase refused expansions.
    public mutating func layoutChanged() {
        pending = nil
    }

    /// Call with a monotonic timestamp. Unknown samples leave the current presentation alone.
    public mutating func update(
        _ sample: Sample, fullWidth: CGFloat, displayedWidth: CGFloat? = nil, at now: TimeInterval
    ) {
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
            if displayedWidth.map({ fullWidth > $0 }) ?? true {
                // If the compositor refuses this expansion, back off before trying again.
                retryDelay = min(retryDelay * 2, Self.maximumRetryDelay)
                expansionCapacity = sample.availableWidth
            }
        case .compact:
            if previous == .full {
                compactSince = now
                retryAt = now + retryDelay
            }
        case .compactHidden:
            break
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
            let hasSpareRoom = sample.availableWidth.map { $0 >= fullWidth + Self.restoreMargin } ?? true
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
