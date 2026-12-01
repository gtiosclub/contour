import ContourCore
import ContourMocks
import Foundation
import Testing
@testable import ContourApp

@MainActor
@Suite("Guidance direction in the panel's real proportions")
struct GuidanceAspectTests {
    private func reference(width: Int, height: Int, orientation: PhotoOrientation = .up,
                           quad: PanelQuad = .fullFrame, buttons: [SurfaceMap.Button] = []) throws -> PanelReference {
        let photo = PanelPhoto(data: Data(), pixelSize: PixelSize(width: width, height: height),
                               orientation: orientation, timestamp: Date())
        return try PanelReference(photo: photo, detection: PanelDetection(
            referencePhotoID: photo.id, quad: quad, map: SurfaceMap(buttons: buttons, confidence: 1)))
    }

    @Test("the aspect is the quad's height over its width in upright pixels")
    func aspect() throws {
        #expect(abs(ContourPipeline.panelAspect(of: try reference(width: 100, height: 340)) - 3.4) < 1e-9)
        // A sideways photo is stored 340 wide and 100 tall; upright it's the strip.
        #expect(abs(ContourPipeline.panelAspect(of: try reference(width: 340, height: 100, orientation: .right)) - 3.4) < 1e-9)
        #expect(abs(ContourPipeline.panelAspect(of: try reference(width: 340, height: 100)) - 1 / 3.4) < 1e-9)
        // Half the photo wide, all of it tall.
        let strip = PanelQuad(topLeft: ImagePoint(x: 0.25, y: 0), topRight: ImagePoint(x: 0.75, y: 0),
                              bottomRight: ImagePoint(x: 0.75, y: 1), bottomLeft: ImagePoint(x: 0.25, y: 1))
        #expect(abs(ContourPipeline.panelAspect(of: try reference(width: 100, height: 100, quad: strip)) - 2) < 1e-9)
    }

    @Test("no panel or a degenerate quad gives 1")
    func fallback() throws {
        #expect(ContourPipeline.panelAspect(of: nil) == 1)
        let point = ImagePoint(x: 0.5, y: 0.5)
        let collapsed = PanelQuad(topLeft: point, topRight: point, bottomRight: point, bottomLeft: point)
        #expect(ContourPipeline.panelAspect(of: try reference(width: 100, height: 340, quad: collapsed)) == 1)
    }

    /// Neel's Demo Day report: with the finger above and a bit right of Start, it
    /// said left to the middle column first, then down, then right. The scanned
    /// strip is 260 by 879 pixels, so down is the bigger move by far.
    @Test("above and a bit right of Start on the Demo Day strip, guidance says down")
    func demoDayStripSaysDown() async throws {
        let start = SurfaceMap.Button(label: "Start", bounds: PanelRect(x: 0.616, y: 0.746, width: 0.25, height: 0.06),
                                      confidence: 1)
        let frames = (0..<4).map { _ in
            TrackingFrame(timestamp: Date(), fingertip: PanelPoint(x: 0.95, y: 0.60),
                          panel: PanelPose(column0: SIMD4(1, 0, 0, 0), column1: SIMD4(0, 1, 0, 0),
                                           column2: SIMD4(0, 0, 1, 0), column3: SIMD4(0, 0, 0, 1), confidence: 1),
                          trackingQuality: .good)
        }
        let engine = PrintingFeedbackEngine(isPrinting: false)
        let pipeline = ContourPipeline(surfaceUnderstanding: MockSurfaceUnderstanding(),
                                       tracking: AspectScriptedFrames(script: frames), feedback: engine,
                                       liveComponents: [])
        await pipeline.replaceReference(with: try reference(width: 260, height: 879, buttons: [start]))
        await pipeline.guide(to: start)
        let first = try #require(await engine.received.compactMap(\.vector).first)
        #expect(abs(first.direction.dy) > abs(first.direction.dx))
        #expect(first.direction.dy > 0)
    }
}

private struct AspectScriptedFrames: TrackingSource {
    let script: [TrackingFrame]
    func frames() -> AsyncStream<TrackingFrame> {
        AsyncStream { continuation in
            script.forEach { continuation.yield($0) }
            continuation.finish()
        }
    }
}
