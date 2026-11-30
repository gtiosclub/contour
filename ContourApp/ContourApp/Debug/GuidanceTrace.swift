import ContourCore
import ContourFeedback
import Foundation
import SurfaceUnderstanding
import Synchronization
import Tracking

/// One guidance run in DebugTrace. Each change is a line as it happens, never a
/// line per frame, and once a second a summary: how many frames came and how
/// late, how often the finger was seen, and the cue being given.
/// Release builds do nothing here.
final class GuidanceTrace {
    #if DEBUG
    private let target: String
    private let feedback: any FeedbackEngine
    private let started = ContinuousClock.now
    private var ticker: Task<Void, Never>?
    private var second = Second()
    private var frames = 0
    private var cameraFrames = DebugTrace.cameraFrames.load(ordering: .relaxed)
    private var quality: TrackingQuality?
    private var source: String?
    private var gap: String?
    private var holding: ContinuousClock.Instant?
    private var arrived = false
    private var loss: ContinuousClock.Instant?
    private var decision = GuidanceLossEpisode.Decision.resume
    private var vetoing = false
    private var vetoed = false

    /// Counts for one summary line.
    private struct Second {
        var frames = 0, seen = 0, good = 0, degraded = 0, lost = 0, vetoed = 0
        var totalLateness = 0.0, lateness = 0.0
        var changes = 0, unlogged = 0
    }

    /// The most changes logged in a second. A finger at the edge of view can flip
    /// some of these every frame, and past this they're only counted.
    private static let changesPerSecond = 10
    #endif

    init(target: String?, method: String, feedback: any FeedbackEngine) {
        #if DEBUG
        self.target = target ?? "unlabeled"
        self.feedback = feedback
        DebugTrace.log("guidance.start", ["target": self.target, "method": method])
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.summary()
            }
        }
        #endif
    }

    /// Every frame that reached the guidance policy, with what it decided.
    func frame(_ frame: TrackingFrame, state: GuidanceState, decision next: GuidanceLossEpisode.Decision,
               status: HybridTrackingDiagnostics?, at now: ContinuousClock.Instant) {
        #if DEBUG
        frames += 1
        second.frames += 1
        if frame.fingertip != nil { second.seen += 1 }
        switch frame.trackingQuality {
        case .good: second.good += 1
        case .degraded: second.degraded += 1
        case .lost: second.lost += 1
        }
        // From the camera taking the frame to guidance getting it.
        let late = max(0, -frame.timestamp.timeIntervalSinceNow * 1000)
        second.totalLateness += late
        second.lateness = max(second.lateness, late)
        if vetoing { second.vetoed += 1 }
        vetoed = vetoing
        vetoing = false
        source = status?.source.rawValue

        if frame.trackingQuality != quality {
            change("track.quality", ["from": quality?.rawValue, "to": frame.trackingQuality.rawValue,
                                     "source": status?.source.rawValue, "mode": status?.mode.rawValue,
                                     "message": status?.message])
            quality = frame.trackingQuality
        }

        let onTarget = state.vector == .onTarget
        if onTarget, holding == nil {
            holding = now
            change("guide.hold.start")
        } else if !onTarget, let began = holding {
            holding = nil
            arrived = false
            change("guide.hold.reset", ["ms": DebugTrace.ms(began.duration(to: now)),
                                        "quality": frame.trackingQuality.rawValue, "tip": frame.fingertip != nil])
        }
        if state.outcome == .arrived, !arrived, let began = holding {
            arrived = true
            DebugTrace.log("guide.hold.done", ["ms": DebugTrace.ms(began.duration(to: now))])
        }

        let lost = loss.map { DebugTrace.ms($0.duration(to: now)) }
        if next == .ridingOut, decision != .ridingOut {
            loss = now
            change("guide.rideout.start", ["quality": frame.trackingQuality.rawValue])
        }
        if decision == .ridingOut, next != .ridingOut {
            change("guide.rideout.end", ["ms": lost, "then": "\(next)"])
        }
        if next == .announceLoss { DebugTrace.log("guide.loss", ["ms": lost]) }
        if next == .resume, decision != .resume, decision != .ridingOut { change("guide.recovered", ["ms": lost]) }
        if next == .resume { loss = nil }
        decision = next
        #endif
    }

    /// The status line's "Panel lost." or "No fingertip seen.", or `nil` once
    /// there's a direction again.
    func gap(_ gap: String?) {
        #if DEBUG
        self.gap = gap
        change("guide.gap", ["gap": gap])
        #endif
    }

    /// Arrival at `target` was vetoed because another key is nearer the finger.
    func veto(_ target: SurfaceMap.Button, fingertip: PanelPoint, buttons: [SurfaceMap.Button]) {
        #if DEBUG
        vetoing = true
        guard !vetoed else { return }
        // Nearest by distance to the key's edge, as GuidanceArrivalNeighbours measures.
        func edge(_ rect: PanelRect) -> Double {
            let dx = max(rect.minX - fingertip.x, 0, fingertip.x - rect.maxX)
            let dy = max(rect.minY - fingertip.y, 0, fingertip.y - rect.maxY)
            return (dx * dx + dy * dy).squareRoot()
        }
        let nearer = buttons.filter { $0.id != target.id }.min { edge($0.bounds) < edge($1.bounds) }
        change("guide.veto", ["target": target.label, "nearer": nearer?.label])
        #endif
    }

    func end(arrived: Bool, cannotTrack: Bool, error: String?, cancelled: Bool, superseded: Bool) {
        #if DEBUG
        ticker?.cancel()
        ticker = nil
        if second.frames > 0 { summary() }
        let reason = arrived ? "arrived" : cannotTrack ? "cannotTrack"
            : cancelled ? "cancelled" : superseded ? "superseded" : "streamEnded"
        DebugTrace.log("guidance.end", ["target": target, "reason": reason, "error": error, "frames": frames,
                                        "ms": DebugTrace.ms(since: started)])
        #endif
    }

    #if DEBUG
    private func change(_ event: String, _ fields: @autoclosure () -> [String: any TraceValue] = [:]) {
        guard second.changes < Self.changesPerSecond else {
            second.unlogged += 1
            return
        }
        second.changes += 1
        DebugTrace.log(event, fields())
    }

    private func summary() {
        let counted = DebugTrace.cameraFrames.load(ordering: .relaxed)
        let last = second
        second = Second()
        let meanMs: Double? = last.frames == 0 ? nil : (last.totalLateness / Double(last.frames) * 10).rounded() / 10
        let maxMs = (last.lateness * 10).rounded() / 10
        let tipPercent: Int? = last.frames == 0 ? nil : 100 * last.seen / last.frames
        let cue = (feedback as? LiveFeedbackEngine)?.instructionText
        DebugTrace.log("guidance.second", [
            "target": target, "camFrames": counted - cameraFrames, "frames": last.frames,
            "meanMs": meanMs, "maxMs": maxMs, "tipPct": tipPercent,
            "good": last.good, "degraded": last.degraded, "lost": last.lost,
            "source": source, "cue": cue, "gap": gap, "holding": holding != nil,
            "vetoed": last.vetoed, "unlogged": last.unlogged,
        ])
        cameraFrames = counted
    }
    #endif
}

