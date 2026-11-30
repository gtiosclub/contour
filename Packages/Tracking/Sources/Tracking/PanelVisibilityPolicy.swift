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
public struct PanelVisibilityPolicy: Sendable {
    private struct Trend: Sendable {
        var since: Date
        var startingGap: Double
        var closestGap: Double
        var warning: Bool
    }

    private var trends = [Trend?](repeating: nil, count: 4)
    private var lastFrame: Date?

    public init() {}

    public mutating func update(_ quad: PanelQuad?, at time: Date) -> PanelVisibilityAlert? {
        guard let quad else {
            resetTrends()
            lastFrame = nil
            return nil
        }
        if let lastFrame, !(0...0.4).contains(time.timeIntervalSince(lastFrame)) {
            resetTrends()
        }
        lastFrame = time
        let outline = [quad.topLeft, quad.topRight, quad.bottomRight, quad.bottomLeft]
        guard outline.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
            resetTrends()
            return nil
        }
        let center = outline.reduce(into: SIMD2<Double>.zero) { $0 += SIMD2($1.x - 0.5, $1.y - 0.5) }
        let direction: PanelVisibilityAlert.Direction = abs(center.x) >= abs(center.y)
            ? (center.x < 0 ? .left : .right)
            : (center.y < 0 ? .up : .down)
        if !Self.overlapsFrame(outline) {
            resetTrends()
            return .outOfView(direction)
        }

        let gaps = outline.reduce([1.0, 1, 1, 1]) { gaps, point in
            [min(gaps[0], point.x), min(gaps[1], 1 - point.x),
             min(gaps[2], point.y), min(gaps[3], 1 - point.y)]
        }
        for (edge, gap) in gaps.enumerated() {
            updateTrend(at: edge, gap: gap, time: time)
        }
        return trends.contains { $0?.warning == true } ? .drifting(direction) : nil
    }

    private mutating func updateTrend(at edge: Int, gap: Double, time: Date) {
        guard gap <= 0.08 else {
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
