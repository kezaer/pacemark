import Foundation
import Testing
@testable import PacemarkCore

struct MenuBarOverflowPolicyTests {
    @Test func startupUsesTheWidestStripThatFitsAndRestoresPercentages() {
        var policy = MenuBarOverflowPolicy(startingCompact: true)
        let roomForMeters = MenuBarOverflowPolicy.Sample(.visible, availableWidth: 240)
        policy.update(roomForMeters, fullWidth: 385, displayedWidth: 35, withoutPercentages: 208, at: 0)
        #expect(policy.reportedPresentation == .full)
        policy.update(roomForMeters, fullWidth: 385, displayedWidth: 35, withoutPercentages: 208, at: 0.4)
        #expect(policy.reportedPresentation == .withoutPercentages)

        let roomForNumbers = MenuBarOverflowPolicy.Sample(.visible, availableWidth: 400)
        policy.update(roomForNumbers, fullWidth: 385, displayedWidth: 208, withoutPercentages: 208, at: 2)
        policy.update(roomForNumbers, fullWidth: 385, displayedWidth: 208, withoutPercentages: 208, at: 2.4)
        #expect(policy.reportedPresentation == .full)
    }

    @Test func aRefusedStripWithoutPercentagesUsesTheTightestMeterUntilRoomReturns() {
        var policy = MenuBarOverflowPolicy()
        func update(_ sample: MenuBarOverflowPolicy.Sample, displayed: CGFloat, time: TimeInterval) {
            policy.update(sample, fullWidth: 385, displayedWidth: displayed, withoutPercentages: 208, at: time)
            policy.update(sample, fullWidth: 385, displayedWidth: displayed, withoutPercentages: 208, at: time + 0.4)
        }

        update(.init(.hidden), displayed: 385, time: 0)
        #expect(policy.presentation == .withoutPercentages)
        update(.init(.unknown), displayed: 208, time: 1)
        #expect(policy.presentation == .withoutPercentages)
        update(.init(.hidden), displayed: 208, time: 2)
        #expect(policy.presentation == .compact)
        update(.init(.visible, availableWidth: 160), displayed: 35, time: 5)
        #expect(policy.presentation == .compact)
        update(.init(.visible, availableWidth: 240), displayed: 35, time: 6)
        #expect(policy.presentation == .withoutPercentages)
        update(.init(.visible, availableWidth: 240), displayed: 208, time: 7)
        #expect(policy.presentation == .withoutPercentages)
        update(.init(.visible, availableWidth: 400), displayed: 208, time: 8)
        #expect(policy.presentation == .full)
    }

    @Test(arguments: [0, 4, 8])
    func percentagesReturnWhenTheFullStripFitsAgain(extraRoom: Int) {
        var policy = MenuBarOverflowPolicy()
        let full: CGFloat = 385
        let narrow: CGFloat = 208
        func update(_ sample: MenuBarOverflowPolicy.Sample, displayed: CGFloat, at time: TimeInterval) {
            policy.update(sample, fullWidth: full, displayedWidth: displayed, withoutPercentages: narrow, at: time)
            policy.update(sample, fullWidth: full, displayedWidth: displayed, withoutPercentages: narrow, at: time + 0.4)
        }

        update(.init(.visible, availableWidth: full), displayed: full, at: 0)
        #expect(policy.reportedPresentation == .full)
        update(.init(.hidden), displayed: full, at: 1)
        #expect(policy.reportedPresentation == .withoutPercentages)
        update(.init(.visible, availableWidth: full - 1), displayed: narrow, at: 4)
        #expect(policy.reportedPresentation == .withoutPercentages)
        update(.init(.visible, availableWidth: full + CGFloat(extraRoom)), displayed: narrow, at: 6)
        #expect(policy.reportedPresentation == .full)
    }

    @Test func appsCanStillRefuseAnExactFitAndRetriesBackOff() {
        var policy = MenuBarOverflowPolicy()
        let atBoundary = MenuBarOverflowPolicy.Sample(.visible, availableWidth: 200)
        func update(_ sample: MenuBarOverflowPolicy.Sample, displayed: CGFloat, at time: TimeInterval) {
            policy.update(sample, fullWidth: 200, displayedWidth: displayed, withoutPercentages: 110, at: time)
            policy.update(sample, fullWidth: 200, displayedWidth: displayed, withoutPercentages: 110, at: time + 0.4)
        }

        update(.init(.hidden), displayed: 200, at: 0)
        update(atBoundary, displayed: 110, at: 3)
        #expect(policy.presentation == .full)
        update(.init(.hidden), displayed: 200, at: 4)
        update(atBoundary, displayed: 110, at: 7)
        #expect(policy.presentation == .withoutPercentages)
        #expect(!policy.isSettling)
        update(atBoundary, displayed: 110, at: 9)
        #expect(policy.presentation == .full)
    }

