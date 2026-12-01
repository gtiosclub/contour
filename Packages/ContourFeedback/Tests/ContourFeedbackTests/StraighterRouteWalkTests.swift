import ContourCore
import ContourMocks
import Foundation
import Testing
@testable import ContourFeedback

/// A finger moved in a straight line on the Demo Day keypad strip, 6 cm wide and
/// 20.3 cm tall, at 30 frames a second. Each frame's guidance goes through the
/// direction instruction that the voice and the text both follow.
@Suite("Straighter route walks on the Demo Day strip")
struct StraighterRouteWalkTests {
    private let start = SurfaceMap.Button(label: "Start", bounds: PanelRect(x: 0.616, y: 0.746, width: 0.25, height: 0.06),
                                          confidence: 1)
    private let aspect = 20.3 / 6

    private struct Walk {
        /// Each change of cue, and where the finger was when it changed.
        var cues: [(cue: String, at: PanelPoint)] = []
        var arrived = false
        var said: [String] { cues.map(\.cue) }
    }

    /// The straighter route as the pipeline runs it with the switch on.
    private func straighter(_ point: PanelPoint) -> GuidanceState {
        MockGuidance.state(for: frame(at: point), target: start, panelAspect: aspect)
    }

    /// The switch off, as shipped.
    private func off(_ point: PanelPoint) -> GuidanceState {
        MockGuidance.state(for: frame(at: point), target: start)
    }

    /// The aspect on the direction alone, with no band: the route that bounced.
    private func aspectOnly(_ point: PanelPoint) -> GuidanceState {
        if MockGuidance.isInArrivalZone(point, of: start) { return .outcome(.arrived, at: Date()) }
        return MockGuidance.state(fingertip: point, target: start.bounds.center, timestamp: Date(),
                                  arrivalRadius: 0, panelAspect: aspect)
    }

    private func frame(at point: PanelPoint) -> TrackingFrame {
        TrackingFrame(timestamp: Date(), fingertip: point, panel: MockTrackingSource().frame(atStep: 0).panel,
                      trackingQuality: .good)
    }

    private func walk(from a: PanelPoint, to b: PanelPoint, cmPerSecond: Double,
                      guide: (PanelPoint) -> GuidanceState) throws -> Walk {
        let centimetres = hypot((b.x - a.x) * 6, (b.y - a.y) * 20.3)
        let frames = Int(centimetres / cmPerSecond * 30)
        var instruction = ExperienceDirectionInstruction()
        var walk = Walk()
        for i in 0...frames {
            let s = Double(i) / Double(frames)
            let point = PanelPoint(x: a.x + (b.x - a.x) * s, y: a.y + (b.y - a.y) * s)
            let state = guide(point)
            if state.outcome == .arrived { walk.arrived = true; break }
            instruction.update(try #require(state.vector), at: Double(i) / 30)
            let cue = switch instruction.voiceGuidance {
            case .direction(let direction, _): direction.rawValue
            default: "\(instruction.voiceGuidance)"
            }
            if cue != walk.cues.last?.cue { walk.cues.append((cue, point)) }
        }
        return walk
    }

    /// 0.815 is near the edge of Start's arrival column, so on the way down the finger
    /// crosses a corner of the oval, inside both bands, where the farther axis
    /// is finished. At some speeds that says left a frame or two before arriving.
    @Test("From inside Start's column, the route goes down onto it, not sideways first", arguments: [1.0, 1.5, 2.5])
    func inColumnGoesStraightDown(cmPerSecond: Double) throws {
        let from = PanelPoint(x: 0.815, y: 0.705), to = PanelPoint(x: 0.815, y: 0.85)
        let route = try walk(from: from, to: to, cmPerSecond: cmPerSecond, guide: straighter)
        #expect(route.arrived)
        #expect(route.said.first == "down")
        #expect(route.cues.dropFirst().allSatisfy { $0.cue == "left" && abs($0.at.y - start.bounds.center.y) <= 0.027 })
        // With the switch off it starts sideways.
        #expect(try walk(from: from, to: to, cmPerSecond: cmPerSecond, guide: off).said.first == "left")
    }

    /// The finger goes straight down past Start's row. The cue should turn left
    /// once the finger is in the row, and never say up first.
    @Test("From beside Start, the cue turns left in its row with no up first", arguments: [1.0, 1.5, 2.5])
    func besideTurnsInRow(cmPerSecond: Double) throws {
        let from = PanelPoint(x: 0.95, y: 0.60), to = PanelPoint(x: 0.95, y: 0.85)
        let route = try walk(from: from, to: to, cmPerSecond: cmPerSecond, guide: straighter)
        #expect(route.said == ["down", "left"])
        let turn = try #require(route.cues.last?.at)
        #expect(abs(turn.y - start.bounds.center.y) <= 0.027)
    }

    @Test("Without the band, a brisk finger beside Start hears up before it ever hears left")
    func aspectAloneBounces() throws {
        let route = try walk(from: PanelPoint(x: 0.95, y: 0.60), to: PanelPoint(x: 0.95, y: 0.85),
                             cmPerSecond: 2.5, guide: aspectOnly)
        #expect(route.said == ["down", "up"])
    }

    @Test("From far above beside Start, the route is no worse than with the switch off", arguments: [1.0, 2.5])
    func farAboveNoWorse(cmPerSecond: Double) throws {
        let from = PanelPoint(x: 0.95, y: 0.40), to = PanelPoint(x: 0.95, y: 0.85)
        let now = try walk(from: from, to: to, cmPerSecond: cmPerSecond, guide: straighter)
        let before = try walk(from: from, to: to, cmPerSecond: cmPerSecond, guide: off)
        #expect(now.said == ["down", "left"])
        #expect(before.said == ["down", "left"])
        // It turns no later on the way down.
        let turn = try #require(now.cues.last?.at), turnBefore = try #require(before.cues.last?.at)
        #expect(turn.y <= turnBefore.y)
    }
}
