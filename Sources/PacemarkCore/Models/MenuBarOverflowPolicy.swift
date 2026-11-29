import Foundation

/// Decides which strip to ask macOS to place. Widths are in artwork points, excluding native
/// button padding. A geometric width can be an upper bound: macOS can still decline the strip.
public struct MenuBarOverflowPolicy: Sendable {
    public enum Presentation: Equatable, Sendable {
        case full, compact, compactHidden

        public var usesCompactStrip: Bool { self != .full }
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

    // Give layout time to settle after a Space change or an image resize.
    private static let settleTime: TimeInterval = 0.35
    // Leave room for rounding, native spacing changes and small variations in the strip.
    private static let restoreMargin: CGFloat = 8
    private static let compactDwell: TimeInterval = 2
    private static let maximumRetryDelay: TimeInterval = 60

    public init() {}

    /// A different frontmost app, screen, or configured strip may make an earlier test useful.
    public mutating func layoutChanged() {
        pending = nil
        if presentation.usesCompactStrip { retryAt = compactSince + Self.compactDwell }
    }

    /// Call with a monotonic timestamp. Unknown samples leave the current presentation alone.
    public mutating func update(
        _ sample: Sample, fullWidth: CGFloat, displayedWidth: CGFloat? = nil, at now: TimeInterval
    ) {
        if presentation == .full, sample.placement == .visible {
            let since = fullVisibleSince ?? now
            fullVisibleSince = since
            if now - since >= Self.compactDwell { retryDelay = Self.compactDwell }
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

        presentation = target
        self.pending = nil
        switch target {
        case .full:
            // If the compositor refuses this expansion, back off before trying again.
            retryDelay = min(retryDelay * 2, Self.maximumRetryDelay)
        case .compact:
            compactSince = now
            retryAt = now + retryDelay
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
            if sample.placement == .visible, now >= retryAt, !needsMoreWidth || hasSpareRoom { return .full }
        case .compactHidden:
            if sample.placement == .visible { return .compact }
        }
        return presentation
    }
}
