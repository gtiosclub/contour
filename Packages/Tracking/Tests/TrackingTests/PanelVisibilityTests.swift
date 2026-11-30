import ContourCore
import Foundation
import Testing
@testable import Tracking

struct PanelVisibilityTests {
    @Test func slowDriftWarnsAndClearsAfterCorrection() {
        var policy = PanelVisibilityPolicy()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        #expect(policy.update(quad(right: 0.93), at: start) == nil)
        #expect(policy.update(quad(right: 0.94), at: start + 0.2) == nil)
        #expect(policy.update(quad(right: 0.95), at: start + 0.4) == .drifting(.right))
        #expect(policy.update(quad(right: 0.92), at: start + 0.6) == nil)
    }

    @Test func panelCenterCanBeOffscreenWhilePanelIsVisible() {
        var policy = PanelVisibilityPolicy()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        #expect(policy.update(quad(right: 1.4), at: start) == nil)
        #expect(policy.update(quad(right: 1.65), at: start + 0.1) == .outOfView(.right))
        #expect(policy.update(nil, at: start + 0.2) == nil)
    }

    @Test func stationaryPanelNearEdgeStaysQuiet() {
        var policy = PanelVisibilityPolicy()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        for step in 0...10 {
            #expect(policy.update(quad(right: 0.98), at: start + Double(step) * 0.1) == nil)
        }
    }

    @Test func diagonalPanelCanMissTheFrameEvenWhenItsBoundsOverlap() {
        var policy = PanelVisibilityPolicy()
        let diagonal = PanelQuad(topLeft: .init(x: 0.9, y: -0.4), topRight: .init(x: 1.4, y: 0.1),
                                 bottomRight: .init(x: 1.5, y: 0), bottomLeft: .init(x: 1, y: -0.5))
        #expect(policy.update(diagonal, at: Date()) == .outOfView(.right))
    }

    private func quad(right: Double) -> PanelQuad {
        PanelQuad(topLeft: .init(x: right - 0.5, y: 0.3), topRight: .init(x: right, y: 0.3),
                  bottomRight: .init(x: right, y: 0.7), bottomLeft: .init(x: right - 0.5, y: 0.7))
    }
}
