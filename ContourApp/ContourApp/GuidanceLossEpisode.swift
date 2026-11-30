import Foundation

/// One loss episode per guidance loop. A loss shorter than `grace` is ridden out
/// as if its frames never came, and any usable frame ends it at once. After
/// that, guidance goes quiet, the loss is announced at `announcementDelay`, and
/// the episode stays open until a short run of usable frames confirms that the
/// panel is back. No timer outlives the loop.
struct GuidanceLossEpisode {
    enum Decision: Equatable {
        case resume
        /// Lost for less than `grace`, like a hand passing over the panel. Leave
        /// what's playing and the status line as they are.
        case ridingOut
        /// Once per episode: stop tones and haptics, let a voice cue finish, and
        /// leave the status line alone.
        case quiet
        case announceLoss
        /// Leave playback and the published status alone during loss or recovery.
        case holdingLoss
    }

    private var began: ContinuousClock.Instant?
    private var announced = false
    /// A quiet or announce decision was returned, so recovery has to be stable.
    private var quieted = false
    private var recoveryBegan: ContinuousClock.Instant?
    private var lastUsable: ContinuousClock.Instant?
    /// Under the announcement, and under the 500 ms that feedback and the
    /// arrival hold already allow with no frame at all.
    private let grace: Duration = .milliseconds(300)
    private let announcementDelay: Duration = .milliseconds(400)
    private let recoveryDelay: Duration = .milliseconds(150)
    private let maximumRecoveryFrameGap: Duration = .milliseconds(250)

    mutating func update(isUsable: Bool, at now: ContinuousClock.Instant) -> Decision {
        if isUsable {
            guard began != nil else { return .resume }
            // A loss still inside the ride-out changed nothing, so it ends at once.
            guard quieted else {
                reset()
                return .resume
            }
            if let lastUsable,
               lastUsable.duration(to: now) <= maximumRecoveryFrameGap,
               let recoveryBegan, recoveryBegan.duration(to: now) >= recoveryDelay {
                reset()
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
            return .ridingOut
        }
        if announced { return .holdingLoss }
        let lasted = began.duration(to: now)
        if lasted >= announcementDelay {
            announced = true
            quieted = true
            return .announceLoss
        }
        if lasted < grace { return .ridingOut }
        if quieted { return .holdingLoss }
        quieted = true
        return .quiet
    }

    mutating func reset() { self = Self() }
}
