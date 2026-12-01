import ContourCore
import Foundation
import Tracking

/// App-local capabilities shared by real tracking and scripted UI sessions.
/// No concrete-source casts are needed for reference handoff or diagnostics.
nonisolated protocol GuidanceTrackingSession: TrackingSource {
    func use(_ reference: PanelReference) async
    func registrationError() async -> PanelTrackingError?
    func hybridStatus() async -> HybridTrackingDiagnostics?
    func stop() async
}

extension LiveTrackingSource: GuidanceTrackingSession {}

/// Each invocation must create an independent session. The callback runs on
/// the tracking worker and must enqueue promptly rather than render UI there.
typealias GuidanceSessionFactory = @MainActor (
    any CameraFrameSource,
    PanelTrackingMethod,
    FeatureTrackingOptions,
    (@Sendable (LiveTrackingSample) -> Void)?
) throws -> any GuidanceTrackingSession

/// The app's requested tracking configuration. Diagnostics reads the same
/// value, but asks the factory for its own independent session.
struct GuidanceTrackingSettings: Hashable, Sendable {
    var method: PanelTrackingMethod
    var options: FeatureTrackingOptions

    init(method: PanelTrackingMethod = .magsacHybrid,
         options: FeatureTrackingOptions = FeatureTrackingOptions()) {
        self.method = method
        self.options = options
    }
}

nonisolated enum GuidanceSessionFactoryError: LocalizedError, Equatable {
    case unimplemented(PanelTrackingMethod)

    var errorDescription: String? {
        switch self {
        case .unimplemented(let method): "\(method.rawValue) has not been implemented yet. Use Vision tracking."
        }
    }
}

enum GuidanceSessionFactories {
    /// Each invocation owns independent reference/calibration state.
    static func productionSource(camera: any CameraFrameSource, method: PanelTrackingMethod,
                                 options: FeatureTrackingOptions,
                                 onSample: (@Sendable (LiveTrackingSample) -> Void)? = nil) -> LiveTrackingSource {
        let tracker: any PanelTracking
        switch method {
        case .vision: tracker = PanelTracker()
        case .features: tracker = FeaturePanelTracker(options: options)
        case .guidedHybrid:
            tracker = HybridPanelTracker(visual: FeaturePanelTracker(options: options), guidedSearch: true,
                                         makeAlignment: { experimentalAlignment() })
        case .magsacHybrid:
            var experiment = options
            experiment.useMAGSAC = true
            tracker = HybridPanelTracker(visual: FeaturePanelTracker(options: experiment), guidedSearch: true,
                                         makeAlignment: { experimentalAlignment() })
        case .hybrid: tracker = HybridPanelTracker(visual: FeaturePanelTracker(options: options))
        }
        return LiveTrackingSource(camera: camera, panelTracker: tracker, onSample: onSample)
    }

    private nonisolated static func experimentalAlignment() -> HybridAlignment {
        var thresholds = HybridAlignment.Thresholds()
        thresholds.verifyLandmarkAgreement = true
        thresholds.maximumPredictionAge = 0.5
        return HybridAlignment(thresholds: thresholds)
    }

    static let production: GuidanceSessionFactory = { camera, method, options, onSample in
        productionSource(camera: camera, method: method, options: options, onSample: onSample)
    }

    /// S0 preserves current behavior. Later assembly adds real feature/hybrid
    /// implementations; an unsupported selection is never silently substituted.
    static let vision: GuidanceSessionFactory = { camera, method, _, onSample in
        guard method == .vision else { throw GuidanceSessionFactoryError.unimplemented(method) }
        return LiveTrackingSource(camera: camera, onSample: onSample)
    }
}
