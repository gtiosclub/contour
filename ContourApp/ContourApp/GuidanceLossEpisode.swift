import Foundation

/// Quiets guidance on the first unusable frame, and keeps one episode open
/// until a short run of usable frames confirms that the panel is back.
struct GuidanceLossEpisode {
    enum Decision: Equatable {
        case resume
        case quiet
        case announceLoss
        /// Leave playback and the published status alone during loss or recovery.
        case holdingLoss
    }

    private var began: ContinuousClock.Instant?
    private var announced = false
    private var recoveryBegan: ContinuousClock.Instant?
    private var lastUsable: ContinuousClock.Instant?
    private let announcementDelay: Duration = .milliseconds(400)
    private let recoveryDelay: Duration = .milliseconds(150)
    private let maximumRecoveryFrameGap: Duration = .milliseconds(250)

    mutating func update(isUsable: Bool, at now: ContinuousClock.Instant) -> Decision {
        if isUsable {
            guard began != nil else { return .resume }
            if let lastUsable,
               lastUsable.duration(to: now) <= maximumRecoveryFrameGap,
               let recoveryBegan, recoveryBegan.duration(to: now) >= recoveryDelay {
                self = Self()
                return .resume
            }
            if lastUsable.map({ $0.duration(to: now) > maximumRecoveryFrameGap }) ?? true {
                recoveryBegan = now
            }
            lastUsable = now
            return .holdingLoss
        }

        recoveryBegan = nil
        lastUsable = nil
        guard let began else {
            self.began = now
            return .quiet
        }
        if !announced, began.duration(to: now) >= announcementDelay {
            announced = true
            return .announceLoss
        }
        return .holdingLoss
    }
}
