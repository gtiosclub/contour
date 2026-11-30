import ContourCore
import Foundation
import Testing
@testable import ContourApp

@MainActor
@Suite("Live practice guidance")
struct PracticeGuidanceTests {
    @Test("Movement cues point from the fingertip to the practice target")
    func pointsTowardTarget() throws {
        var practice = PracticeGuidance()
        let state = practice.update(fingertip: ImagePoint(x: 0.2, y: 0.5), timestamp: .now)
        let vector = try #require(state.vector)
        #expect(vector.direction == PanelVector(dx: 1, dy: 0))
        #expect(vector.normalizedDistance > 0)
    }

    @Test("A portrait preview target uses the same radius along both visible axes")
    func respectsPreviewAspectRatio() throws {
        let time = Date.now
        var practice = PracticeGuidance()
        let inside = practice.update(fingertip: ImagePoint(x: 0.55, y: 0.5),
                                     timestamp: time, imageAspectRatio: 0.5)
        let outside = practice.update(fingertip: ImagePoint(x: 0.5, y: 0.55),
                                      timestamp: time, imageAspectRatio: 0.5)
        #expect(inside.vector == .onTarget)
        #expect(try #require(outside.vector).normalizedDistance > 0)
    }

    @Test("Arrival requires consecutive fingertip samples and resets when tracking drops")
    func requiresUninterruptedHold() {
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let target = PracticeGuidance.target
        var practice = PracticeGuidance()
        #expect(practice.update(fingertip: target, timestamp: start).vector == .onTarget)
        #expect(practice.update(fingertip: target, timestamp: start.addingTimeInterval(0.25)).outcome == nil)
        #expect(practice.update(fingertip: nil, timestamp: start.addingTimeInterval(0.3)).vector == nil)
        #expect(practice.update(fingertip: target, timestamp: start.addingTimeInterval(0.6)).outcome == nil)
        #expect(practice.update(fingertip: target, timestamp: start.addingTimeInterval(1.0)).outcome == nil)
        #expect(practice.update(fingertip: target, timestamp: start.addingTimeInterval(1.28)).outcome == nil)
        #expect(practice.update(fingertip: target, timestamp: start.addingTimeInterval(1.6)).outcome == .arrived)
    }
}
