//
//  LiveTrackingSource.swift
//  Tracking — Tracking / TrackingFrame emitter & latency
//
//  WHAT THIS PACKAGE OWES THE APP
//  A live stream of TrackingFrames: where the panel is relative to the camera,
//  where the user's fingertip is on the panel, and how much to trust either.
//
//  HOW A FRAME IS MADE
//  Camera frames are handled one at a time, in capture order:
//    1. PanelTracker finds the panel's corners in this frame.
//    2. FingertipTracker finds the index fingertip in the same frame.
//    3. PanelHomography maps the fingertip from the image onto the panel.
//    4. TrackingQualityEvaluator rates the frame.
//  The fingertip is lightly smoothed, and the smoothing starts over whenever
//  the finger or the panel is lost.
//
//  COORDINATES
//  `fingertip` is in normalized panel space: (0,0) top-left, (1,1) bottom-right,
//  y DOWNWARD. Off-panel values are fine and useful; they aren't clamped.
//  `PanelPose` has no metric 3D pose yet: its transform is the identity and only
//  its confidence is real (the panel tracker's), so guidance can tell a solid
//  lock from a shaky one. See Packages/ContourCore/COORDINATES.md.
//
//  TWO RULES THAT WILL SAVE EVERYONE PAIN
//  1. Never go silent. When tracking drops, keep emitting `.lost(at:)` frames so
//     consumers can tell "no finger" from "no source".
//  2. Clean up in `onTermination`. The stream must release its frame subscription when the
//     consuming task is cancelled.
//

import ContourCore
import Foundation

/// The real tracker: the panel and the fingertip, live from the camera.
public struct LiveTrackingSource: TrackingSource {

    private let engine: Engine?

    /// A source with no camera: `frames()` finishes straight away.
    public init() {
        engine = nil
    }

    /// Track the panel and fingertip in `camera`'s frames.
    ///
    /// Frames are `.lost` until `use(_:)` hands over the panel to follow.
    /// `onSample` optionally receives the exact input image and observations
    /// behind each emitted frame. It runs on the tracking actor; consumers
    /// should enqueue samples promptly rather than perform rendering here.
    public init(
        camera: any CameraFrameSource,
        panelTracker: any PanelTracking = PanelTracker(),
        fingertipTracker: FingertipTracker = FingertipTracker(),
        evaluator: TrackingQualityEvaluator = TrackingQualityEvaluator(),
        onSample: (@Sendable (LiveTrackingSample) -> Void)? = nil
    ) {
        engine = Engine(camera: camera, panelTracker: panelTracker,
                        fingertipTracker: fingertipTracker, evaluator: evaluator, onSample: onSample)
    }

    /// The panel to follow, from Surface Understanding's detection. Replaces any
    /// panel given before.
    public func use(_ reference: PanelReference) async {
        await engine?.use(reference)
    }

    /// Registration failure for the current reference, if initialization failed.
    /// Cleared by a reference handoff, explicit stop, or successful registration retry.
    /// No camera ownership is transferred.
    public func registrationError() async -> PanelTrackingError? { await engine?.registrationError() }

    public func hybridStatus() async -> HybridTrackingDiagnostics? { await engine?.hybridStatus() }

    /// Retire processing/calibration while retaining the requested reference for retry.
    public func stop() async { await engine?.stop() }

    /// Start tracking and return the stream of frames.
    ///
    /// A new consumer replaces and drains the previous consumer. Cancelling a
    /// consumer retains registration/calibration; each new run requires fresh input.
    /// Explicit stop or natural camera termination retires the backend.
    ///
    /// - Returns: frames in normalized panel space, at camera rate.
    public func frames() -> AsyncStream<TrackingFrame> {
        guard let engine else { return AsyncStream { $0.finish() } }
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let worker = TrackingWorker()
            let task = Task { await engine.run(continuation, worker: worker) }
            worker.install(task)
            continuation.onTermination = { _ in worker.cancel() }
        }
    }
}

