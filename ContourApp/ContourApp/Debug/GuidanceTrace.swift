import ContourCore
import ContourFeedback
import ContourMocks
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
    private let button: SurfaceMap.Button
    private let feedback: any FeedbackEngine
    private let started = ContinuousClock.now
    private var ticker: Task<Void, Never>?
    private var second = Second()
    private var frames = 0
    private var cameraFrames = DebugTrace.cameraFrames.load(ordering: .relaxed)
    private var quality: TrackingQuality?
    private var source: String?
    private var gap: String?
    private var lastFrame: ContinuousClock.Instant?
    private var holding: ContinuousClock.Instant?
    /// The last frame that saw the finger on the target, which is what
    /// GuidanceArrivalHold's dropout limit counts from.
    private var lastOnTarget: ContinuousClock.Instant?
    private var arrived = false
    private var loss: ContinuousClock.Instant?
    private var decision = GuidanceLossEpisode.Decision.resume
    private var vetoing = false
    private var vetoed = false
    private var drifting: PanelVisibilityAlert.Direction?
    private var saying: String?

    /// Counts for one summary line.
    private struct Second {
        var frames = 0, seen = 0, good = 0, degraded = 0, lost = 0, vetoed = 0
        var totalLateness = 0.0, lateness = 0.0
        /// The longest wait between two frames reaching guidance.
        var gap = Duration.zero
        /// Why frames weren't good, and how many each.
        var reasons: [String: Int] = [:]
        /// The nearest the finger came to the target, where 1 is its oval's edge.
        var zone: Double?
        var changes = 0, unlogged = 0
    }

    /// The most changes logged in a second. A finger at the edge of view can flip
    /// some of these every frame, and past this they're only counted.
    private static let changesPerSecond = 10
    #endif

    init(target: SurfaceMap.Button, method: String, feedback: any FeedbackEngine) {
        #if DEBUG
        self.target = target.label ?? "unlabeled"
        button = target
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
    /// `sample` is tracking's own record of this same frame, when it's still the
    /// newest.
    func frame(_ frame: TrackingFrame, sample: LiveTrackingSample?, state: GuidanceState,
               decision next: GuidanceLossEpisode.Decision, status: HybridTrackingDiagnostics?,
               at now: ContinuousClock.Instant) {
        #if DEBUG
        frames += 1
        second.frames += 1
        if let lastFrame { second.gap = max(second.gap, lastFrame.duration(to: now)) }
        lastFrame = now
        if frame.fingertip != nil { second.seen += 1 }
        switch frame.trackingQuality {
        case .good: second.good += 1
        case .degraded: second.degraded += 1
        case .lost: second.lost += 1
        }
        let reason = Self.reason(for: sample)
        if let reason { second.reasons[reason, default: 0] += 1 }
        let zone = frame.fingertip.map { Self.zone(of: $0, on: button) }
        if let zone { second.zone = min(second.zone ?? zone, zone) }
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
                                     "reason": reason,
                                     "reposition": sample?.hybridDiagnostics?.repositionReason?.rawValue,
                                     "source": status?.source.rawValue, "mode": status?.mode.rawValue,
                                     "message": status?.message])
            quality = frame.trackingQuality
        }

        let onTarget = state.vector == .onTarget
        let unseen = lastOnTarget.map { $0.duration(to: now) }
        if onTarget, let began = holding, let unseen, unseen >= GuidanceArrivalHold.maximumDropout {
            // The policy started the hold over, but its output stayed on target:
            // no frame saw the finger on the key for too long, then one did.
            holding = now
            arrived = false
            change("guide.hold.reset", ["why": "dropout", "ms": DebugTrace.ms(began.duration(to: now)),
                                        "unseenMs": DebugTrace.ms(unseen)])
        } else if onTarget, holding == nil {
            holding = now
            change("guide.hold.start")
        } else if !onTarget, let began = holding {
            holding = nil
            arrived = false
            change("guide.hold.reset", ["ms": DebugTrace.ms(began.duration(to: now)),
                                        "quality": frame.trackingQuality.rawValue, "tip": frame.fingertip != nil,
                                        "vetoed": vetoed, "x": frame.fingertip.map { Self.rounded($0.x) },
                                        "y": frame.fingertip.map { Self.rounded($0.y) },
                                        "zone": zone.map(Self.rounded), "unseenMs": unseen.map { DebugTrace.ms($0) }])
        }
        if !onTarget {
            lastOnTarget = nil
        } else if frame.fingertip != nil {
            lastOnTarget = now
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

    /// The panel drifting toward the edge of the view, with the way to aim the
    /// phone, or `nil` once it isn't. Feedback shows and says the warning.
    func drift(_ direction: PanelVisibilityAlert.Direction?) {
        #if DEBUG
        guard direction != drifting else { return }
        let event = direction == nil ? "exit" : drifting == nil ? "enter" : "turn"
        drifting = direction
        change("guide.drift", ["event": event, "direction": direction?.rawValue])
        #endif
    }

    /// The panel warning the voice is saying, drifting or out of view, logged
    /// once as it starts.
    func warningSaid(_ warning: String?) {
        #if DEBUG
        guard warning != saying else { return }
        saying = warning
        if let warning { change("guide.warningSaid", ["text": warning]) }
        #endif
    }

    /// The panel out of view, with the way to aim the phone, or `nil` once it's
    /// back in view. It's said with the loss announcement, or at once if that
    /// has already been.
    func lossDirection(_ direction: PanelVisibilityAlert.Direction?) {
        #if DEBUG
        change("guide.lossDirection", ["direction": direction?.rawValue])
        #endif
    }

    /// Arrival at `target` was vetoed because another key is nearer the finger.
    func veto(_ target: SurfaceMap.Button, fingertip: PanelPoint, buttons: [SurfaceMap.Button]) {
        #if DEBUG
        vetoing = true
        guard !vetoed else { return }
        let nearer = Self.vetoingKey(for: fingertip, target: target, among: buttons)
        let mine = Self.nearness(of: fingertip, to: target.bounds)
        let theirs = nearer.map { Self.nearness(of: fingertip, to: $0.bounds) }
        change("guide.veto", ["target": target.label, "nearer": nearer?.label,
                              "x": Self.rounded(fingertip.x), "y": Self.rounded(fingertip.y),
                              "targetEdge": Self.rounded(mine.edge), "nearerEdge": theirs.map { Self.rounded($0.edge) },
                              "targetCentre": Self.rounded(mine.centre),
                              "nearerCentre": theirs.map { Self.rounded($0.centre) }])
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
    /// The key that vetoed arrival at `target`, by GuidanceArrivalNeighbours'
    /// rule: nearest by distance to its edge, then to its centre. A box on the
    /// same spot as the target, like its printed label, never vetoes.
    static func vetoingKey(for fingertip: PanelPoint, target: SurfaceMap.Button,
                           among buttons: [SurfaceMap.Button]) -> SurfaceMap.Button? {
        let mine = nearness(of: fingertip, to: target.bounds)
        return buttons
            .filter { other in
                other.id != target.id && !other.bounds.contains(target.bounds.center)
                    && !target.bounds.contains(other.bounds.center)
            }
            .map { (button: $0, nearness: nearness(of: fingertip, to: $0.bounds)) }
            .filter { isNearer($0.nearness, than: mine) }
            .min { isNearer($0.nearness, than: $1.nearness) }?.button
    }

    /// How far `fingertip` is from `button`'s centre, as a share of the way to the
    /// edge of its arrival oval: under 1 is inside it.
    static func zone(of fingertip: PanelPoint, on button: SurfaceMap.Button) -> Double {
        let zone = MockGuidance.arrivalZone(for: button)
        let offset = fingertip.vector(to: button.bounds.center)
        return ((offset.dx / zone.x) * (offset.dx / zone.x) + (offset.dy / zone.y) * (offset.dy / zone.y)).squareRoot()
    }

    /// Why tracking rated a frame below good: the quality check's reason, or how
    /// the panel tracker lost the panel before that check ran. `nil` for a good
    /// frame, or when there's no sample of it.
    static func reason(for sample: LiveTrackingSample?) -> String? {
        if let reason = sample?.assessment?.reason { return reason == .tracking ? nil : reason.rawValue }
        if case .lost(let loss)? = sample?.panelStatus { return "panel." + loss.rawValue }
        return nil
    }

    /// Distance from `point` to `rect`'s edge (zero inside), then to its centre,
    /// as GuidanceArrivalNeighbours measures them.
    private static func nearness(of point: PanelPoint, to rect: PanelRect) -> (edge: Double, centre: Double) {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return (edge: (dx * dx + dy * dy).squareRoot(), centre: point.distance(to: rect.center))
    }

    private static func isNearer(_ a: (edge: Double, centre: Double), than b: (edge: Double, centre: Double)) -> Bool {
        a.edge < b.edge || (a.edge == b.edge && a.centre < b.centre)
    }

    /// To 3 places, which is under a millimetre on a microwave's panel.
    private static func rounded(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }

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
        // Most first, like "noFingertip 12, stale 3".
        let reasons: String? = last.reasons.isEmpty ? nil : last.reasons
            .sorted { ($1.value, $0.key) < ($0.value, $1.key) }
            .map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        DebugTrace.log("guidance.second", [
            "target": target, "camFrames": counted - cameraFrames, "frames": last.frames,
            "meanMs": meanMs, "maxMs": maxMs, "maxGapMs": DebugTrace.ms(last.gap), "tipPct": tipPercent,
            "good": last.good, "degraded": last.degraded, "lost": last.lost,
            "reasons": reasons, "minZone": last.zone.map(Self.rounded),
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
        if isPaused { return "paused" }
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

    /// How the panel types a cook time and why, then whether it can guide one or
    /// which keys it's missing: "numbers first (Sound): ready".
    var traceCookTimes: String? {
        let numbersFirst = self.numbersFirst()
        return map.map { map in
            let entry = CookTimePlan.entry(on: map, numbersFirst: numbersFirst).name
            return CookTimePlan.canGuideACookTime(on: map, numbersFirst: numbersFirst) ? "\(entry): ready"
                : "\(entry): missing " + CookTimePlan.missingKeys(in: map, numbersFirst: numbersFirst).joined(separator: ", ")
        }
    }
}

extension CameraLaunchModel.ScanAttempt {
    func traceFields(index: Int, ms: Int) -> [String: any TraceValue] {
        #if DEBUG
        // How this photo's files in Documents/Scans start.
        let photo = reference.map { ScanArchive.stamp(for: $0.photo.timestamp) }
        #else
        let photo: String? = nil
        #endif
        return ["index": index, "ms": ms, "buttons": buttons, "keypad": reference?.detection.map.hasNumberKeys ?? false,
                "guidable": guidable, "missing": missing.joined(separator: ", "), "problem": problem?.spoken,
                "warmingUp": warmingUp, "labels": reference?.detection.map.buttons.traceLabels, "photo": photo]
    }
}

extension [SurfaceMap.Button] {
    var traceLabels: String { map { $0.label ?? "unlabeled" }.joined(separator: ", ") }
}
