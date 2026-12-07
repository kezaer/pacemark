import AppKit
import SwiftUI
import PacemarkCore
#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif

struct LedgerDragRegions: PreferenceKey {
    struct Card {
        let frame: Anchor<CGRect>
        let accounts: [AccountKey: Anchor<CGRect>]
        let controls: [Anchor<CGRect>]
        let movesProvider: Bool

        func resolve(in geometry: GeometryProxy, origin: CGPoint = .zero) -> LedgerDragHitRegions {
            func rect(_ anchor: Anchor<CGRect>) -> CGRect {
                geometry[anchor].offsetBy(dx: origin.x, dy: origin.y)
            }
            return LedgerDragHitRegions(card: rect(frame), accounts: accounts.mapValues(rect),
                                        controls: controls.map(rect), movesProvider: movesProvider)
        }
    }

    var cards: [Card] = []
    var accounts: [AccountKey: Anchor<CGRect>] = [:]
    var controls: [Anchor<CGRect>] = []
    var viewport: Anchor<CGRect>?
    var isDraggingAccount = false

    static var defaultValue: Self { Self() }

    static func reduce(value: inout Self, nextValue: () -> Self) {
        let next = nextValue()
        value.cards.append(contentsOf: next.cards)
        value.accounts.merge(next.accounts) { _, latest in latest }
        value.controls.append(contentsOf: next.controls)
        value.isDraggingAccount = value.isDraggingAccount || next.isDraggingAccount
        if let viewport = next.viewport { value.viewport = viewport }
    }
}

struct LedgerDragHitRegions: Equatable {
    enum Target: Equatable {
        case none, provider, account(AccountKey)
    }

    var card: CGRect = .zero
    var accounts: [AccountKey: CGRect] = [:]
    var controls: [CGRect] = []
    var movesProvider = false

    func target(at point: CGPoint) -> Target {
        guard card.contains(point), !controls.contains(where: { $0.contains(point) }) else { return .none }
        if let account = accounts.first(where: { $0.value.contains(point) })?.key { return .account(account) }
        return movesProvider ? .provider : .none
    }
}

extension View {
    func ledgerDragControl() -> some View {
        transformAnchorPreference(key: LedgerDragRegions.self, value: .bounds) { $0.controls.append($1) }
    }
}

struct PopoverCardCursorPolicy: Equatable {
    enum Cursor {
        case arrow, openHand, closedHand

        @MainActor var appKit: NSCursor {
            switch self {
            case .arrow: .arrow
            case .openHand: .openHand
            case .closedHand: .closedHand
            }
        }
    }

    var cards: [LedgerDragHitRegions] = []
    var viewport: CGRect = .zero
    var isDragging = false

    func cursor(at point: CGPoint) -> Cursor {
        if isDragging { return .closedHand }
        guard viewport.contains(point), cards.contains(where: { $0.target(at: point) != .none }) else { return .arrow }
        return .openHand
    }
}

struct PopoverCardCursorOverlay: View {
    let regions: LedgerDragRegions
    let reorder: PopoverProviderReorder

    var body: some View {
        let isDragging = reorder.preview != nil || regions.isDraggingAccount
        GeometryReader { geometry in
            PopoverCardCursor(policy: PopoverCardCursorPolicy(
                cards: regions.cards.map { $0.resolve(in: geometry) },
                viewport: regions.viewport.map { geometry[$0] } ?? .zero,
                isDragging: isDragging
            ))
        }
        .accessibilityHidden(true)
    }
}

private struct PopoverCardCursor: NSViewRepresentable {
    let policy: PopoverCardCursorPolicy

    func makeNSView(context: Context) -> PopoverCardCursorTrackingView {
        PopoverCardCursorTrackingView()
    }

    func updateNSView(_ view: PopoverCardCursorTrackingView, context: Context) {
        view.update(policy)
    }
}

/// One cursor owner covers the popover, including its footer during a drag.
/// Anchor preferences follow the rendered fragments, and the viewport excludes clipped rows.
final class PopoverCardCursorTrackingView: NSView {
    private var policy = PopoverCardCursorPolicy()
    private var hovering = false
    private var applied: PopoverCardCursorPolicy.Cursor = .arrow
    // The inactive virtual-display fixture dispatches pointer locations within its own window.
    var fixtureLocation: CGPoint?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    static func find(in view: NSView) -> PopoverCardCursorTrackingView? {
        if let tracker = view as? PopoverCardCursorTrackingView { return tracker }
        return view.subviews.lazy.compactMap { find(in: $0) }.first
    }

    func cursor(at point: CGPoint) -> PopoverCardCursorPolicy.Cursor {
        policy.cursor(at: point)
    }

    func update(_ policy: PopoverCardCursorPolicy) {
        guard self.policy != policy else { return }
        let wasDragging = self.policy.isDragging
        self.policy = policy
        if policy.isDragging, !wasDragging, let window {
            PDSHoverTip.updatePointer(in: window, at: nil)
        }
        if hovering || wasDragging || policy.isDragging {
            guard let location = fixtureLocation ?? window?.mouseLocationOutsideOfEventStream else { return }
            updateCursor(at: location)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingAreas.isEmpty else { return }
        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .enabledDuringMouseDrag],
            owner: self))
        // AppKit only delivers cursor-update events with a more specific activation scope.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .cursorUpdate],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func cursorUpdate(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        hovering = true
        updateCursor(at: event.locationInWindow)
        if !policy.isDragging, let window, window.isVisible {
            PDSHoverTip.updatePointer(in: window, at: event.locationInWindow)
        }
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        if let window { PDSHoverTip.updatePointer(in: window, at: nil) }
        if !policy.isDragging { releaseCursor() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window {
            hovering = false
            if let window { PDSHoverTip.updatePointer(in: window, at: nil) }
            releaseCursor()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private func updateCursor(at locationInWindow: CGPoint) {
        let point = convert(locationInWindow, from: nil)
        guard window?.isVisible == true, !policy.cards.isEmpty,
              policy.isDragging || visibleRect.contains(point) else {
            releaseCursor()
            return
        }
        let cursor = cursor(at: point)
        let appKit = cursor.appKit
        if NSCursor.current !== appKit { appKit.set() }
        applied = cursor
    }

    private func releaseCursor() {
        if applied != .arrow, NSCursor.current === applied.appKit { NSCursor.arrow.set() }
        applied = .arrow
    }
}