    @Test func startupArtworkDoesNotReportOverflowWhenTheFullStripFits() {
        var policy = MenuBarOverflowPolicy(startingCompact: true)
        #expect(policy.presentation == .compact)
        #expect(policy.reportedPresentation == .full)
        let exactFit = MenuBarOverflowPolicy.Sample(.visible, availableWidth: 200)
        policy.update(exactFit, fullWidth: 200, displayedWidth: 30, at: 0)
        #expect(policy.reportedPresentation == .full)
        policy.update(exactFit, fullWidth: 200, displayedWidth: 30, at: 0.4)
        #expect(policy.presentation == .full)
        #expect(policy.reportedPresentation == .full)
    }

    @Test func routineChecksLeaveAHealthyStripAtFullWidthForThirtyMinutes() {
        var policy = MenuBarOverflowPolicy()
        let room = MenuBarOverflowPolicy.Sample(.visible, availableWidth: 450)
        for second in stride(from: 0, through: 30 * 60, by: 5) {
            if second.isMultiple(of: 25) { policy.layoutChanged() }
            policy.update(room, fullWidth: 200, displayedWidth: 200, at: Double(second))
            if !second.isMultiple(of: 25) { policy.recheck(.speculative, at: Double(second)) }
            #expect(policy.presentation == .full)
        }
    }

    @Test func anOpenPopoverAndRecentInteractionDeferSpeculation() {
        var policy = MenuBarOverflowPolicy()
        let room = MenuBarOverflowPolicy.Sample(.visible, availableWidth: 450)
        policy.update(room, fullWidth: 200, displayedWidth: 200, at: 0)
        policy.setStatusItemPresented(true, at: 2699)
        policy.recheck(.speculative, at: 2700)
        policy.recheck(.reopen, at: 2701)
        policy.update(.init(.hidden), fullWidth: 200, displayedWidth: 200, at: 2800)
        #expect(policy.presentation == .full)

        policy.setStatusItemPresented(false, at: 3000)
        policy.recheck(.speculative, at: 3119)
        #expect(policy.presentation == .full)
        policy.recheck(.speculative, at: 3120)
        #expect(policy.presentation == .compact)
        #expect(policy.reportedPresentation == .full)
    }

    @Test func successfulSpeculationDoublesTheQuietIntervalUpToTwoHours() {
        var policy = MenuBarOverflowPolicy()
        let room = MenuBarOverflowPolicy.Sample(.visible, availableWidth: 450)
        policy.update(room, fullWidth: 200, displayedWidth: 200, at: 0)

        policy.recheck(.speculative, at: 2700)
        #expect(policy.presentation == .compact)
        policy.update(room, fullWidth: 200, displayedWidth: 30, at: 2701)
        policy.update(room, fullWidth: 200, displayedWidth: 30, at: 2702)
        #expect(policy.presentation == .full)
        policy.recheck(.speculative, at: 8101)
        #expect(policy.presentation == .full)
        policy.recheck(.speculative, at: 8102)
        #expect(policy.presentation == .compact)
        policy.update(room, fullWidth: 200, displayedWidth: 30, at: 8103)
        policy.update(room, fullWidth: 200, displayedWidth: 30, at: 8104)
        policy.recheck(.speculative, at: 15303)
        #expect(policy.presentation == .full)
        policy.recheck(.speculative, at: 15304)
        #expect(policy.presentation == .compact)
    }

    @Test func reopeningCanRequestABoundedCheckWithoutClaimingARefusal() {
        var policy = MenuBarOverflowPolicy()
        policy.update(.init(.visible), fullWidth: 200, displayedWidth: 200, at: 0)
        policy.setStatusItemPresented(true, at: 1)
        policy.setStatusItemPresented(false, at: 2)

        policy.recheck(.reopen, at: 10)
        #expect(policy.presentation == .compact)
        #expect(policy.reportedPresentation == .full)
        policy.update(.init(.unknown), fullWidth: 200, displayedWidth: 30, at: 12.9)
        #expect(policy.presentation == .compact)
        policy.update(.init(.unknown), fullWidth: 200, displayedWidth: 30, at: 13.1)
        #expect(policy.presentation == .full)
        #expect(policy.reportedPresentation == .full)
    }

