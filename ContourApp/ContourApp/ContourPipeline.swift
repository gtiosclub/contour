//
//  ContourPipeline.swift
//  ContourApp — Experience / Mocks & Integration
//
//  ┌──────────────────────────────────────────────────────────────────────────┐
//  │  THE WIRING. This file is where the team packages are assembled, and it  │
//  │  is the only file in the repo that imports more than one of them.        │
//  │                                                                          │
//  │  Teams: you do not need to edit this to work. Build against the          │
//  │  protocols in your own package and flip your line below when you are     │
//  │  ready to be switched on.                                                │
//  └──────────────────────────────────────────────────────────────────────────┘
//
//  The dependency rule, restated: SurfaceUnderstanding, Tracking,
//  ContourFeedback and ContourUI each depend on ContourCore and nothing else.
//  None of them can see each other — not even ContourFeedback and ContourUI,
//  which Experience owns both of. This file can see all of them. That
//  asymmetry is the entire architecture.
//

import AVFoundation
import Combine
import UIKit
import ContourCore
import ContourFeedback
import ContourMocks
import ContourUI
import Observation
import SurfaceUnderstanding
import SwiftUI
import Synchronization
import Tracking

/// Holds one implementation of each protocol and runs a guidance session.
@MainActor
@Observable
final class ContourPipeline {

    let surfaceUnderstanding: any ContourCore.SurfaceUnderstanding
    private(set) var tracking: any TrackingSource
    let sessionFactory: GuidanceSessionFactory
    private let sessionCamera: (any CameraFrameSource)?
    @ObservationIgnored private let guidanceNow: @MainActor () -> ContinuousClock.Instant
    private(set) var trackingSettings: GuidanceTrackingSettings
    var trackingMethod: PanelTrackingMethod { trackingSettings.method }
    var featureOptions: FeatureTrackingOptions { trackingSettings.options }
    private var sessionReady = true
    private var retiringGuidance = false
    var trackingReady: Bool { sessionReady && !retiringGuidance }
    let feedback: any FeedbackEngine

    /// The reference whose map and live tracking belong to the current session.
    private(set) var panelReference: PanelReference?
    private(set) var trackingError: String?
    private(set) var hybridStatus: HybridTrackingDiagnostics?
    let guidanceStatus = GuidanceStatusDisplay()
    private(set) var guidanceArrived = false
    /// What's missing while guidance has no direction to give, for the status line.
    private(set) var guidanceGap: String?
    private(set) var guidancePreviewID: UInt64?
    @ObservationIgnored private(set) var guidanceTargetFrame: GuidanceTargetFrame?
    @ObservationIgnored private var guidanceSamples: GuidanceCameraSamples?
    @ObservationIgnored private var lifecycleObservers: Set<AnyCancellable> = []
    private var generation: UInt64 = 0
    private var guidanceTask: Task<Void, Never>?
    private var guidanceGeneration: UInt64?

    var canGuide: Bool {
        guard let reference = panelReference else { return false }
        return trackingReady && (!liveComponents.contains(.tracking) || reference.detection.quad != .fullFrame)
    }

    /// Which of the three are real implementations rather than mocks. Rendered
    /// on the placeholder screen so the state of the project is visible at a
    /// glance on day one.
    let liveComponents: Set<Component>

    enum Component: String, CaseIterable, Sendable {
        case surfaceUnderstanding = "Surface Understanding"
        case tracking = "Tracking"
        case feedback = "Feedback"

        var team: String {
            switch self {
            case .surfaceUnderstanding: "Surface Understanding"
            case .tracking: "Tracking / Spatial"
            case .feedback: "Experience"
            }
        }
    }

