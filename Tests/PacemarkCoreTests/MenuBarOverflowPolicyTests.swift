import Testing
@testable import PacemarkCore

struct MenuBarOverflowPolicyTests {
    @Test func compactNeedsStableEvidenceAndRestoresWithSpareRoom() {
        var policy = MenuBarOverflowPolicy()
        policy.update(.init(.visible, availableWidth: 199), fullWidth: 200, at: 0)
        policy.update(.init(.visible, availableWidth: 200), fullWidth: 200, at: 0.4)
        #expect(policy.presentation == .full)

        policy.update(.init(.visible, availableWidth: 199), fullWidth: 200, at: 1)
        policy.update(.init(.visible, availableWidth: 199), fullWidth: 200, at: 1.4)
        #expect(policy.presentation == .compact)

        policy.update(.init(.visible, availableWidth: 208), fullWidth: 200, at: 2)
        #expect(!policy.isSettling)
        policy.update(.init(.visible, availableWidth: 207), fullWidth: 200, at: 4)
        #expect(!policy.isSettling)
        policy.update(.init(.visible, availableWidth: 208), fullWidth: 200, at: 5)
        #expect(policy.presentation == .compact)
        policy.update(.init(.visible, availableWidth: 208), fullWidth: 200, at: 5.4)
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
