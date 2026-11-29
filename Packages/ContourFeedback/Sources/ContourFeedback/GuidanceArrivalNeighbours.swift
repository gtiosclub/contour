//
//  GuidanceArrivalNeighbours.swift
//  ContourFeedback — Experience / Outcome Signals & Harness
//
//  The arrival candidate is measured from the target alone: a radius (or oval)
//  around its centre. On a real keypad the rows can sit closer together than
//  that radius, so a finger resting on 8 is "within reach" of 0 and, after the
//  dwell, the user is told they reached 0. This check vetoes a candidate when
//  another button on the panel is nearer the fingertip than the target.
//

import ContourCore

public enum GuidanceArrivalNeighbours {

    /// Whether no other button in `buttons` is nearer `fingertip` than `target`.
    ///
    /// Nearness is the distance to a button's bounds (zero anywhere inside), then
    /// the distance to its centre to break ties, so a finger inside a neighbour's
    /// bounds always loses the target. A button that contains the target's centre,
    /// or whose centre the target contains, is the same spot on the panel (a key
    /// and its printed label, or a box around a group of keys) and never vetoes.
    public static func targetIsNearest(_ fingertip: PanelPoint,
                                       target: SurfaceMap.Button,
                                       among buttons: [SurfaceMap.Button]) -> Bool {
        let mine = nearness(of: fingertip, to: target.bounds)
        return !buttons.contains { other in
            guard other.id != target.id,
                  !other.bounds.contains(target.bounds.center),
                  !target.bounds.contains(other.bounds.center) else { return false }
            let theirs = nearness(of: fingertip, to: other.bounds)
            return theirs.edge < mine.edge || (theirs.edge == mine.edge && theirs.centre < mine.centre)
        }
    }

    /// Distance from `point` to `rect`'s edge (zero inside), then to its centre.
    static func nearness(of point: PanelPoint, to rect: PanelRect) -> (edge: Double, centre: Double) {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return (edge: (dx * dx + dy * dy).squareRoot(), centre: point.distance(to: rect.center))
    }
}