    init(
        surfaceUnderstanding: any ContourCore.SurfaceUnderstanding,
        tracking: any TrackingSource,
        feedback: any FeedbackEngine,
        liveComponents: Set<Component>,
        sessionFactory: @escaping GuidanceSessionFactory = GuidanceSessionFactories.vision,
        sessionCamera: (any CameraFrameSource)? = nil,
        trackingMethod: PanelTrackingMethod = .vision,
        featureOptions: FeatureTrackingOptions = FeatureTrackingOptions(),
        guidanceNow: @escaping @MainActor () -> ContinuousClock.Instant = { .now }
    ) {
        self.guidanceNow = guidanceNow
        self.sessionFactory = sessionFactory
        self.sessionCamera = sessionCamera
        self.trackingSettings = GuidanceTrackingSettings(method: trackingMethod, options: featureOptions)
        self.surfaceUnderstanding = surfaceUnderstanding
        self.tracking = tracking
        self.feedback = feedback
        self.liveComponents = liveComponents
        // Remy's panel warnings, in the voice the rest of the app speaks in.
        // Voice Speed reaches them with the clips' speed, through setChannels.
        (feedback as? LiveFeedbackEngine)?.voice.speechVoice = { BestVoice.voice }
        observeInterruptions()
    }

    // MARK: Configurations

    /// Everything mocked. This is what the app runs on until Week 4.
    static func mock() -> ContourPipeline {
        ContourPipeline(
            surfaceUnderstanding: MockSurfaceUnderstanding(),
            tracking: MockTrackingSource(),
            feedback: PrintingFeedbackEngine(),
            liveComponents: []
        )
    }

    /// Real Surface Understanding (panel, buttons and labels) and real feedback
    /// (haptics), mock tracking. Use this to run everything that is live today
    /// before tracking is.
    ///
    /// Unlike `mock()`, this can throw from `detectPanel(in:)`: a photo with no
    /// panel in it fails here, as it should.
    static func realPanel() -> ContourPipeline {
        ContourPipeline(
            surfaceUnderstanding: LiveSurfaceUnderstanding(),
            tracking: MockTrackingSource(),
            feedback: LiveFeedbackEngine(),
            liveComponents: [.surfaceUnderstanding, .feedback]
        )
    }

    /// Everything real, on `camera`: Surface Understanding reads the panel,
    /// Tracking follows it and the fingertip, and guidance vibrates.
    static func live(camera: CameraService) -> ContourPipeline {
        let method: PanelTrackingMethod = camera.usesWorldTracking ? .magsacHybrid : .features
        let options = FeatureTrackingOptions()
        // The live factory supports every method; use it for the initial session
        // as well as later settings changes and independent diagnostics.
        let samples = GuidanceCameraSamples()
        let pipeline = ContourPipeline(
            surfaceUnderstanding: LiveSurfaceUnderstanding(),
            tracking: GuidanceSessionFactories.productionSource(camera: camera, method: method,
                options: options, onSample: { samples.set($0) }),
            feedback: LiveFeedbackEngine(), liveComponents: Set(Component.allCases), sessionFactory: GuidanceSessionFactories.production,
            sessionCamera: camera, trackingMethod: method, featureOptions: options
        )
        pipeline.guidanceSamples = samples
        return pipeline
    }

    /// Independent UI work supplies scripted sessions; assembly supplies the
    /// real factory. Construction errors remain explicit to the caller.
    static func live(camera: any CameraFrameSource, sessionFactory: @escaping GuidanceSessionFactory,
                     method: PanelTrackingMethod = .magsacHybrid,
                     options: FeatureTrackingOptions = FeatureTrackingOptions(),
                     guidanceNow: @escaping @MainActor () -> ContinuousClock.Instant = { .now }) throws -> ContourPipeline {
        let samples = GuidanceCameraSamples()
        let pipeline = ContourPipeline(surfaceUnderstanding: LiveSurfaceUnderstanding(),
            tracking: try sessionFactory(camera, method, options, { samples.set($0) }),
            feedback: LiveFeedbackEngine(), liveComponents: Set(Component.allCases), sessionFactory: sessionFactory,
            sessionCamera: camera, trackingMethod: method, featureOptions: options, guidanceNow: guidanceNow)
        pipeline.guidanceSamples = samples
        return pipeline
    }

    // MARK: Session

