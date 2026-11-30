//
//  GuidanceTraceTests.swift
//  ContourTests
//
//  What the flight recorder says about arrival: which key vetoed it, and how
//  far the finger was from the target's oval.
//

import ContourCore
import ContourFeedback
import ContourMocks
import Testing
@testable import ContourApp

@MainActor
@Suite("Guidance trace")
struct GuidanceTraceTests {
    // A key, its printed label's box over it, and the key below, which overlaps it.
    private let target = SurfaceMap.Button(label: "Time Cook", bounds: PanelRect(x: 0.40, y: 0.60, width: 0.10, height: 0.10),
                                           confidence: 1)
    private let label = SurfaceMap.Button(label: "TIME COOK", bounds: PanelRect(x: 0.38, y: 0.58, width: 0.14, height: 0.14),
                                          confidence: 1)
    private let below = SurfaceMap.Button(label: "Power", bounds: PanelRect(x: 0.40, y: 0.68, width: 0.10, height: 0.10),
                                          confidence: 1)

    @Test("The vetoing key is the one the arrival check found, never a box on the target's spot")
    func namesTheKeyThatVetoed() {
        let buttons = [target, label, below]
        // Inside all three boxes, and nearer the lower key's centre than the target's.
        let fingertip = PanelPoint(x: 0.45, y: 0.695)
        #expect(!GuidanceArrivalNeighbours.targetIsNearest(fingertip, target: target, among: buttons))
        #expect(GuidanceTrace.vetoingKey(for: fingertip, target: target, among: buttons)?.id == below.id)

        // On the target's centre nothing vetoes, and nothing is named.
        let centre = target.bounds.center
        #expect(GuidanceArrivalNeighbours.targetIsNearest(centre, target: target, among: buttons))
        #expect(GuidanceTrace.vetoingKey(for: centre, target: target, among: buttons) == nil)
    }

    @Test("The zone is 0 at the target's centre and 1 at its oval's edge, on either axis")
    func measuresTheOval() {
        let centre = target.bounds.center
        let half = MockGuidance.arrivalZone(for: target)
        #expect(GuidanceTrace.zone(of: centre, on: target) == 0)
        #expect(abs(GuidanceTrace.zone(of: PanelPoint(x: centre.x + 2 * half.x, y: centre.y), on: target) - 2) < 1e-9)
        #expect(abs(GuidanceTrace.zone(of: PanelPoint(x: centre.x, y: centre.y - 0.5 * half.y), on: target) - 0.5) < 1e-9)

        let inside = PanelPoint(x: centre.x + 0.6 * half.x, y: centre.y + 0.6 * half.y)
        let outside = PanelPoint(x: centre.x + 0.8 * half.x, y: centre.y + 0.8 * half.y)
        #expect(GuidanceTrace.zone(of: inside, on: target) < 1 && MockGuidance.isInArrivalZone(inside, of: target))
        #expect(GuidanceTrace.zone(of: outside, on: target) > 1 && !MockGuidance.isInArrivalZone(outside, of: target))
    }
}
