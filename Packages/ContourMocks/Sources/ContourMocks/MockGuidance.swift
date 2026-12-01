//
//  MockGuidance.swift
//  ContourMocks — Experience / Mocks & Integration
//
//  ┌──────────────────────────────────────────────────────────────────────────┐
//  │  PLACEHOLDER WIRING — NOT ANYBODY'S FEATURE                              │
//  │                                                                          │
//  │  Something has to turn a TrackingFrame plus a chosen target into the     │
//  │  GuidanceState that FeedbackEngine consumes, or the Harness has nothing  │
//  │  to emit and ContourApp has nothing to wire. This is the smallest thing  │
//  │  that does it: subtract two points, normalize, check for arrival.        │
//  │                                                                          │
//  │  It is deliberately naive. There is no smoothing, no hysteresis, no      │
//  │  dwell time, no confidence gating beyond the crudest check. Whoever ends │
//  │  up owning the real pipeline replaces this outright — it lives in        │
//  │  ContourMocks precisely so that deleting it breaks nothing but mocks.    │
//  └──────────────────────────────────────────────────────────────────────────┘
//
//  COORDINATES: normalized panel space, (0,0) top-left, (1,1) bottom-right,
//  y DOWNWARD. See Packages/ContourCore/COORDINATES.md.
//

import ContourCore
import Foundation

/// Placeholder composition of `TrackingFrame` + target into `GuidanceState`.
///
/// Pure and deterministic: no state, no clock, no randomness.
public enum MockGuidance {

    /// The panel's diagonal, which is what `normalizedDistance` is measured
    /// against so that `1.0` means "opposite corner".
    public static let panelDiagonal = 2.0.squareRoot()

    /// Guidance for a fingertip heading toward a point.
    ///
    /// - Parameters:
    ///   - fingertip: current fingertip position, or `nil` if unobserved.
    ///   - target: where the fingertip should end up.
    ///   - timestamp: stamped onto the returned state.
    ///   - arrivalRadius: how close counts as arrived, in panel units.
    ///   - panelAspect: the panel's real height over its width. Panel space
    ///     stretches both axes to 0...1, so on a tall keypad strip one unit
    ///     sideways is much shorter than one unit down. The direction is taken
    ///     in real proportions, so "left or down first" follows the hand's
    ///     actual path. Distance and arrival stay in panel units.
    ///   - band: half-sizes of the target's arrival oval. Inside its row band
    ///     (or column band) but outside the oval, the direction runs straight
    ///     along the other axis. `nil` leaves the direction alone.
    public static func state(
        fingertip: PanelPoint?,
        target: PanelPoint,
        timestamp: Date,
        arrivalRadius: Double = 0.05,
        panelAspect: Double = 1,
        band: (x: Double, y: Double)? = nil
    ) -> GuidanceState {
        guard let fingertip else {
            return GuidanceState(timestamp: timestamp, vector: nil)
        }

        let raw = fingertip.vector(to: target)
        let distance = raw.magnitude

        if distance <= arrivalRadius {
            return GuidanceState(
                timestamp: timestamp,
                vector: .onTarget,
                outcome: .arrived
            )
        }

        var real = PanelVector(dx: raw.dx, dy: raw.dy * panelAspect)
        if let band {
            // Inside the key's row (or column) but outside its oval: go straight
            // along the other axis, so the turn comes near the key's edge, not at the
            // 0.01 dead zone (which the aspect shrinks to under a millimetre).
            // In both bands, finish the farther one.
            let ex = abs(raw.dx) / band.x, ey = abs(raw.dy) / band.y
            if ey <= 1, ex > 1 || ey < ex { real.dy = 0 } else if ex <= 1 { real.dx = 0 }
        }
        return GuidanceState(
            timestamp: timestamp,
            vector: GuidanceVector(
                direction: real.normalized ?? .zero,
                normalizedDistance: distance / panelDiagonal
            )
        )
    }

    /// Every number behind the arrival oval, in panel units, so they can be tuned
    /// on a real microwave in one place. Guesses from one microwave, simulated
    /// only; rough multi-step branch, not for merging.
    ///
    /// The other numbers that decide arrival live in ContourFeedback, which can't
    /// see this package: the 0.01 dead zone (`deadZone` in
    /// ExperienceDirectionInstruction.swift, where "Move slowly" replaces a
    /// direction), and the 1.25 s hold and 0.5 s dropout limit (`duration` and
    /// `maximumDropout` in GuidanceArrivalHold.swift). The dead zone is per axis
    /// and in panel diagonals, so 0.01 is a square of 0.014 panel units either side
    /// of the center. Where that square pokes out of a small oval (both half-sizes
    /// under about 0.02), a finger just outside the oval hears "Move slowly" with
    /// no direction to follow. That's at a panel aspect of 1, which is all guidance
    /// uses unless the straighter route is on. With it on, `state(for:)` puts the
    /// whole distance on one axis inside the oval's row or column band, so outside
    /// the oval there's always a direction while `floor` stays above 0.0142.
    public enum ArrivalTuning {
        /// Each half of the oval as a share of the key's width or height. Under
        /// 0.5, a key's oval stays inside the key and off its neighbour's center.
        public static let share = 0.45
        /// The smallest half-size, so a thin word box is still holdable.
        public static let floor = 0.015
        /// The largest half-sizes, so an oversized box can't swallow the panel.
        public static let widthCap = 0.12
        public static let heightCap = 0.05
        public static let exitScale = 1.15
    }

    /// Half-sizes of the oval that counts as arrived on `button`, in panel units.
    /// See `ArrivalTuning`.
    public static func arrivalZone(for button: SurfaceMap.Button) -> (x: Double, y: Double) {
        (x: min(max(ArrivalTuning.share * button.bounds.width, ArrivalTuning.floor), ArrivalTuning.widthCap),
         y: min(max(ArrivalTuning.share * button.bounds.height, ArrivalTuning.floor), ArrivalTuning.heightCap))
    }

    /// Whether `fingertip` is inside `button`'s arrival oval.
    public static func isInArrivalZone(_ fingertip: PanelPoint, of button: SurfaceMap.Button,
                                       scale: Double = 1) -> Bool {
        let zone = arrivalZone(for: button)
        let offset = fingertip.vector(to: button.bounds.center)
        let x = offset.dx / (zone.x * scale)
        let y = offset.dy / (zone.y * scale)
        return x * x + y * y <= 1
    }

    /// Guidance for one tracking frame heading toward a button.
    ///
    /// Maps the two tracking failure modes onto outcomes: `.lost` quality
    /// becomes `.lostTracking`, and a panel we can barely see becomes
    /// `.lowConfidence`.
    public static func state(
        for frame: TrackingFrame,
        target: SurfaceMap.Button,
        confidenceFloor: Double = 0.3,
        panelAspect: Double = 1
    ) -> GuidanceState {
        if frame.trackingQuality == .lost {
            return .outcome(.lostTracking, at: frame.timestamp)
        }

        if frame.panel.confidence < confidenceFloor {
            return .outcome(.lowConfidence, at: frame.timestamp)
        }

        if let fingertip = frame.fingertip, isInArrivalZone(fingertip, of: target) {
            return GuidanceState(timestamp: frame.timestamp, vector: .onTarget, outcome: .arrived)
        }

        return state(
            fingertip: frame.fingertip,
            target: target.bounds.center,
            timestamp: frame.timestamp,
            arrivalRadius: 0,
            panelAspect: panelAspect,
            band: panelAspect == 1 ? nil : arrivalZone(for: target)
        )
    }
}