// MARK: - Fields for the camera screen's lines

extension CameraLaunchModel {
    /// What was going on when the user did something, like Stop.
    var traceActivity: String {
        if scanning { return "scanning" }
        if listening { return plan == nil ? "listening" : "listeningForNext" }
        if guiding, let plan { return "guiding step \(planIndex + 1) of \(plan.steps.count)" }
        if guiding { return "guiding" }
        if busy { return plan == nil ? "busy" : "busy in plan" }
        return plan == nil ? "idle" : "plan"
    }

    /// How the guidance just finished ended. A cancel's cause is the line before it.
    var traceGuidanceEnd: String {
        if Task.isCancelled { return "cancelled" }
        if pipeline.trackingError != nil { return "cannotTrack" }
        return pipeline.guidanceArrived ? "arrived" : "endedBefore"
    }

    /// Whether the panel can guide a cook time, or which keys it's missing.
    var traceCookTimes: String? {
        map.map { CookTimePlan.canGuideACookTime(on: $0) ? "ready"
            : "missing " + CookTimePlan.missingKeys(in: $0).joined(separator: ", ") }
    }
}

extension CameraLaunchModel.ScanAttempt {
    func traceFields(index: Int, ms: Int) -> [String: any TraceValue] {
        ["index": index, "ms": ms, "buttons": buttons, "keypad": reference?.detection.map.hasNumberKeys ?? false,
         "guidable": guidable, "missing": missing.joined(separator: ", "), "problem": problem?.spoken,
         "warmingUp": warmingUp]
    }
}

extension [SurfaceMap.Button] {
    var traceLabels: String { map { $0.label ?? "unlabeled" }.joined(separator: ", ") }
}
