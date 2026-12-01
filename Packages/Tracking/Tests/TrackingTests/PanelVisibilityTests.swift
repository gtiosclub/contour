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
        // Back inside the margin isn't clearly in yet.
        #expect(policy.update(quad(right: 0.92), at: start + 0.6) == .drifting(.right))
        // Clearly in, every edge more than 0.16 from the view's, for half a second.
        #expect(policy.update(quad(right: 0.8), at: start + 0.7) == .drifting(.right))
        #expect(policy.update(quad(right: 0.8), at: start + 1.1) == .drifting(.right))
        #expect(policy.update(quad(right: 0.8), at: start + 1.2) == nil)
    }

    @Test func jitterAtTheMarginNeverFlipsTheWarning() {
        var policy = PanelVisibilityPolicy()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        _ = policy.update(quad(right: 0.93), at: start)
        _ = policy.update(quad(right: 0.94), at: start + 0.2)
        #expect(policy.update(quad(right: 0.95), at: start + 0.4) == .drifting(.right))
        // 30 fps for 4 s, jumping in and out across the margin, and once lost
        // for a frame: the warning never drops.
        for frame in 1...120 {
            let right = [0.95, 0.9, 0.97, 0.86][frame % 4]
            let quad: PanelQuad? = frame == 60 ? nil : quad(right: right)
            #expect(policy.update(quad, at: start + 0.4 + Double(frame) / 30) == .drifting(.right), "frame \(frame)")
        }
    }

    @Test func clearlyInForUnderHalfASecondKeepsTheWarning() {
        var policy = PanelVisibilityPolicy()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        _ = policy.update(quad(right: 0.93), at: start)
        _ = policy.update(quad(right: 0.94), at: start + 0.2)
        #expect(policy.update(quad(right: 0.95), at: start + 0.4) == .drifting(.right))
        #expect(policy.update(quad(right: 0.7), at: start + 0.5) == .drifting(.right))
        #expect(policy.update(quad(right: 0.7), at: start + 0.9) == .drifting(.right))
        // Near the edge again before the half second was up starts the clock over.
        #expect(policy.update(quad(right: 0.9), at: start + 0.95) == .drifting(.right))
        #expect(policy.update(quad(right: 0.7), at: start + 1.0) == .drifting(.right))
        #expect(policy.update(quad(right: 0.7), at: start + 1.4) == .drifting(.right))
        #expect(policy.update(quad(right: 0.7), at: start + 1.5) == nil)
    }

    @Test func directionTurnsOnlyOnceTheNewOneHolds() {
        var policy = PanelVisibilityPolicy()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        _ = policy.update(quad(right: 0.93), at: start)
        _ = policy.update(quad(right: 0.94), at: start + 0.2)
        #expect(policy.update(quad(right: 0.95), at: start + 0.4) == .drifting(.right))
        // The panel's centre goes below and right of the view's, further down than right.
        let low = PanelQuad(topLeft: .init(x: 0.55, y: 0.6), topRight: .init(x: 0.95, y: 0.6),
                            bottomRight: .init(x: 0.95, y: 0.98), bottomLeft: .init(x: 0.55, y: 0.98))
        #expect(policy.update(low, at: start + 0.5) == .drifting(.right))
        #expect(policy.update(quad(right: 0.95), at: start + 0.6) == .drifting(.right))
        #expect(policy.update(low, at: start + 0.7) == .drifting(.right))
        #expect(policy.update(low, at: start + 1.1) == .drifting(.right))
        #expect(policy.update(low, at: start + 1.2) == .drifting(.down))
    }

    @Test func overshootingBackIntoViewNeverTurnsTheWarningAround() {
        var policy = PanelVisibilityPolicy()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        _ = policy.update(quad(right: 0.93), at: start)
        _ = policy.update(quad(right: 0.94), at: start + 0.2)
        #expect(policy.update(quad(right: 0.95), at: start + 0.4) == .drifting(.right))
        // Aimed right and a little past: left of centre, but no edge near the view's.
        let back = start + 0.5
        for frame in 0...30 {
            let time = back + Double(frame) / 30
            let alert = policy.update(quad(right: 0.6), at: time)
            #expect(alert != .drifting(.left), "frame \(frame)")
            if time.timeIntervalSince(back) >= 0.5 { #expect(alert == nil, "frame \(frame)") }
        }
    }

    @Test func aTallPanelClearsOnceTheEdgeThatDriftedIsBackIn() {
        var policy = PanelVisibilityPolicy()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        // 0.8 tall, so its top and bottom are never more than 0.16 in.
        _ = policy.update(quad(right: 0.93, top: 0.1, bottom: 0.9), at: start)
        _ = policy.update(quad(right: 0.94, top: 0.1, bottom: 0.9), at: start + 0.2)
        #expect(policy.update(quad(right: 0.95, top: 0.1, bottom: 0.9), at: start + 0.4) == .drifting(.right))
        #expect(policy.update(quad(right: 0.75, top: 0.1, bottom: 0.9), at: start + 0.5) == .drifting(.right))
        #expect(policy.update(quad(right: 0.75, top: 0.1, bottom: 0.9), at: start + 0.8) == .drifting(.right))
        #expect(policy.update(quad(right: 0.75, top: 0.1, bottom: 0.9), at: start + 1.0) == nil)
    }

    @Test func aPanelTallerThanTheViewsMiddleClearsAfterDriftingDown() {
        var policy = PanelVisibilityPolicy()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        // 0.8 tall and drifting down: its bottom can never be more than 0.16 in
        // while the top stays out of the margin.
        _ = policy.update(quad(right: 0.75, top: 0.13, bottom: 0.93), at: start)
        _ = policy.update(quad(right: 0.75, top: 0.14, bottom: 0.94), at: start + 0.2)
        #expect(policy.update(quad(right: 0.75, top: 0.15, bottom: 0.95), at: start + 0.4) == .drifting(.down))
        var results: [PanelVisibilityAlert?] = []
        for frame in 0...30 {
            results.append(policy.update(quad(right: 0.75, top: 0.05, bottom: 0.85), at: start + 0.5 + Double(frame) / 30))
        }
        #expect(!results.contains(.drifting(.up)))
        // Clear for half a second from +0.5 s, then gone.
        #expect(results.suffix(15).allSatisfy { $0 == nil })
    }

    @Test func outOfViewReplacesTheDriftAndStartsOver() {
        var policy = PanelVisibilityPolicy()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        _ = policy.update(quad(right: 0.93), at: start)
        _ = policy.update(quad(right: 0.94), at: start + 0.2)
        #expect(policy.update(quad(right: 0.95), at: start + 0.4) == .drifting(.right))
        #expect(policy.update(quad(right: 1.65), at: start + 0.5) == .outOfView(.right))
        // Back in view, still by the edge but not drifting out: no warning.
        #expect(policy.update(quad(right: 0.95), at: start + 0.6) == nil)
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

    private func quad(right: Double, top: Double = 0.3, bottom: Double = 0.7) -> PanelQuad {
        PanelQuad(topLeft: .init(x: right - 0.5, y: top), topRight: .init(x: right, y: top),
                  bottomRight: .init(x: right, y: bottom), bottomLeft: .init(x: right - 0.5, y: bottom))
    }
}
