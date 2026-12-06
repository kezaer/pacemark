import Foundation

/// Decides which strip to ask macOS to place. Widths are in artwork points, excluding native
/// button padding. A geometric width can be an upper bound: macOS can still decline the strip.
public struct MenuBarOverflowPolicy: Sendable {
    public enum Presentation: Equatable, Sendable {
        case full, withoutPercentages, compact, compactHidden

        public var isLimited: Bool { self != .full }
        public var usesCompactStrip: Bool { self == .compact || self == .compactHidden }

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
        case speculative, reopen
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
    private var nextSpeculativeCheckAt: TimeInterval?
    private var speculativeInterval = Self.initialSpeculativeInterval
    private var isSpeculativeCheck = false
    private var statusItemPresented = false
    private var lastStatusItemInteraction: TimeInterval?

    // Give layout time to settle after a Space change or an image resize.
    private static let settleTime: TimeInterval = 0.35
    // Ignore minor changes in the measured span when deciding to skip the retry delay.
    private static let capacityImprovement: CGFloat = 8
    private static let compactDwell: TimeInterval = 2
    private static let maximumRetryDelay: TimeInterval = 60
    private static let compactCheckDuration: TimeInterval = 3
    // Leave a healthy bar alone for well over half an hour after calibrating it.
    private static let initialSpeculativeInterval: TimeInterval = 45 * 60
    private static let maximumSpeculativeInterval: TimeInterval = 2 * 60 * 60
    private static let interactionQuietTime: TimeInterval = 2 * 60

    public init(startingCompact: Bool = false) {
        presentation = startingCompact ? .compact : .full
    }

    /// A new layout invalidates an unsettled sample. It does not erase refused expansions.
    public mutating func layoutChanged() {
        pending = nil
        overCapacitySince = nil
    }

    /// The native popover or an AppKit menu is present. Closing is also interaction:
    /// the speculative check should wait while the status item is fresh in the user's attention.
    public mutating func setStatusItemPresented(_ isPresented: Bool, at now: TimeInterval) {
        guard statusItemPresented != isPresented else { return }
        statusItemPresented = isPresented
        lastStatusItemInteraction = now
        layoutChanged()
    }

    /// A remote proxy can look unchanged after losing placement. Temporarily request the
    /// smaller image to get a new anchor, without reporting a refusal yet.
    public mutating func recheck(_ reason: Recheck, at now: TimeInterval) {
        guard presentation == .full, !statusItemPresented else { return }
        if reason == .speculative {
            guard let deadline = nextSpeculativeCheckAt, now >= deadline,
                  lastStatusItemInteraction.map({ now >= $0 + Self.interactionQuietTime }) ?? true else { return }
        }
        presentation = .compact
        isSpeculativeCheck = reason == .speculative
        compactCheckUntil = now + Self.compactCheckDuration
        fullVisibleSince = nil
        layoutChanged()
    }

    private mutating func finishCompactCheck(at now: TimeInterval, confirmedRoom: Bool) {
        if isSpeculativeCheck, confirmedRoom {
            speculativeInterval = min(speculativeInterval * 2, Self.maximumSpeculativeInterval)
        }
        isSpeculativeCheck = false
        nextSpeculativeCheckAt = now + speculativeInterval
        compactCheckUntil = nil
    }

    private mutating func observeRefusal() {
        observedRefusal = true
        isSpeculativeCheck = false
        speculativeInterval = Self.initialSpeculativeInterval
    }

    /// Call with a monotonic timestamp. Unknown samples cannot confirm a refusal.
    public mutating func update(
        _ sample: Sample, fullWidth: CGFloat, displayedWidth: CGFloat? = nil,
        withoutPercentages: CGFloat? = nil, at now: TimeInterval
    ) {
        if nextSpeculativeCheckAt == nil { nextSpeculativeCheckAt = now + speculativeInterval }
        guard !statusItemPresented else { return }
        if presentation == .compact, !observedRefusal {
            if compactCheckUntil == nil { compactCheckUntil = now + Self.compactCheckDuration }
            if sample.placement == .visible, let capacity = sample.availableWidth, capacity < fullWidth {
                let since = overCapacitySince ?? now
                overCapacitySince = since
                if now >= since + Self.settleTime { observeRefusal() }
            } else {
                overCapacitySince = nil
            }
            // A missing or delayed sample does not justify keeping the short strip indefinitely.
            if !observedRefusal, let deadline = compactCheckUntil, now >= deadline,
               sample.placement != .hidden, overCapacitySince == nil {
                presentation = .full
                finishCompactCheck(at: now, confirmedRoom: false)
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

        let target = desiredPresentation(sample, fullWidth: fullWidth, displayedWidth: displayedWidth,
                                         withoutPercentages: withoutPercentages, at: now)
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
            finishCompactCheck(at: now, confirmedRoom: true)
            observedRefusal = false
            if displayedWidth.map({ fullWidth > $0 }) ?? true {
                // If the compositor refuses this expansion, back off before trying again.
                retryDelay = min(retryDelay * 2, Self.maximumRetryDelay)
                expansionCapacity = sample.availableWidth
            }
        case .withoutPercentages, .compact:
            if previous == .full || previous == .withoutPercentages {
                observeRefusal()
                compactSince = now
                retryAt = now + retryDelay
            } else if target == .withoutPercentages {
                // macOS can refuse this expansion even within the measured span.
                retryDelay = min(retryDelay * 2, Self.maximumRetryDelay)
                expansionCapacity = sample.availableWidth
            }
        case .compactHidden:
            observeRefusal()
        }
    }

    private func desiredPresentation(
        _ sample: Sample, fullWidth: CGFloat, displayedWidth: CGFloat?,
        withoutPercentages: CGFloat?, at now: TimeInterval
    ) -> Presentation {
        let exceededCapacity = sample.availableWidth.map { $0 < fullWidth } == true
        switch presentation {
        case .full:
            if sample.placement == .hidden || exceededCapacity {
                return withoutPercentages == nil ? .compact : .withoutPercentages
            }
        case .withoutPercentages, .compact:
            if sample.placement == .hidden {
                return presentation == .compact ? .compactHidden : .compact
            }
            guard sample.placement == .visible else { return presentation }
            let capacityImproved = sample.availableWidth.map { width in
                expansionCapacity.map { width >= $0 + Self.capacityImprovement } ?? false
            } ?? false
            let canRetry = now >= retryAt || (capacityImproved && now >= compactSince + Self.compactDwell)
            func canFit(_ width: CGFloat) -> Bool {
                // The visible artwork already proves this width fits without spare room.
                if let displayedWidth, width <= displayedWidth { return true }
                // At the retry deadline, ask for an exact fit too. macOS may place it,
                // and a refusal backs off again if the measured span overestimated room.
                return canRetry && (sample.availableWidth.map { $0 >= width } ?? true)
            }
            if canFit(fullWidth) { return .full }
            if presentation == .compact, let withoutPercentages, canFit(withoutPercentages) {
                return .withoutPercentages
            }
        case .compactHidden:
            if sample.placement == .visible {
                return displayedWidth.map { fullWidth <= $0 } == true ? .full : .compact
            }
        }
        return presentation
    }
}
