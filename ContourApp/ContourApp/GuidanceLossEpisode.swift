import Foundation

/// One loss episode per guidance loop. A loss shorter than `grace` is ridden out
/// as if its frames never came; after that, unusable frames quiet feedback, and
/// the loss is announced at `announcementDelay`. No timer outlives the loop.
struct GuidanceLossEpisode {
    enum Decision: Equatable {
        case resume
        /// Lost for less than `grace`, like a hand passing over the panel. Leave
        /// what's playing and the status line as they are.
        case ridingOut
        case quiet
        case announceLoss
        /// Spatial output is already stopped. Leave the one-shot loss effect
        /// alone until recovery or explicit session cleanup interrupts it.
        case holdingLoss
    }

    private var began: ContinuousClock.Instant?
    private var announced = false
    /// Under the announcement, and under the 500 ms that feedback and the
    /// arrival hold already allow with no frame at all.
    private let grace: Duration = .milliseconds(300)
    private let announcementDelay: Duration = .milliseconds(400)

    mutating func update(isUsable: Bool, at now: ContinuousClock.Instant) -> Decision {
        guard !isUsable else {
            reset()
            return .resume
        }
        guard let began else {
            self.began = now
            return .ridingOut
        }
        if announced { return .holdingLoss }
        let lasted = began.duration(to: now)
        if lasted >= announcementDelay {
            announced = true
            return .announceLoss
        }
        return lasted < grace ? .ridingOut : .quiet
    }

    mutating func reset() {
        began = nil
        announced = false
    }
}
