import Foundation
import Testing
@testable import ContourApp

@MainActor
@Suite("Guidance loss episodes")
struct GuidanceLossEpisodeTests {
    @Test("A loss under 300 ms is ridden out and recovery starts a new episode")
    func briefRecovery() {
        var episode = GuidanceLossEpisode()
        let start = ContinuousClock.now
        #expect(episode.update(isUsable: false, at: start) == .ridingOut)
        #expect(episode.update(isUsable: false, at: start.advanced(by: .milliseconds(200))) == .ridingOut)
        #expect(episode.update(isUsable: true, at: start.advanced(by: .milliseconds(250))) == .resume)
        #expect(episode.update(isUsable: false, at: start.advanced(by: .seconds(1))) == .ridingOut)
        #expect(episode.update(isUsable: true, at: start.advanced(by: .seconds(1.1))) == .resume)
        #expect(episode.update(isUsable: false, at: start.advanced(by: .seconds(1.2))) == .ridingOut)
    }

    @Test("Sustained loss goes quiet once at 300 ms, announces once at 400 ms, and reset discards the old episode")
    func sustainedLossAndReset() {
        var episode = GuidanceLossEpisode()
        let start = ContinuousClock.now
        #expect(episode.update(isUsable: false, at: start) == .ridingOut)
        #expect(episode.update(isUsable: false, at: start.advanced(by: .milliseconds(299))) == .ridingOut)
        #expect(episode.update(isUsable: false, at: start.advanced(by: .milliseconds(300))) == .quiet)
        #expect(episode.update(isUsable: false, at: start.advanced(by: .milliseconds(399))) == .holdingLoss)
        #expect(episode.update(isUsable: false, at: start.advanced(by: .milliseconds(400))) == .announceLoss)
        #expect(episode.update(isUsable: false, at: start.advanced(by: .seconds(1))) == .holdingLoss)
        // Whole milliseconds: 1.25 - 1.1 in floating-point seconds is a hair under 150 ms.
        #expect(episode.update(isUsable: true, at: start.advanced(by: .milliseconds(1100))) == .holdingLoss)
        #expect(episode.update(isUsable: true, at: start.advanced(by: .milliseconds(1250))) == .resume)
        #expect(episode.update(isUsable: false, at: start.advanced(by: .milliseconds(1300))) == .ridingOut)
        episode.reset()
        #expect(episode.update(isUsable: false, at: start.advanced(by: .seconds(2))) == .ridingOut)
    }

    @Test("After the ride-out, a loss resumes only after 150 ms of steady sightings, without announcing")
    func quietLossNeedsStableRecovery() {
        var episode = GuidanceLossEpisode()
        let start = ContinuousClock.now
        func at(_ ms: Int) -> ContinuousClock.Instant { start.advanced(by: .milliseconds(ms)) }
        #expect(episode.update(isUsable: false, at: at(0)) == .ridingOut)
        #expect(episode.update(isUsable: false, at: at(300)) == .quiet)
        #expect(episode.update(isUsable: false, at: at(350)) == .holdingLoss)
        #expect(episode.update(isUsable: true, at: at(360)) == .holdingLoss)
        #expect(episode.update(isUsable: true, at: at(509)) == .holdingLoss)
        #expect(episode.update(isUsable: true, at: at(510)) == .resume)
    }

    @Test("Once quiet, isolated sightings keep one episode open through the announcement until the panel is steady")
    func intermittentRecovery() {
        var episode = GuidanceLossEpisode()
        let start = ContinuousClock.now
        func at(_ ms: Int) -> ContinuousClock.Instant { start.advanced(by: .milliseconds(ms)) }
        #expect(episode.update(isUsable: false, at: at(0)) == .ridingOut)
        #expect(episode.update(isUsable: false, at: at(300)) == .quiet)
        #expect(episode.update(isUsable: true, at: at(350)) == .holdingLoss)
        #expect(episode.update(isUsable: false, at: at(399)) == .holdingLoss)
        #expect(episode.update(isUsable: false, at: at(400)) == .announceLoss)
        #expect(episode.update(isUsable: true, at: at(450)) == .holdingLoss)
        #expect(episode.update(isUsable: false, at: at(500)) == .holdingLoss)
        #expect(episode.update(isUsable: true, at: at(550)) == .holdingLoss)
        #expect(episode.update(isUsable: true, at: at(850)) == .holdingLoss)
        #expect(episode.update(isUsable: true, at: at(1000)) == .resume)
        #expect(episode.update(isUsable: false, at: at(1050)) == .ridingOut)
    }

    @Test("A hand moving over the panel, losing it for under 300 ms at a time, is never quiet or announced")
    func flickerIsRiddenOut() {
        var episode = GuidanceLossEpisode()
        let start = ContinuousClock.now
        // 30 fps for 3 s: eight lost frames (231 ms), then one seen, over and over.
        for frame in 0..<90 {
            let isUsable = frame % 9 == 8
            let expected: GuidanceLossEpisode.Decision = isUsable ? .resume : .ridingOut
            #expect(episode.update(isUsable: isUsable, at: start.advanced(by: .milliseconds(frame * 33))) == expected)
        }
    }

    @Test("Frames far apart go straight past the ride-out to the announcement")
    func slowFramesStillAnnounce() {
        var episode = GuidanceLossEpisode()
        let start = ContinuousClock.now
        #expect(episode.update(isUsable: false, at: start) == .ridingOut)
        #expect(episode.update(isUsable: false, at: start.advanced(by: .milliseconds(500))) == .announceLoss)
    }
}
