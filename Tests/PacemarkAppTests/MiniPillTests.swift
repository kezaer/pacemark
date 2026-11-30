import Foundation
import SwiftUI
import Testing
import PacemarkCore
@testable import Pacemark

@MainActor
@Suite(.sharedAppState)
struct MiniPillTests {
    @Test func fallingDropStaysInsideTheVesselAtTheReadableFloor() throws {
        for frame in 0..<14 {
            let pose = MiniPillPose(mode: .drip, level: 0.7,
                                    date: Date(timeIntervalSince1970: Double(frame) / 30), reduceMotion: false)
            let drop = try #require(pose.drop)
            #expect(drop.width >= 1.2)
            #expect(MiniPillPose.inner.contains(drop))
        }
    }

    @Test func reduceMotionHasDateIndependentDistinctWorkingAndWaitingStills() {
        let dates = [Date(timeIntervalSince1970: 0.1), Date(timeIntervalSince1970: 0.8)]
        let waits = dates.map { MiniPillPose(mode: .drip, level: 0.46, date: $0, reduceMotion: true) }
        let work = dates.map { MiniPillPose(mode: .slosh, level: 0.46, date: $0, reduceMotion: true) }
        #expect(waits.allSatisfy { $0.level == 0 && $0.drop == nil && $0.ripple == nil && $0.wavePhase == nil })
        #expect(work.allSatisfy { $0.level == 0.46 && $0.drop == nil && $0.wavePhase == nil })
        #expect(waits[0].liquidPath == waits[1].liquidPath)
        #expect(work[0].liquidPath == work[1].liquidPath)
        #expect(waits[0].liquidPath != work[0].liquidPath)
    }

    @Test func drainUsesTheStartingLevelAndFinishesEmpty() {
        let date = Date(timeIntervalSince1970: 0)
        #expect(MiniPillPose(mode: .drain(progress: 0), level: 0.73, date: date, reduceMotion: false).level == 0.73)
        #expect(MiniPillPose(mode: .drain(progress: 1), level: 0.73, date: date, reduceMotion: false).level == 0)
    }

    @Test nonisolated func timelinePausesWhenStillPinnedOrAfterItsTail() {
        let now = Date(timeIntervalSince1970: 10)
        #expect(LoadingTimeline<EmptyView>.isPaused(active: false, until: nil, now: now, pinned: false))
        #expect(LoadingTimeline<EmptyView>.isPaused(active: true, until: nil, now: now, pinned: true))
        #expect(!LoadingTimeline<EmptyView>.isPaused(active: false, until: now.addingTimeInterval(0.2), now: now, pinned: false))
        #expect(LoadingTimeline<EmptyView>.isPaused(active: false, until: now, now: now, pinned: false))
    }

    @Test nonisolated func timelineExpirySettlesTheWaveAndHoldWhilePinnedRendersStayFixed() {
        let lastTick = Date(timeIntervalSince1970: 10.9)
        let now = Date(timeIntervalSince1970: 11.01)
        let end = Date(timeIntervalSince1970: 10.55)
        let paused = LoadingTimeline<EmptyView>.isPaused(active: false, until: Date(timeIntervalSince1970: 11), now: now, pinned: false)
        let settled = LoadingTimeline<EmptyView>.frameDate(pinned: nil, paused: paused, now: now, scheduled: lastTick)
        #expect(settled == now)
        #expect(!LoadingMotionClock.isSloshing(active: false, endedAt: end, now: settled))
        let work = VisibleRefreshWork(clearedAt: Date(timeIntervalSince1970: 10.5))
        #expect(!work.showsPopoverReceipt(at: settled))

        let running = LoadingTimeline<EmptyView>.frameDate(pinned: nil, paused: false, now: now, scheduled: lastTick)
        #expect(running == lastTick)
        #expect(work.showsPopoverReceipt(at: running))
        let pinned = LoadingTimeline<EmptyView>.frameDate(pinned: lastTick, paused: true, now: now, scheduled: now)
        #expect(pinned == lastTick)
        #expect(LoadingMotionClock.isSloshing(active: false, endedAt: end, now: pinned))
    }
}
