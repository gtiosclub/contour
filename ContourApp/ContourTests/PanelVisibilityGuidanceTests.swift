import ContourCore
import ContourFeedback
import ContourMocks
import CoreVideo
import Foundation
import Testing
import Tracking
@testable import ContourApp

@MainActor
@Suite("Panel visibility warnings in guidance")
struct PanelVisibilityGuidanceTests {
    @Test("Out of view under 300 ms says nothing; longer says which way to aim at 400 ms", arguments: [false, true])
    func outOfViewRidesOut(long: Bool) async throws {
        var session: VisibilitySession?
        let factory: GuidanceSessionFactory = { _, _, _, onSample in
            let made = VisibilitySession(onSample: onSample)
            session = made
            return made
        }
        // In view, out of view to the right, then back in view. The second frame
        // after the loss is 250 ms on, or 400 ms on when it's long.
        let offsets = long ? [0, 100, 400, 500, 520] : [0, 100, 350, 380, 400]
        let outOfView: Set<Int> = long ? [1, 2, 3] : [1, 2]
        let epoch = ContinuousClock.now
        var reads = 0
        // What feedback shows as each frame comes in, before it's handled.
        var shown: [String] = []
        var pipeline: ContourPipeline?
        pipeline = try ContourPipeline.live(camera: NoCamera(), sessionFactory: factory, guidanceNow: {
            if let engine = pipeline?.feedback as? LiveFeedbackEngine { shown.append(engine.instructionText) }
            defer { reads += 1 }
            return epoch.advanced(by: .milliseconds(offsets[reads]))
        })
        let guiding = try #require(pipeline)
        let engine = try #require(guiding.feedback as? LiveFeedbackEngine)
        engine.setChannels(audio: false, voice: false, haptics: false)
        let reference = try reference()
        await guiding.replaceReference(with: reference)
        let target = reference.detection.map.buttons[0]
        let task = Task { await guiding.guide(to: target) }
        let source = try #require(session)
        await source.waitForSubscription()

        let start = Date()
        let tip = PanelPoint(x: target.bounds.center.x > 0.5 ? 0.05 : 0.95, y: 0.5)
        for (index, offset) in offsets.enumerated() {
            let time = start.addingTimeInterval(Double(offset) / 1000)
            if outOfView.contains(index) {
                source.send(.lost(at: time), visibility: Self.quad(left: 1.4))
            } else {
                source.send(TrackingFrame(timestamp: time, fingertip: tip, panel: Self.pose, trackingQuality: .good),
                            visibility: Self.quad(left: 0.3))
            }
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while reads <= index, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        source.finish()
        await task.value

        let warning = ContourPipeline.panelOutOfView(.right)
        try #require(shown.count == offsets.count)
        if long {
            // Ridden out, quiet at 300 ms, then the announcement says which way.
            #expect(!shown[0 ..< 4].contains(warning))
            #expect(shown[4] == warning)
        } else {
            #expect(!shown.contains(warning))
            #expect(!shown.contains("Guidance paused."))
        }
        await guiding.stopGuidance()
    }

    private static let pose = PanelPose(column0: SIMD4(1, 0, 0, 0), column1: SIMD4(0, 1, 0, 0),
                                        column2: SIMD4(0, 0, 1, 0), column3: SIMD4(0, 0, 0, 1), confidence: 1)

    /// A panel 0.5 wide in the camera's view, starting at `left`.
    private static func quad(left: Double) -> PanelQuad {
        PanelQuad(topLeft: ImagePoint(x: left, y: 0.3), topRight: ImagePoint(x: left + 0.5, y: 0.3),
                  bottomRight: ImagePoint(x: left + 0.5, y: 0.7), bottomLeft: ImagePoint(x: left, y: 0.7))
    }

    private func reference() throws -> PanelReference {
        let photo = PanelPhoto(data: Data(), pixelSize: PixelSize(width: 32, height: 24), timestamp: Date())
        let quad = PanelQuad(topLeft: ImagePoint(x: 0.2, y: 0.2), topRight: ImagePoint(x: 0.8, y: 0.2),
            bottomRight: ImagePoint(x: 0.8, y: 0.8), bottomLeft: ImagePoint(x: 0.2, y: 0.8))
        return try PanelReference(photo: photo, detection: PanelDetection(referencePhotoID: photo.id,
            quad: quad, map: MockSurfaceMaps.microwave))
    }
}

private struct NoCamera: CameraFrameSource {
    func cameraFrames() async -> AsyncStream<CameraFrame> { AsyncStream { $0.finish() } }
}

/// Each frame goes out with tracking's sample of it, as LiveTrackingSource sends them.
private final class VisibilitySession: GuidanceTrackingSession, @unchecked Sendable {
    private let onSample: (@Sendable (LiveTrackingSample) -> Void)?
    private let pair = AsyncStream<TrackingFrame>.makeStream()
    private let lock = NSLock()
    private var subscribed = false
    private var waiter: CheckedContinuation<Void, Never>?

    init(onSample: (@Sendable (LiveTrackingSample) -> Void)?) { self.onSample = onSample }

    func frames() -> AsyncStream<TrackingFrame> {
        lock.withLock {
            subscribed = true
            waiter?.resume()
            waiter = nil
        }
        return pair.stream
    }

    func waitForSubscription() async {
        await withCheckedContinuation { continuation in
            lock.withLock {
                if subscribed { continuation.resume() } else { waiter = continuation }
            }
        }
    }

    func send(_ frame: TrackingFrame, visibility: PanelQuad) {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 32, 24, kCVPixelFormatType_32BGRA, nil, &buffer)
        if let buffer {
            onSample?(LiveTrackingSample(cameraFrame: CameraFrame(pixelBuffer: buffer, timestamp: frame.timestamp),
                                         frame: frame, panelQuad: frame.trackingQuality == .lost ? nil : visibility,
                                         visibilityQuad: visibility))
        }
        pair.continuation.yield(frame)
    }

    func finish() { pair.continuation.finish() }
    func use(_ reference: PanelReference) async {}
    func registrationError() async -> PanelTrackingError? { nil }
    func hybridStatus() async -> HybridTrackingDiagnostics? { nil }
    func stop() async {}
}