    /// Detect the panel in `photo`.
    func detectPanel(in photo: PanelPhoto) async throws -> SurfaceMap {
        guidanceArrived = false
        generation &+= 1
        let scan = generation
        panelReference = nil
        trackingError = nil
        hybridStatus = nil
        guidanceStatus.reset()
        sessionReady = false
        retiringGuidance = false
        await cancelGuidance()
        guard generation == scan, !Task.isCancelled else { throw CancellationError() }
        let detection = try await surfaceUnderstanding.detectPanel(from: photo)
        guard generation == scan, !Task.isCancelled else { throw CancellationError() }
        let reference = try PanelReference(photo: photo, detection: detection)
        let activation = beginSessionReplacement(with: reference)
        await withTaskCancellationHandler {
            await activation.value
        } onCancel: {
            activation.cancel()
        }
        guard panelReference?.photo.id == reference.photo.id, !Task.isCancelled else {
            throw CancellationError()
        }
        return detection.map
    }

    /// Shared handoff for manual setup and replacement. Previous guidance ends
    /// before a different reference or target can be used.
    func replaceReference(with reference: PanelReference) async {
        let activation = beginSessionReplacement(with: reference)
        await withTaskCancellationHandler {
            await activation.value
        } onCancel: {
            activation.cancel()
        }
    }

    /// Called by settings controls (including Diagnostics). The requested
    /// configuration becomes authoritative synchronously, before any async
    /// factory or registration work can finish out of order. Await the returned
    /// task to observe completion; the UI may simply let it run.
    @discardableResult
    func requestTrackingSettings(method: PanelTrackingMethod,
                                 options: FeatureTrackingOptions) -> Task<Void, Never> {
        trackingSettings = GuidanceTrackingSettings(method: method, options: options)
        return beginSessionReplacement(with: panelReference)
    }

    private func beginSessionReplacement(with reference: PanelReference?) -> Task<Void, Never> {
        // Only factory replacement owns a distinct old source. Injected sources
        // without a factory camera are handed the new reference in place.
        let retiring = sessionCamera == nil ? nil : tracking as? any GuidanceTrackingSession
        guidanceArrived = false
        (feedback as? LiveFeedbackEngine)?.stop()
        generation &+= 1
        let replacement = generation
        panelReference = reference
        trackingError = nil
        hybridStatus = nil
        guidanceStatus.reset()
        sessionReady = false
        retiringGuidance = false
        // An old stream may still be unwinding; it holds its own source. New
        // guidance must never subscribe to it while replacement is pending.
        if sessionCamera != nil { tracking = InactiveTrackingSource() }
        return Task { await activateSession(request: replacement, reference: reference, retiring: retiring) }
    }

    private func activateSession(request: UInt64, reference: PanelReference?,
                                 retiring: (any GuidanceTrackingSession)?) async {
        guard generation == request, !Task.isCancelled else {
            await retiring?.stop()
            return
        }
        await cancelGuidance()
        await retiring?.stop()
        guard generation == request, !Task.isCancelled else { return }
        do {
            if let sessionCamera {
                // A new factory call owns a new tracker. Diagnostics makes its
                // own call with these settings and never shares this session.
                let samples = GuidanceCameraSamples()
                let candidate = try sessionFactory(sessionCamera, trackingMethod, featureOptions, { samples.set($0) })
                if let reference { await candidate.use(reference) }
                guard generation == request, !Task.isCancelled else {
                    await candidate.stop()
                    return
                }
                tracking = candidate
                guidanceSamples = samples
            } else if let reference, let live = tracking as? any GuidanceTrackingSession {
                await live.use(reference)
                guard generation == request, !Task.isCancelled else { return }
            }
            sessionReady = true
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            // Keep the requested mode visible. An unsupported mode or failed
            // factory cannot quietly continue using the old tracker.
            trackingError = error.localizedDescription
            DebugTrace.log("tracking.error", ["error": trackingError])
            guidanceStatus.reset(to: GuidanceStatusSnapshot(diagnostics: nil, error: trackingError))
        }
    }

    /// Stop guidance without discarding the reference, so it can be retried.
    func stopGuidance() async {
        guidanceArrived = false
        generation &+= 1
        let request = generation
        let retiring = tracking as? any GuidanceTrackingSession
        retiringGuidance = true
        hybridStatus = nil
        trackingError = nil
        guidanceStatus.reset(to: .stopped)
        await cancelGuidance()
        if generation == request || sessionCamera != nil { await retiring?.stop() }
        if generation == request { retiringGuidance = false }
    }