    @Test func compactNeedsStableEvidenceAndRestoresWithEnoughRoom() {
        var policy = MenuBarOverflowPolicy()
        policy.update(.init(.visible, availableWidth: 199), fullWidth: 200, at: 0)
        policy.update(.init(.visible, availableWidth: 200), fullWidth: 200, at: 0.4)
        #expect(policy.presentation == .full)

        policy.update(.init(.visible, availableWidth: 199), fullWidth: 200, at: 1)
        policy.update(.init(.visible, availableWidth: 199), fullWidth: 200, at: 1.4)
        #expect(policy.presentation == .compact)

        policy.update(.init(.visible, availableWidth: 208), fullWidth: 200, at: 2)
        #expect(!policy.isSettling)
        policy.update(.init(.visible, availableWidth: 199), fullWidth: 200, at: 4)
        #expect(!policy.isSettling)
        policy.update(.init(.visible, availableWidth: 200), fullWidth: 200, at: 5)
        #expect(policy.presentation == .compact)
        policy.update(.init(.visible, availableWidth: 200), fullWidth: 200, at: 5.4)
        #expect(policy.presentation == .full)
    }

    @Test func shrinkingTheConfiguredStripToTheVisibleWidthNeedsNoExtraSpareRoom() {
        var policy = MenuBarOverflowPolicy()
        policy.update(.init(.hidden), fullWidth: 200, at: 0)
        policy.update(.init(.hidden), fullWidth: 200, at: 0.4)
        #expect(policy.presentation == .compact)

        let sample = MenuBarOverflowPolicy.Sample(.visible, availableWidth: 25)
        policy.update(sample, fullWidth: 25, displayedWidth: 25, at: 3)
        policy.update(sample, fullWidth: 25, displayedWidth: 25, at: 3.4)
        #expect(policy.presentation == .full)
    }

    @Test func hiddenCompactRecoversAndUnknownPlacementInterruptsAChange() {
        var policy = MenuBarOverflowPolicy()
        policy.update(.init(.hidden), fullWidth: 240, at: 0)
        policy.update(.init(.unknown), fullWidth: 240, at: 0.4)
        policy.update(.init(.hidden), fullWidth: 240, at: 1)
        #expect(policy.presentation == .full)
        policy.update(.init(.hidden), fullWidth: 240, at: 1.4)
        #expect(policy.presentation == .compact)
        policy.update(.init(.hidden), fullWidth: 240, at: 2)
        policy.update(.init(.hidden), fullWidth: 240, at: 2.4)
        #expect(policy.presentation == .compactHidden)

        policy.update(.init(.visible), fullWidth: 240, at: 3)
        policy.update(.init(.visible), fullWidth: 240, at: 3.4)
        #expect(policy.presentation == .compact)
        policy.update(.init(.unknown), fullWidth: 240, at: 20)
        #expect(policy.presentation == .compact)
        policy.update(.init(.visible), fullWidth: 240, at: 21)
        policy.update(.init(.visible), fullWidth: 240, at: 21.4)
        #expect(policy.presentation == .full)
    }

    @Test func reducingTheStripTriesTheSmallerArtworkWhileTheCompactMeterIsHidden() {
        var policy = MenuBarOverflowPolicy(startingCompact: true)
        policy.update(.init(.hidden), fullWidth: 240, displayedWidth: 28, at: 0)
        policy.update(.init(.hidden), fullWidth: 240, displayedWidth: 28, at: 0.4)
        #expect(policy.presentation == .compactHidden)
        #expect(!policy.presentation.drawsCompactArtwork(fullWidth: 20, compactWidth: 28))
        let room = MenuBarOverflowPolicy.Sample(.visible, availableWidth: 22)
        policy.update(room, fullWidth: 20, displayedWidth: 20, at: 0.5)
        policy.update(room, fullWidth: 20, displayedWidth: 20, at: 0.9)
        #expect(policy.presentation == .full)
    }

    @Test func appActivationsPreserveBackoffUntilCapacityImproves() {
        var policy = MenuBarOverflowPolicy()
        let room = MenuBarOverflowPolicy.Sample(.visible, availableWidth: 300)
        policy.update(.init(.hidden), fullWidth: 240, at: 0)
        policy.update(.init(.hidden), fullWidth: 240, at: 0.4)
        policy.update(room, fullWidth: 240, at: 3)
        policy.update(room, fullWidth: 240, at: 3.4)
        #expect(policy.presentation == .full)
        policy.update(.init(.hidden), fullWidth: 240, at: 4)
        policy.update(.init(.hidden), fullWidth: 240, at: 4.4)
        #expect(policy.presentation == .compact)

        policy.layoutChanged()
        policy.update(room, fullWidth: 240, at: 7)
        policy.layoutChanged()
        policy.update(room, fullWidth: 240, at: 7.5)
        #expect(!policy.isSettling)

        let wider = MenuBarOverflowPolicy.Sample(.visible, availableWidth: 310)
        policy.update(wider, fullWidth: 240, at: 7.6)
        policy.update(wider, fullWidth: 240, at: 8)
        #expect(policy.presentation == .full)
    }
}
