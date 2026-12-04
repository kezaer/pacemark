import SwiftUI
import Testing
@testable import Pacemark

struct PopoverCardCursorTests {
    private let layout = PopoverCardCursorPolicy(
        cards: [
            CGRect(x: 10, y: 10, width: 230, height: 150),
            CGRect(x: 260, y: 10, width: 230, height: 205),
        ],
        controls: [
            CGRect(x: 140, y: 44, width: 26, height: 18),
            CGRect(x: 30, y: 125, width: 64, height: 24),
            CGRect(x: 375, y: 20, width: 82, height: 24),
        ],
        viewport: CGRect(x: 0, y: 0, width: 500, height: 175)
    )

    @Test func cardAndContinuationUseOpenHand() {
        #expect(layout.cursor(at: CGPoint(x: 44, y: 25)) == .openHand) // Header
        #expect(layout.cursor(at: CGPoint(x: 50, y: 55)) == .openHand) // Name
        #expect(layout.cursor(at: CGPoint(x: 55, y: 80)) == .openHand) // Detail
        #expect(layout.cursor(at: CGPoint(x: 208, y: 80)) == .openHand) // Reset tooltip
        #expect(layout.cursor(at: CGPoint(x: 15, y: 156)) == .openHand) // Padding
        #expect(layout.cursor(at: CGPoint(x: 300, y: 85)) == .openHand) // Continuation
    }

    @Test func controlsGapsAndClippedRowsUseArrow() {
        #expect(layout.cursor(at: CGPoint(x: 150, y: 50)) == .arrow) // Reset button
        #expect(layout.cursor(at: CGPoint(x: 55, y: 133)) == .arrow) // Row recovery
        #expect(layout.cursor(at: CGPoint(x: 405, y: 32)) == .arrow) // Header recovery
        #expect(layout.cursor(at: CGPoint(x: 250, y: 20)) == .arrow) // Column gap
        #expect(layout.cursor(at: CGPoint(x: 300, y: 195)) == .arrow) // Clipped card under footer
        #expect(PopoverCardCursorPolicy().cursor(at: CGPoint(x: 50, y: 55)) == .arrow)
    }

    @Test func cursorReturnsToTheRegionUnderThePointerWhenDragEnds() {
        let points = [CGPoint(x: 50, y: 55), CGPoint(x: 150, y: 50), CGPoint(x: 300, y: 195)]
        var policy = layout
        for (point, restingCursor) in zip(points, [.openHand, .arrow, .arrow] as [PopoverCardCursorPolicy.Cursor]) {
            policy.isDragging = true
            #expect(policy.cursor(at: point) == .closedHand)
            policy.isDragging = false
            #expect(policy.cursor(at: point) == restingCursor)
        }
    }
}
