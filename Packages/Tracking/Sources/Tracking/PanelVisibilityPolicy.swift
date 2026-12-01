import ContourCore
import Foundation

public enum PanelVisibilityAlert: Equatable, Sendable {
    public enum Direction: String, Sendable {
        case left, right, up, down
    }

    case drifting(Direction)
    case outOfView(Direction)
}

/// Uses upright camera coordinates. The nearest edge controls when to warn,
/// and the panel center controls which way to aim the phone.
///
/// A drift warning holds until the panel is clearly back in: the edges that
/// drifted more than twice the margin from the view's for half a second. Tracking
/// jitters a panel at the margin back and forth every frame, and a warning that
/// came and went with it changed the screen and the voice every few frames. Its
/// direction changes the same way, only while an edge is at the margin and once
/// a new one has held for half a second.
public struct PanelVisibilityPolicy: Sendable {
    private struct Trend: Sendable {
        var since: Date
        var startingGap: Double
        var closestGap: Double
        var warning: Bool
    }

    /// The warning being given, once a drift started it.
    private struct Drift: Sendable {
        var direction: PanelVisibilityAlert.Direction
        /// The edges that drifted last, as indexes into the gaps: left, right, top, bottom.
        var edges: [Int]
        /// Since when the panel has been clearly in, or not seen.
        var clearSince: Date?
        /// Another direction, and since when it has held.
        var turning: (direction: PanelVisibilityAlert.Direction, since: Date)?
    }

    /// How close an edge of the panel comes to the view's before a drift counts.
    static let margin = 0.08
    /// How long the panel has to be clearly in, or a new direction to hold, to change the warning.
    static let settle: TimeInterval = 0.5

    private var trends = [Trend?](repeating: nil, count: 4)
    private var drift: Drift?
    private var lastFrame: Date?

    public init() {}

    public mutating func update(_ quad: PanelQuad?, at time: Date) -> PanelVisibilityAlert? {
        guard let quad else {
            resetTrends()
            lastFrame = nil
            return holdingDrift(clear: true, at: time)
        }
        if let lastFrame, !(0...0.4).contains(time.timeIntervalSince(lastFrame)) {
            resetTrends()
            if time < lastFrame { drift = nil }
        }
        lastFrame = time
        let outline = [quad.topLeft, quad.topRight, quad.bottomRight, quad.bottomLeft]
        guard outline.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
            resetTrends()
            return holdingDrift(clear: true, at: time)
        }
        let center = outline.reduce(into: SIMD2<Double>.zero) { $0 += SIMD2($1.x - 0.5, $1.y - 0.5) }
        let direction: PanelVisibilityAlert.Direction = abs(center.x) >= abs(center.y)
            ? (center.x < 0 ? .left : .right)
            : (center.y < 0 ? .up : .down)
        if !Self.overlapsFrame(outline) {
            resetTrends()
            drift = nil
            return .outOfView(direction)
        }

        let gaps = outline.reduce([1.0, 1, 1, 1]) { gaps, point in
            [min(gaps[0], point.x), min(gaps[1], 1 - point.x),
             min(gaps[2], point.y), min(gaps[3], 1 - point.y)]
        }
        for (edge, gap) in gaps.enumerated() {
            updateTrend(at: edge, gap: gap, time: time)
        }
        // The edges drifting now replace the ones before, so a panel too wide to
        // be clear of both sides still clears once the side that drifted is in.
        let drifting = trends.indices.filter { trends[$0]?.warning == true }
        if !drifting.isEmpty {
            if drift == nil { drift = Drift(direction: direction, edges: drifting) } else { drift?.edges = drifting }
        }
        // A drifted edge is back in once it is clearly in, or, for a panel too big
        // to be clearly in on that axis, out of the margin and no closer to its
        // side than the opposite edge is to its own (0^1 is left/right, 2^3 top/bottom).
        let clear = drift?.edges.allSatisfy {
            gaps[$0] > 2 * Self.margin || (gaps[$0] > Self.margin && gaps[$0] >= gaps[$0 ^ 1])
        } ?? true
        return holdingDrift(clear: clear, toward: gaps.min()! <= Self.margin ? direction : nil, at: time)
    }

    /// The drift warning, if one is being given, until the panel has been `clear`
    /// for `settle`. Its direction turns to `direction` once that has held as long.
    private mutating func holdingDrift(clear: Bool, toward direction: PanelVisibilityAlert.Direction? = nil,
                                       at time: Date) -> PanelVisibilityAlert? {
        guard var current = drift else { return nil }
        if clear {
            let since = current.clearSince ?? time
            guard time.timeIntervalSince(since) < Self.settle else {
                drift = nil
                return nil
            }
            current.clearSince = since
        } else {
            current.clearSince = nil
        }
        if let direction, direction != current.direction {
            let since = current.turning?.direction == direction ? current.turning!.since : time
            if time.timeIntervalSince(since) >= Self.settle {
                current.direction = direction
                current.turning = nil
            } else {
                current.turning = (direction, since)
            }
        } else if direction != nil {
            current.turning = nil
        }
        drift = current
        return .drifting(current.direction)
    }

    private mutating func updateTrend(at edge: Int, gap: Double, time: Date) {
        guard gap <= Self.margin else {
            trends[edge] = nil
            return
        }
        guard var current = trends[edge], gap <= current.closestGap + 0.008 else {
            trends[edge] = Trend(since: time, startingGap: gap, closestGap: gap, warning: false)
            return
        }
        // While stationary, keep the baseline recent. A single quick shift
        // after a long hold should not count as sustained outward movement.
        if current.startingGap == current.closestGap && abs(gap - current.startingGap) < 0.002 {
            current.since = time
        }
        current.closestGap = min(current.closestGap, gap)
        if time.timeIntervalSince(current.since) >= 0.35 && current.startingGap - gap >= 0.018 {
            current.warning = true
        }
        trends[edge] = current
    }

    private mutating func resetTrends() {
        trends = [Trend?](repeating: nil, count: 4)
    }

    /// Separating-axis test for two convex polygons. The camera frame contributes
    /// its horizontal and vertical axes, and each panel edge contributes a normal.
    private static func overlapsFrame(_ outline: [ImagePoint]) -> Bool {
        var axes = [SIMD2<Double>(1, 0), SIMD2<Double>(0, 1)]
        for index in outline.indices {
            let a = outline[index]
            let b = outline[(index + 1) % outline.count]
            axes.append(SIMD2(a.y - b.y, b.x - a.x))
        }
        return !axes.contains { axis in
            guard axis != .zero else { return false }
            let frameMin = min(0, axis.x) + min(0, axis.y)
            let frameMax = max(0, axis.x) + max(0, axis.y)
            let projected = outline.map { $0.x * axis.x + $0.y * axis.y }
            return projected.allSatisfy { $0 <= frameMin } || projected.allSatisfy { $0 >= frameMax }
        }
    }
}
