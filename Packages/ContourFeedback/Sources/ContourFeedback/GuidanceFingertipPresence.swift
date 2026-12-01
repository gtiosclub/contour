import Foundation

/// Debounces fingertip detection while the panel is usable.
public struct GuidanceFingertipPresence: Sendable {
    public enum State: Equatable {
        case present
        case grace
        case missing
    }

    private static let lossDelay: Duration = .milliseconds(250)
    private static let recoveryDelay: Duration = .milliseconds(150)
    private var missingSince: ContinuousClock.Instant?
    private var recoverySince: ContinuousClock.Instant?
    private var lastDetection: ContinuousClock.Instant?
    private var reportedMissing = false

    public init() {}

    public mutating func update(detected: Bool, at now: ContinuousClock.Instant) -> State {
        if !detected {
            recoverySince = nil
            lastDetection = nil
            let began = missingSince ?? now
            missingSince = began
            reportedMissing = reportedMissing || began.duration(to: now) >= Self.lossDelay
            return reportedMissing ? .missing : .grace
        }
        missingSince = nil
        guard reportedMissing else { return .present }
        if lastDetection.map({ $0.duration(to: now) > Self.lossDelay }) ?? true {
            recoverySince = now
        }
        lastDetection = now
        guard let recoverySince, recoverySince.duration(to: now) >= Self.recoveryDelay else {
            return .missing
        }
        self = Self()
        return .present
    }
}
