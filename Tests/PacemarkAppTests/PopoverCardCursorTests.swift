import SwiftUI
import Testing
import PacemarkCore
@testable import Pacemark

struct PopoverCardCursorTests {
    private let main = AccountKey(providerID: .claude, accountID: .primary)
    private let work = AccountKey(providerID: .claude, accountID: AccountID("work"))
    private let card = CGRect(x: 10, y: 10, width: 230, height: 190)

    private var multi: LedgerDragHitRegions {
        LedgerDragHitRegions(card: card, accounts: [
            main: CGRect(x: 22, y: 45, width: 206, height: 68),
            work: CGRect(x: 22, y: 121, width: 206, height: 68),
        ], controls: [CGRect(x: 180, y: 50, width: 26, height: 18)], movesProvider: true)
    }

    @Test func aSingleAccountCardDragsFromItsHeaderBodyAndLimits() {
        let single = LedgerDragHitRegions(card: card, movesProvider: true)
        for point in [CGPoint(x: 44, y: 25), CGPoint(x: 50, y: 55), CGPoint(x: 55, y: 80), CGPoint(x: 55, y: 105)] {
            #expect(single.target(at: point) == .provider)
        }
    }

    @Test func accountBlocksIncludeTheirLimitsAndInternalSpace() {
        for y in [55, 74, 80, 105] {
            #expect(multi.target(at: CGPoint(x: 55, y: y)) == .account(main))
        }
        #expect(multi.target(at: CGPoint(x: 55, y: 163)) == .account(work))
        #expect(multi.target(at: CGPoint(x: 160, y: 55)) == .account(main)) // Passive chip.
    }

    @Test func headerPaddingAndInterAccountGapDragTheProvider() {
        for y in [12, 25, 117, 196] {
            #expect(multi.target(at: CGPoint(x: 50, y: y)) == .provider)
        }
        #expect(multi.target(at: CGPoint(x: 250, y: 25)) == .none)
    }

    @Test func controlsAndClippedRowsUseArrow() {
        var policy = PopoverCardCursorPolicy(cards: [multi], viewport: CGRect(x: 0, y: 0, width: 500, height: 175))
        #expect(multi.target(at: CGPoint(x: 190, y: 55)) == .none)
        let points = [CGPoint(x: 50, y: 55), CGPoint(x: 190, y: 55), CGPoint(x: 50, y: 183)]
        for (point, restingCursor) in zip(points, [.openHand, .arrow, .arrow] as [PopoverCardCursorPolicy.Cursor]) {
            #expect(policy.cursor(at: point) == restingCursor)
            policy.isDragging = true
            #expect(policy.cursor(at: point) == .closedHand)
            policy.isDragging = false
            #expect(policy.cursor(at: point) == restingCursor)
        }
    }
}
