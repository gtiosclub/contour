import ContourCore
import ContourMocks
import Foundation
import Testing
@testable import ContourFeedback

@Suite("Guidance arrival neighbours")
struct GuidanceArrivalNeighboursTests {
    // 8 above 0, centres 0.045 apart: closer than MockGuidance's 0.05 radius,
    // like the rows of a real keypad.
    private let eight = SurfaceMap.Button(label: "8", bounds: PanelRect(x: 0.45, y: 0.50, width: 0.06, height: 0.04), confidence: 1)
    private let zero = SurfaceMap.Button(label: "0", bounds: PanelRect(x: 0.45, y: 0.545, width: 0.06, height: 0.04), confidence: 1)

    @Test("A finger resting on 8 is within the radius of 0, but 8 is nearer")
    func neighbourVetoes() {
        let onEight = eight.bounds.center
        let candidate = MockGuidance.state(fingertip: onEight, target: zero.bounds.center, timestamp: Date())
        #expect(candidate.outcome == .arrived)
        #expect(!GuidanceArrivalNeighbours.targetIsNearest(onEight, target: zero, among: [eight, zero]))
    }

    @Test("A finger on the target, or in the gap nearer the target, keeps the candidate")
    func targetKeeps() {
        #expect(GuidanceArrivalNeighbours.targetIsNearest(zero.bounds.center, target: zero, among: [eight, zero]))
        let inGapNearZero = PanelPoint(x: 0.48, y: 0.544)
        #expect(GuidanceArrivalNeighbours.targetIsNearest(inGapNearZero, target: zero, among: [eight, zero]))
        let inGapNearEight = PanelPoint(x: 0.48, y: 0.541)
        #expect(!GuidanceArrivalNeighbours.targetIsNearest(inGapNearEight, target: zero, among: [eight, zero]))
    }

    @Test("No other buttons, or only the target, never vetoes")
    func aloneKeeps() {
        let anywhere = PanelPoint(x: 0.1, y: 0.9)
        #expect(GuidanceArrivalNeighbours.targetIsNearest(anywhere, target: zero, among: []))
        #expect(GuidanceArrivalNeighbours.targetIsNearest(anywhere, target: zero, among: [zero]))
    }

    @Test("A key box around a text-only target is the same spot, not a neighbour")
    func sameSpotNeverVetoes() {
        let printed = SurfaceMap.Button(label: "0", bounds: PanelRect(x: 0.47, y: 0.555, width: 0.02, height: 0.02), confidence: 0.6)
        let keyBox = SurfaceMap.Button(label: nil, bounds: zero.bounds, confidence: 0.9)
        let onKeyOffLabel = PanelPoint(x: 0.455, y: 0.58)
        #expect(GuidanceArrivalNeighbours.targetIsNearest(onKeyOffLabel, target: printed, among: [eight, keyBox, printed]))
        // The other way round: the printed label inside the target key.
        #expect(GuidanceArrivalNeighbours.targetIsNearest(printed.bounds.center, target: zero, among: [eight, zero, printed]))
    }

    @Test("Overlapping neighbours fall back to the nearer centre")
    func overlapUsesCentre() {
        let left = SurfaceMap.Button(label: "L", bounds: PanelRect(x: 0.10, y: 0.10, width: 0.20, height: 0.10), confidence: 1)
        let right = SurfaceMap.Button(label: "R", bounds: PanelRect(x: 0.25, y: 0.10, width: 0.20, height: 0.10), confidence: 1)
        let inOverlapNearerRight = PanelPoint(x: 0.29, y: 0.15)
        #expect(!GuidanceArrivalNeighbours.targetIsNearest(inOverlapNearerRight, target: left, among: [left, right]))
        #expect(GuidanceArrivalNeighbours.targetIsNearest(inOverlapNearerRight, target: right, among: [left, right]))
    }
}