    private func cancelGuidance() async {
        clearGuidancePreview()
        let request = generation
        let old = guidanceTask
        // Also clear completed arrival effects when there is no running task.
        if let live = feedback as? LiveFeedbackEngine { live.stop() }
        let oldGeneration = guidanceGeneration
        old?.cancel()
        await old?.value
        guard generation == request else { return }
        if guidanceGeneration == oldGeneration {
            guidanceTask = nil
            guidanceGeneration = nil
        }
    }

    /// The same rules as the camera screen, in `AppLifecycle`: the background, or
    /// audio taken by a call or Siri, ends guidance. Control Center, the end of an
    /// interruption and a route change don't.
    private func observeInterruptions() {
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.interruptGuidance() } }
            .store(in: &lifecycleObservers)
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in
                guard AppLifecycle.audioWasTaken(notification.userInfo) else { return }
                MainActor.assumeIsolated { self?.interruptGuidance() }
            }
            .store(in: &lifecycleObservers)
    }

    /// Invalidate synchronously so an in-flight frame cannot finish an old hold.
    func interruptGuidance() {
        DebugTrace.log("guidance.interrupt")
        guidanceArrived = false
        generation &+= 1
        let request = generation
        let retiring = tracking as? any GuidanceTrackingSession
        retiringGuidance = true
        guidanceTask?.cancel()
        clearGuidancePreview()
        (feedback as? LiveFeedbackEngine)?.stop()
        guidanceStatus.reset(to: .stopped)
        Task {
            guard generation == request else { return }
            await cancelGuidance()
            if generation == request || sessionCamera != nil { await retiring?.stop() }
            if generation == request { retiringGuidance = false }
        }
    }

    /// Guide the user's finger to `target` until the stream ends or the task is
    /// cancelled.
    ///
    /// The whole pipeline in five lines: frames in from Tracking, composed into
    /// guidance, out to Experience. The composition step is
    /// `MockGuidance` — placeholder wiring that gets replaced once the real
    /// guidance policy has an owner. See MockGuidance.swift.
    ///
    /// An outcome is presented once, not on every frame it stays true. Losing
    /// the panel for under 0.3 s changes nothing; longer quiets feedback and is
    /// announced at 0.4 s, then guidance resumes after 150 ms of usable frames.
    /// A panel out of view counts as lost, and its announcement says which way
    /// to aim the phone. Arriving ends the session, and so does a panel the
    /// tracker can't follow at all, which leaves `trackingError` set.
    /// Any ending but arrival stops the vibration.
    func guide(to target: SurfaceMap.Button) async {
        guidanceArrived = false
        guidanceGap = nil
        guard trackingReady else {
            DebugTrace.log("guidance.skip", ["target": target.label, "why": sessionReady ? "retiring" : "trackingNotReady"])
            return
        }
        generation &+= 1
        let session = generation
        await cancelGuidance()
        guard generation == session, !Task.isCancelled else { return }
        if let reference = panelReference {
            guard canGuide, reference.detection.map.buttons.contains(where: { $0.id == target.id }) else {
                DebugTrace.log("guidance.skip", ["target": target.label, "why": canGuide ? "notOnPanel" : "cannotGuide"])
                return
            }
        } else if liveComponents.contains(.tracking) {
            DebugTrace.log("guidance.skip", ["target": target.label, "why": "noPanel"])
            return
        }
        hybridStatus = nil
        trackingError = nil
        guidanceStatus.reset()
        let source = tracking
        guidanceSamples?.set(nil)
        guidancePreviewID = session
        let task = Task { await self.runGuidance(to: target, session: session, source: source) }
        guidanceTask = task
        guidanceGeneration = session
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if guidanceGeneration == session {
            guidanceTask = nil
            guidanceGeneration = nil
        }
    }

    nonisolated static let panelLost = "Panel lost."

    /// PanelVisibilityPolicy's warnings. Directions are the upright camera's.
    nonisolated static func panelNearEdge(_ direction: PanelVisibilityAlert.Direction) -> String {
        "Panel near the edge. Aim your phone a little \(direction.rawValue)."
    }

    nonisolated static func panelOutOfView(_ direction: PanelVisibilityAlert.Direction) -> String {
        "Panel out of view. Aim your phone \(direction.rawValue)."
    }

    /// A lost frame has no panel to measure against. A tracked frame with no point
    /// means the panel is fine and it's the finger that wasn't seen.
    nonisolated static func gap(in frame: TrackingFrame) -> String? {
        if frame.trackingQuality == .lost { return panelLost }
        return frame.fingertip == nil ? fingertipLost : nil
    }

    nonisolated private static let fingertipLost = "No fingertip seen."

    private func clearGuidancePreview() {
        guidancePreviewID = nil
        guidanceTargetFrame = nil
        guidanceSamples?.set(nil)
    }

    private func runGuidance(to target: SurfaceMap.Button, session: UInt64,
                             source: any TrackingSource) async {
        defer {
            if guidancePreviewID == session { clearGuidancePreview() }
        }
        var announced: OutcomeSignal?
        var loss = GuidanceLossEpisode()
        var arrivalHold = GuidanceArrivalHold()
        var fingertipPresence = GuidanceFingertipPresence()
        var arrived = false
        var cannotTrack = false
        let trace = GuidanceTrace(target: target, method: "\(trackingMethod)", feedback: feedback)
        var visibility = PanelVisibilityPolicy()
        var visibilityAlert: PanelVisibilityAlert?
        var lastVisibilityFrame: Date?
        // Said in place of "Guidance paused." It keeps the first direction seen
        // until the panel is back in view.
        var panelLossWarning: String?
        // Off by default until it's been tried on the Demo Day microwave.
        // Developer tools can turn it on.
        #if DEBUG
        let straighter = UserDefaults.standard.object(forKey: Self.straighterRouteKey) as? Bool ?? false
        #else
        let straighter = false
        #endif
        let aspect = straighter ? Self.panelAspect(of: panelReference) : 1
        DebugTrace.log("guide.aspect", ["aspect": String(format: "%.2f", aspect), "straighter": String(straighter)])
        for await frame in source.frames() {
            if Task.isCancelled || generation != session { break }
            let sample = guidanceSamples?.get()
            if let live = source as? any GuidanceTrackingSession {
                let failure = await live.registrationError()
                let status = await live.hybridStatus()
                guard generation == session, !Task.isCancelled else { break }
                hybridStatus = status
                switch failure {
                case .invalidReferenceQuad:
                    trackingError = "Tracking could not initialize: the panel corners are invalid. Prepare a new reference."
                case .unreadableReferencePhoto:
                    trackingError = "Tracking could not read the reference photo. Capture a new reference."
                case .registrationFailed:
                    trackingError = "Vision could not track the marked panel in the reference photo. Capture again and mark its actual boundary."
                default:
                    trackingError = nil
                }
            }
            guidanceStatus.receive(GuidanceStatusSnapshot(diagnostics: hybridStatus, error: trackingError))
            if trackingError != nil {
                // The tracker can't follow this panel at all, so every frame from
                // now on is lost and waiting can't help.
                cannotTrack = true
                break
            }
            // Where the panel sits in the camera's view, once per tracking sample:
            // drifting toward an edge, or out of view and which way to aim.
            let fresh = sample.flatMap { $0.frame.timestamp >= frame.timestamp ? $0 : nil }
            if let fresh {
                if fresh.frame.timestamp != lastVisibilityFrame {
                    lastVisibilityFrame = fresh.frame.timestamp
                    visibilityAlert = visibility.update(fresh.visibilityQuad, at: fresh.frame.timestamp)
                    if case let .outOfView(direction) = visibilityAlert {
                        if panelLossWarning == nil {
                            panelLossWarning = Self.panelOutOfView(direction)
                            trace.lossDirection(direction)
                        }
                    } else if fresh.visibilityQuad != nil, panelLossWarning != nil {
                        panelLossWarning = nil
                        trace.lossDirection(nil)
                    }
                }
            } else {
                visibilityAlert = visibility.update(nil, at: frame.timestamp)
            }
            let drift: PanelVisibilityAlert.Direction? = if case let .drifting(direction) = visibilityAlert {
                direction
            } else {
                nil
            }
            trace.drift(drift)
            // MockGuidance's immediate arrival is only a geometric candidate.
            // This policy is the sole authority that can confirm the dwell. A panel
            // out of view is lost even if the tracker kept a frame, so it's ridden
            // out, goes quiet and is announced like any other loss.
            let now = guidanceNow()
            let candidate = panelLossWarning == nil
                ? arrivalCandidate(for: frame, target: target, panelAspect: aspect, trace: trace)
                : (.outcome(.lostTracking, at: frame.timestamp), false)
            let (input, inEdgeBand) = candidate
            let presence: GuidanceFingertipPresence.State
            if input.outcome == nil || input.outcome == .arrived {
                presence = fingertipPresence.update(detected: frame.fingertip != nil, at: now)
            } else {
                fingertipPresence = GuidanceFingertipPresence()
                presence = .present
            }
            let state = arrivalHold.update(input, at: now, pausesDwell: inEdgeBand || presence == .grace)
            let decision = loss.update(isUsable: state.outcome != .lostTracking, at: now)
            trace.frame(frame, sample: sample?.frame.timestamp == frame.timestamp ? sample : nil, state: state,
                        decision: decision, status: hybridStatus, at: now)
            switch decision {
            case .ridingOut:
                // A hand passing over the panel loses it for a few frames. Treat
                // them as frames that never came, as when the phone is busy:
                // what's playing and the status line stay as they were. The hold
                // above has still started over, as for any lost frame.
                continue
            case .quiet:
                // Tones and haptics stop; a voice cue already playing finishes and
                // the status line stays. The preview may keep the last outline on
                // its original image for its freshness window.
                arrivalHold.reset()
                if let liveFeedback = feedback as? LiveFeedbackEngine {
                    liveFeedback.quietForTrackingGap()
                } else {
                    await feedback.present(GuidanceState(timestamp: frame.timestamp, vector: nil))
                }
                continue
            case .holdingLoss:
                // Still lost, or not yet steadily back. Recovery frames don't
                // count toward the dwell.
                arrivalHold.reset()
                // The panel left the view after "Guidance paused." was said, so
                // say which way to aim. The engine says each warning once.
                if announced == .lostTracking, let panelLossWarning, let live = feedback as? LiveFeedbackEngine {
                    await live.present(.outcome(.lostTracking, at: frame.timestamp), panelDriftWarning: nil,
                                       panelLossWarning: panelLossWarning)
                    trace.warningSaid(live.voice.panelWarning)
                }
                continue
            case .announceLoss:
                guidanceGap = Self.panelLost
                trace.gap(Self.panelLost)
            case .resume:
                if presence == .grace { continue }
                if presence == .missing {
                    arrivalHold.reset()
                    guidanceTargetFrame = nil
                    if guidanceGap != Self.fingertipLost {
                        guidanceGap = Self.fingertipLost
                        trace.gap(Self.fingertipLost)
                        if let liveFeedback = feedback as? LiveFeedbackEngine {
                            liveFeedback.quietForTrackingGap(showPaused: true)
                        } else {
                            await feedback.present(GuidanceState(timestamp: frame.timestamp, vector: nil))
                        }
                    }
                    continue
                }
                let gap = Self.gap(in: frame)
                if gap != guidanceGap {
                    guidanceGap = gap
                    trace.gap(gap)
                }
            }
            if frame.trackingQuality != .lost, panelLossWarning == nil, let fresh {
                guidanceTargetFrame = GuidanceTargetFrame(sample: fresh, target: target, sessionID: session)
            } else {
                guidanceTargetFrame = nil
            }

            if let outcome = state.outcome, outcome == announced { continue }
            announced = state.outcome
            if let live = feedback as? LiveFeedbackEngine {
                await live.present(state, panelDriftWarning: drift.map(Self.panelNearEdge),
                                   panelLossWarning: state.outcome == .lostTracking ? panelLossWarning : nil)
                trace.warningSaid(live.voice.panelWarning)
            } else {
                await feedback.present(state)
            }
            if state.outcome == .arrived {
                guard generation == session, !Task.isCancelled else { break }
                arrived = true
                guidanceArrived = true
                break
            }
        }
        trace.end(arrived: arrived, cannotTrack: cannotTrack, error: trackingError, cancelled: Task.isCancelled,
                  superseded: generation != session)
        // A registration failure keeps its reason, so the caller can tell why
        // guidance ended, until the next guidance, Stop or a new panel clears it.
        if generation == session, !cannotTrack {
            hybridStatus = nil
            trackingError = nil
            guidanceStatus.reset(to: .stopped)
        }
        if !arrived {
            // Stopping, or the camera going away, must not leave the vibration
            // running.
            await feedback.present(GuidanceState(timestamp: Date(), vector: nil))
        }
    }

    /// MockGuidance's arrival candidate, unless another button on the panel is
    /// nearer the fingertip than `target`. Its zone is measured from the target
    /// alone and can reach a neighbouring key, so a finger resting on 8 would
    /// otherwise arrive at 0. A vetoed frame keeps guiding toward the target.
    private func arrivalCandidate(for frame: TrackingFrame, target: SurfaceMap.Button,
                                  panelAspect: Double, trace: GuidanceTrace) -> (GuidanceState, Bool) {
        let candidate = MockGuidance.state(for: frame, target: target, panelAspect: panelAspect)
        guard candidate.outcome == nil || candidate.outcome == .arrived,
              let fingertip = frame.fingertip,
              MockGuidance.isInArrivalZone(fingertip, of: target, scale: MockGuidance.ArrivalTuning.exitScale)
        else { return (candidate, false) }
        if let buttons = panelReference?.detection.map.buttons,
           !GuidanceArrivalNeighbours.targetIsNearest(fingertip, target: target, among: buttons) {
            if candidate.outcome == .arrived {
                trace.veto(target, fingertip: fingertip, buttons: buttons)
                let direction = MockGuidance.state(fingertip: fingertip, target: target.bounds.center,
                                                   timestamp: frame.timestamp, arrivalRadius: 0, panelAspect: panelAspect)
                return (direction, false)
            }
            return (candidate, false)
        }
        return (candidate, candidate.outcome != .arrived)
    }

    nonisolated static let straighterRouteKey = "straighterRoute"

    /// The scanned panel's height over its width, measured on the reference
    /// photo's quad in upright pixels. Panel space stretches both axes to 0...1,
    /// and the Demo Day keypad strip is over 3 times taller than wide, so
    /// guidance needs this to pick "left" or "down" by the hand's real path.
    /// 1 when there's no panel or the quad is degenerate.
    nonisolated static func panelAspect(of reference: PanelReference?) -> Double {
        guard let reference else { return 1 }
        let size = reference.photo.pixelSize
        let upright: (width: Double, height: Double) = switch reference.photo.orientation {
        case .up, .down: (Double(size.width), Double(size.height))
        case .left, .right: (Double(size.height), Double(size.width))
        }
        let quad = reference.detection.quad
        func length(_ a: ImagePoint, _ b: ImagePoint) -> Double {
            hypot((a.x - b.x) * upright.width, (a.y - b.y) * upright.height)
        }
        let sides = length(quad.topLeft, quad.bottomLeft) + length(quad.topRight, quad.bottomRight)
        let ends = length(quad.topLeft, quad.topRight) + length(quad.bottomLeft, quad.bottomRight)
        let aspect = sides / ends
        return aspect.isFinite && aspect > 0 ? aspect : 1
    }
}

/// Tracking writes on its worker actor. The app only retains the newest sample.
private nonisolated final class GuidanceCameraSamples: Sendable {
    private let latest = Mutex<LiveTrackingSample?>(nil)

    func set(_ sample: LiveTrackingSample?) {
        latest.withLock { $0 = sample }
    }

    func get() -> LiveTrackingSample? {
        latest.withLock { $0 }
    }
}

/// No frames while the requested session is being built or cannot be built.
private struct InactiveTrackingSource: TrackingSource {
    func frames() -> AsyncStream<TrackingFrame> { AsyncStream { $0.finish() } }
}
