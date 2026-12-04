import AppKit
import SwiftUI

/// Presents the same SwiftUI surface as the combined menu-bar item.
@MainActor
final class SeparateMeterPopoverPanel: NSPanel {
    private let anchor: CGRect
    private let availableFrame: CGRect
    private var pendingFrame: NSRect?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var maximumContentHeight: CGFloat {
        Self.anchoredFrame(size: availableFrame.size, anchor: anchor, availableFrame: availableFrame).height
    }

    init<Content: View>(anchor: CGRect, availableFrame: CGRect, rootView: Content) {
        self.anchor = anchor
        self.availableFrame = availableFrame
        let host = NSHostingController(rootView: rootView)
        host.safeAreaRegions = []
        host.sizingOptions = [.preferredContentSize]
        super.init(contentRect: Self.anchoredFrame(size: host.view.fittingSize, anchor: anchor,
                                                  availableFrame: availableFrame),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        animationBehavior = .none
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        contentViewController = host
        super.setFrame(Self.anchoredFrame(size: host.view.fittingSize, anchor: anchor,
                                          availableFrame: availableFrame), display: false)
    }

    override func setFrame(_ frameRect: NSRect, display _: Bool) {
        let requested = constrainFrameRect(frameRect, to: nil)
        if pendingFrame != nil {
            pendingFrame = requested
            return
        }
        guard requested != frame else { return }
        pendingFrame = requested
        // NSHostingView requests a resize during window layout. Applying or displaying it
        // here can re-enter SwiftUI's glass rendering before that layout finishes.
        DispatchQueue.main.async { [weak self] in self?.applyPendingFrame() }
    }

    private func applyPendingFrame() {
        guard let requested = pendingFrame else { return }
        pendingFrame = nil
        if requested != frame { super.setFrame(requested, display: false) }
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        Self.anchoredFrame(size: frameRect.size, anchor: anchor, availableFrame: availableFrame)
    }

    static func anchoredFrame(size: CGSize, anchor: CGRect, availableFrame: CGRect) -> CGRect {
        // SwiftUI can request a fractional size and AppKit can request its truncated size
        // in the same layout cycle. Work inside whole-point screen edges so both requests
        // resolve to the same frame, including when the right or bottom edge limits it.
        let minX = availableFrame.minX.rounded(.up)
        let maxX = max(minX, availableFrame.maxX.rounded(.down))
        let bottom = availableFrame.minY.rounded(.up)
        let top = max(bottom, min(anchor.minY, availableFrame.maxY).rounded(.down))
        let width = min(size.width.rounded(.down), maxX - minX)
        let height = min(size.height.rounded(.down), top - bottom)
        let left = min(max(anchor.minX.rounded(.down), minX), maxX - width)
        return CGRect(x: left, y: top - height, width: width, height: height)
    }
}