/// Everything that has to happen one frame at a time.
private actor Engine {

    private enum Panel {
        /// No panel handed over yet.
        case none
        /// Handed over; registers with the tracker on the next frame.
        case waiting(PanelReference)
        case tracking
        /// The tracker couldn't hold this panel even in its own photo.
        case unusable
    }

    private let camera: any CameraFrameSource
    private let panelTracker: any PanelTracking
    private let fingertipTracker: FingertipTracker
    private let evaluator: TrackingQualityEvaluator
    private let onSample: (@Sendable (LiveTrackingSample) -> Void)?

    private var panel = Panel.none
    /// The last panel handed over, so a new stream can start from it.
    private var reference: PanelReference?
    /// Bumped by every hand-over, so a registration that finishes after a
    /// newer panel arrived doesn't take over.
    private var generation = 0
    private var previous: TrackingObservation?
    private var smoothed: PanelPoint?
    private var initializationFailure: PanelTrackingError?
    private var sampleQuad: PanelQuad?
    private var visibilityQuad: PanelQuad?
    private var sampleTip: ImagePoint?
    private var sampleAssessment: TrackingAssessment?
    private var panelStatus: PanelObservation.Status?
    private var featureDiagnostics: FeatureTrackingDiagnostics?
    private var hybridDiagnostics: HybridTrackingDiagnostics?
    private var runGeneration: UInt64 = 0
    private var worker: TrackingWorker?
    private var output: AsyncStream<TrackingFrame>.Continuation?
    private var operationTail: Task<Void, Never>?

    init(camera: any CameraFrameSource, panelTracker: any PanelTracking,
         fingertipTracker: FingertipTracker, evaluator: TrackingQualityEvaluator,
         onSample: (@Sendable (LiveTrackingSample) -> Void)?) {
        self.camera = camera
        self.panelTracker = panelTracker
        self.fingertipTracker = fingertipTracker
        self.evaluator = evaluator
        self.onSample = onSample
    }

    func use(_ reference: PanelReference) {
        self.reference = reference
        generation += 1
        panel = .waiting(reference)
        previous = nil
        smoothed = nil
        initializationFailure = nil
        panelStatus = nil; featureDiagnostics = nil; hybridDiagnostics = nil
    }

    func registrationError() -> PanelTrackingError? { initializationFailure }

    func hybridStatus() -> HybridTrackingDiagnostics? { hybridDiagnostics }

    func run(_ continuation: AsyncStream<TrackingFrame>.Continuation, worker incoming: TrackingWorker) async {
        guard !Task.isCancelled else { continuation.finish(); return }
        runGeneration &+= 1
        let run = runGeneration
        let old = worker
        let oldOutput = output
        worker = incoming
        output = continuation
        old?.cancel()
        oldOutput?.finish()
        await old?.wait()
        // An explicit stop may have queued backend retirement while we waited.
        try? await enqueue(cancellable: false) { await self.prepare(run: run) }
        guard runGeneration == run, !Task.isCancelled else {
            await finish(run: run, cameraEnded: false)
            continuation.finish()
            return
        }
        for await frame in await camera.cameraFrames() {
            if Task.isCancelled { break }
            do {
                // Detaching a target consumer is not cancelling its reference.
                // Drain a started frame so calibration hooks cannot be left half
                // committed; run/reference checks suppress obsolete publication.
                let result = try await enqueue(cancellable: false) { try await self.process(frame, run: run) }
                continuation.yield(result)
            } catch { break }
        }
        await finish(run: run, cameraEnded: !Task.isCancelled)
        continuation.finish()
    }

    private func prepare(run: UInt64) {
        guard run == runGeneration else { return }
        previous = nil
        smoothed = nil
        clearEvidence()
    }

    func stop() async {
        generation &+= 1
        runGeneration &+= 1
        let request = generation
        let old = worker
        worker = nil
        output?.finish(); output = nil
        old?.cancel()
        panel = reference.map(Panel.waiting) ?? .none
        previous = nil; smoothed = nil; initializationFailure = nil
        clearEvidence()
        try? await enqueue(cancellable: false) { await self.retire(request: request) }
        await old?.wait()
    }

    private func finish(run: UInt64, cameraEnded: Bool) async {
        guard run == runGeneration else { return }
        worker = nil; output = nil
        runGeneration &+= 1
        if cameraEnded {
            generation &+= 1
            let request = generation
            panel = reference.map(Panel.waiting) ?? .none
            previous = nil; smoothed = nil
            clearEvidence()
            try? await enqueue(cancellable: false) { await self.retire(request: request) }
        }
    }

    private func retire(request: Int) async {
        guard generation == request else { return }
        await panelTracker.stopTracking()
    }

    private func clearEvidence() {
        sampleQuad = nil
        visibilityQuad = nil; sampleTip = nil; sampleAssessment = nil
        panelStatus = nil; featureDiagnostics = nil; hybridDiagnostics = nil
    }

    private func enqueue<T: Sendable>(cancellable: Bool = true,
                                     _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let previous = operationTail
        let job = Task {
            await previous?.value
            if cancellable { try Task.checkCancellation() }
            return try await operation()
        }
        operationTail = Task { _ = await job.result }
        return try await withTaskCancellationHandler {
            try await job.value
        } onCancel: { if cancellable { job.cancel() } }
    }

    private func process(_ frame: CameraFrame, run: UInt64) async throws -> TrackingFrame {
        guard runGeneration == run, !Task.isCancelled else { throw CancellationError() }
        let session = generation
        sampleQuad = nil
        visibilityQuad = nil
        sampleTip = nil
        sampleAssessment = nil
        panelStatus = nil; featureDiagnostics = nil; hybridDiagnostics = nil
        let result = await processFrame(frame)
        guard generation == session, runGeneration == run,
              worker?.isCancelled == false, !Task.isCancelled else { return .lost(at: frame.timestamp) }
        onSample?(LiveTrackingSample(cameraFrame: frame, frame: result,
            panelQuad: sampleQuad, imageFingertip: sampleTip, assessment: sampleAssessment,
            registrationError: initializationFailure, panelStatus: panelStatus,
            featureDiagnostics: featureDiagnostics, hybridDiagnostics: hybridDiagnostics,
            visibilityQuad: visibilityQuad))
        return result
    }

    private func processFrame(_ frame: CameraFrame) async -> TrackingFrame {
        let frameGeneration = generation
        switch panel {
        case .none, .unusable:
            return lost(frame)
        case .waiting(let reference):
            let handOver = generation
            do {
                try await panelTracker.startTracking(reference)
                // A newer panel arrived while this one was registering.
                guard generation == handOver else { return lost(frame) }
                panel = .tracking
                initializationFailure = nil
            } catch let error as PanelTrackingError where error.meansUnusablePanel {
                if generation == handOver {
                    panel = .unusable
                    initializationFailure = error
                }
                return lost(frame)
            } catch {
                // Cancelled or superseded: try again on the next frame.
                return lost(frame)
            }
        case .tracking:
            break
        }

        let observation: PanelObservation
        do {
            observation = try await panelTracker.track(frame)
        } catch {
            return lost(frame)
        }
        guard generation == frameGeneration, !Task.isCancelled else { return .lost(at: frame.timestamp) }
        visibilityQuad = observation.quad ?? observation.visibilityProjection
        panelStatus = observation.status
        featureDiagnostics = observation.featureDiagnostics
        hybridDiagnostics = observation.hybridDiagnostics
        guard observation.status == .tracked, let quad = observation.quad,
              let homography = try? PanelHomography(quad: quad) else {
            return lost(frame)
        }

        let tip = try? await fingertipTracker.detect(in: frame)
        guard generation == frameGeneration, !Task.isCancelled else { return .lost(at: frame.timestamp) }
        let fingertip = smooth(tip?.fingertip.flatMap { homography.panelPoint(for: $0) })

        let rated = TrackingObservation(
            timestamp: frame.timestamp,
            fingertipConfidence: fingertip == nil ? nil : tip?.confidence,
            panelQuad: quad,
            panelConfidence: observation.confidence
        )
        let assessment = evaluator.assess(rated, previous: previous, asOf: Date())
        previous = rated
        sampleAssessment = assessment
        guard assessment.quality != .lost else {
            hybridDiagnostics?.source = .unavailable
            return lost(frame)
        }
        sampleQuad = quad
        sampleTip = tip?.fingertip

        return TrackingFrame(
            timestamp: frame.timestamp,
            fingertip: fingertip,
            panel: PanelPose(
                column0: SIMD4(1, 0, 0, 0), column1: SIMD4(0, 1, 0, 0),
                column2: SIMD4(0, 0, 1, 0), column3: SIMD4(0, 0, 0, 1),
                confidence: observation.confidence
            ),
            trackingQuality: assessment.quality
        )
    }

    private func lost(_ frame: CameraFrame) -> TrackingFrame {
        smoothed = nil
        return .lost(at: frame.timestamp)
    }

    /// Halfway between the last smoothed point and the new one: steadier than
    /// the raw point, and still caught up within a few frames.
    private func smooth(_ point: PanelPoint?) -> PanelPoint? {
        guard let point else {
            smoothed = nil
            return nil
        }
        let next = smoothed.map { PanelPoint(x: ($0.x + point.x) / 2, y: ($0.y + point.y) / 2) } ?? point
        smoothed = next
        return next
    }
}

