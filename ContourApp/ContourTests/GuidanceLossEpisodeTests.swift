import Foundation
import Testing
@testable import ContourApp

@MainActor
@Suite("Guidance loss episodes")
struct GuidanceLossEpisodeTests {
    @Test("Brief panel loss suspends once and resumes without announcing loss")
    func briefRecovery() {
        var episode = GuidanceLossEpisode()
        let start = ContinuousClock.now
        func at(_ ms: Int) -> ContinuousClock.Instant { start.advanced(by: .milliseconds(ms)) }
        #expect(episode.update(isUsable: false, at: at(0)) == .quiet)
        #expect(episode.update(isUsable: false, at: at(50)) == .holdingLoss)
        #expect(episode.update(isUsable: true, at: at(100)) == .holdingLoss)
        #expect(episode.update(isUsable: true, at: at(249)) == .holdingLoss)
        #expect(episode.update(isUsable: true, at: at(250)) == .resume)
    }

    @Test("Intermittent sightings keep one loss episode until the panel is stable")
    func intermittentRecovery() {
        var episode = GuidanceLossEpisode()
        let start = ContinuousClock.now
        func at(_ ms: Int) -> ContinuousClock.Instant { start.advanced(by: .milliseconds(ms)) }
        #expect(episode.update(isUsable: false, at: at(0)) == .quiet)
        #expect(episode.update(isUsable: true, at: at(300)) == .holdingLoss)
        #expect(episode.update(isUsable: false, at: at(399)) == .holdingLoss)
        #expect(episode.update(isUsable: false, at: at(400)) == .announceLoss)
        #expect(episode.update(isUsable: true, at: at(450)) == .holdingLoss)
        #expect(episode.update(isUsable: false, at: at(500)) == .holdingLoss)
        #expect(episode.update(isUsable: true, at: at(550)) == .holdingLoss)
        #expect(episode.update(isUsable: true, at: at(850)) == .holdingLoss)
        #expect(episode.update(isUsable: true, at: at(1000)) == .resume)
        #expect(episode.update(isUsable: false, at: at(1050)) == .quiet)
    }
}
