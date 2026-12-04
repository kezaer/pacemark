import AppKit
import SwiftUI

/// Presents the same SwiftUI surface as the combined menu-bar item.
@MainActor
final class SeparateMeterPopoverPanel: NSPanel {
    private let anchor: CGRect
    private let availableFrame: CGRect

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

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
        setFrame(Self.anchoredFrame(size: host.view.fittingSize, anchor: anchor,
                                    availableFrame: availableFrame), display: false)
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(constrainFrameRect(frameRect, to: nil), display: flag)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        Self.anchoredFrame(size: frameRect.size, anchor: anchor, availableFrame: availableFrame)
    }

    static func anchoredFrame(size: CGSize, anchor: CGRect, availableFrame: CGRect) -> CGRect {
        let top = min(anchor.minY, availableFrame.maxY)
        let width = min(size.width, availableFrame.width)
        let height = min(size.height, max(0, top - availableFrame.minY))
        let left = min(max(anchor.minX, availableFrame.minX), availableFrame.maxX - width)
        return CGRect(x: left, y: top - height, width: width, height: height)
    }
}