/// Installs a producer task before consumers can await its retirement. Keeping
/// cancellation separate also handles termination that races task installation.
private final class TrackingWorker: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var cancelled = false
    private var waiters: [CheckedContinuation<Task<Void, Never>, Never>] = []
    var isCancelled: Bool { lock.withLock { cancelled } }

    func install(_ task: Task<Void, Never>) {
        let state = lock.withLock {
            self.task = task
            let waiting = waiters; waiters = []
            return (cancelled, waiting)
        }
        if state.0 { task.cancel() }
        state.1.forEach { $0.resume(returning: task) }
    }
    func cancel() {
        let task = lock.withLock { cancelled = true; return self.task }
        task?.cancel()
    }
    func wait() async {
        let task: Task<Void, Never> = await withCheckedContinuation { continuation in
            let installed: Task<Void, Never>? = lock.withLock {
                if let task { return task }
                waiters.append(continuation)
                return nil
            }
            if let installed { continuation.resume(returning: installed) }
        }
        await task.value
    }
}

private extension PanelTrackingError {
    /// The panel itself can't be tracked, so trying again won't help.
    var meansUnusablePanel: Bool {
        switch self {
        case .invalidReferenceQuad, .unreadableReferencePhoto, .registrationFailed: true
        case .superseded, .frameInFlight: false
        }
    }
}
