import ContourCore

/// Panel alignment engines consume sequential immutable frames. A replacement
/// reference or stop must supersede in-flight work; lost output carries no quad.
public protocol PanelTracking: Sendable {
    func startTracking(_ reference: PanelReference) async throws
    func track(_ frame: CameraFrame) async throws -> PanelObservation
    func stopTracking() async
}

extension PanelTracker: PanelTracking {}

/// Feature-selection hooks coordinated by the hybrid actor, not by the camera.
public protocol CalibratablePanelTracking: PanelTracking {
    func observeCalibrationView() async
    func finishCalibration() async -> Int?
    func resetCalibration() async
}

/// Available alignment engines. The app creates independent instances for
/// guidance and diagnostics, using the same selected method and options.
public enum PanelTrackingMethod: String, CaseIterable, Hashable, Sendable {
    case vision = "Vision rectangle (comparison)"
    case features = "OpenCV surface features"
    case guidedHybrid = "Hybrid with predicted search"
    case magsacHybrid = "Hybrid with predicted search and MAGSAC"
    case hybrid = "Hybrid surface + world tracking"

    public var usesHybridAlignment: Bool {
        switch self {
        case .vision, .features: false
        case .hybrid, .guidedHybrid, .magsacHybrid: true
        }
    }
}

public struct FeatureTrackingOptions: Hashable, Sendable {
    public var excludeHighlights: Bool
    public var normalizeContrast: Bool
    public var useMAGSAC: Bool = false

    public init(excludeHighlights: Bool = true, normalizeContrast: Bool = false) {
        self.excludeHighlights = excludeHighlights
        self.normalizeContrast = normalizeContrast
    }
}
