//  VoiceExperienceEngine.swift
//  ContourFeedback — Experience prototype
//  Experience Subteam - Evan

import AVFoundation
import Foundation
import Observation

/// Semantic input from the axis-locking guidance model; never derives a second
/// competing direction from distance. Finger guidance uses bundled, whole-phrase audio.
public enum ExperienceVoiceGuidance: Equatable, Sendable {
    public enum Direction: String, Sendable {
        case left, right, up, down
    }

    case direction(Direction, near: Bool)
    case slowly, holding, arrived, paused
}

enum ExperienceVoiceCue: String, CaseIterable, Sendable {
    case moveLeft = "move_left", moveRight = "move_right"
    case moveUp = "move_up", moveDown = "move_down"
    case nowLeft = "now_left", nowRight = "now_right"
    case nowUp = "now_up", nowDown = "now_down"
    case nearLeft = "near_left", nearRight = "near_right"
    case nearUp = "near_up", nearDown = "near_down"
    case further = "a_little_further", slowly = "move_slowly"
    case stop, reached = "target_reached", paused = "guidance_paused"

    static func direction(_ direction: ExperienceVoiceGuidance.Direction,
                          near: Bool, changed: Bool = false) -> Self {
        switch (direction, changed, near) {
        case (.left, true, _): .nowLeft
        case (.right, true, _): .nowRight
        case (.up, true, _): .nowUp
        case (.down, true, _): .nowDown
        case (.left, false, true): .nearLeft
        case (.right, false, true): .nearRight
        case (.up, false, true): .nearUp
        case (.down, false, true): .nearDown
        case (.left, false, false): .moveLeft
        case (.right, false, false): .moveRight
        case (.up, false, false): .moveUp
        case (.down, false, false): .moveDown
        }
    }
}

/// Clock-injected policy so stale-direction cancellation and reminder timing can
/// be tested without opening an audio device. There is no FIFO of instructions.
struct ExperienceVoicePolicy {
    private var previous: ExperienceVoiceGuidance?
    private var lastTime: TimeInterval?
    private var lastCueTime = 0.0
    private var closestDistance: Double?
    private var previousDistance: Double?
    private var recoveringFromGap = false

    mutating func beginTrackingGap() {
        recoveringFromGap = true
        // A distance change across missing frames is not observed retreat.
        previousDistance = nil
        closestDistance = nil
    }

    /// The next update says the direction again, even if it hasn't changed: a
    /// panel warning was said in its place, and the finger still needs to know
    /// which way to go.
    mutating func sayDirectionAgain() {
        previous = nil
    }

    mutating func update(_ guidance: ExperienceVoiceGuidance, distance: Double,
                         at time: TimeInterval, isSpeaking: Bool) -> [ExperienceVoiceCue]? {
        guard time.isFinite else { return nil }
        guard lastTime.map({ time > $0 }) ?? true else { return nil }
        lastTime = time
        let current: ExperienceVoiceGuidance = distance.isFinite && distance >= 0 ? guidance : .paused
        let movingAway = previousDistance.map { distance > $0 } ?? false
        if distance.isFinite, distance >= 0 {
            previousDistance = distance
            closestDistance = min(closestDistance ?? distance, distance)
        } else {
            previousDistance = nil
            closestDistance = nil
        }
        let old = previous
        if recoveringFromGap {
            recoveringFromGap = false
            if case let .direction(oldDirection, _) = old,
               case let .direction(newDirection, _) = current, oldDirection == newDirection {
                previous = current
                return nil
            }
        }
        var cues: [ExperienceVoiceCue]?
        if current != old {
            switch current {
            case let .direction(direction, near):
                let changed: Bool
                if case let .direction(oldDirection, _) = old { changed = oldDirection != direction }
                else { changed = false }
                // Defer a wording-only change until the current sentence ends.
                // Direction changes, arrival and loss always interrupt immediately.
                if !changed, case .direction = old, isSpeaking { return nil }
                cues = [.direction(direction, near: near, changed: changed)]
            case .slowly: cues = [.slowly]
            case .holding: cues = [.stop]
            case .arrived: cues = [.reached]
            case .paused: cues = [.paused]
            }
        } else if !isSpeaking, case let .direction(direction, near) = current {
            let elapsed = time - lastCueTime
            let retreat = distance - (closestDistance ?? distance)
            // Remind only while moving away, after a meaningful retreat. No
            // timer-only repeats while stationary or approaching, even slowly.
            // Reset the baseline after each cue so an old retreat cannot cause
            // repeated reminders; small positional noise is ignored.
            if elapsed >= 2, movingAway, retreat >= 0.025 {
                cues = [.direction(direction, near: near)]
            }
        }
        previous = current
        if cues != nil {
            lastCueTime = time
            closestDistance = distance.isFinite && distance >= 0 ? distance : nil
        }
        return cues
    }
}

/// Give a current drift warning the next free speech slot, once while it lasts.
/// The same words aren't said again within `cooldown` of the last time, even if
/// the warning went and came back; new words, a new way to aim, are. No text is
/// retained while waiting, so a correction can withdraw a pending cue.
struct PanelDriftSpeechPolicy {
    enum Decision: Equatable {
        case guide, wait, speak(String)
    }

    static let cooldown: TimeInterval = 5

    /// What the current warning has had said for it.
    private var said: String?
    private var last: (text: String, at: TimeInterval)?

    mutating func update(_ warning: String?, isSpeaking: Bool, at time: TimeInterval) -> Decision {
        guard let warning else {
            said = nil
            return .guide
        }
        guard warning != said else { return .guide }
        if let last, last.text == warning, time - last.at < Self.cooldown {
            said = warning
            return .guide
        }
        guard !isSpeaking else { return .wait }
        said = warning
        last = (warning, time)
        return .speak(warning)
    }

    /// The voice stopped. A warning still current afterwards is a new one, but
    /// the cooldown carries on.
    mutating func endWarning() {
        said = nil
    }
}

/// What the voice does next while guiding: a direction clip, a panel warning, or
/// cutting a warning off. A drift warning gets the next free slot, the direction
/// clips wait while it's said, and the direction is said again once it ends, so
/// the finger always hears which way to go. Clock-injected like the policies it
/// runs, so a whole drift can be played through in a test.
struct VoiceGuidanceTurns {
    enum Turn: Equatable {
        case cues([ExperienceVoiceCue])
        case warning(String)
        case cutWarning
    }

    private var directions = ExperienceVoicePolicy()
    private var drift = PanelDriftSpeechPolicy()

    /// - Parameters:
    ///   - isSpeaking: A clip or a warning is playing.
    ///   - sayingWarning: That's a panel warning.
    mutating func update(_ guidance: ExperienceVoiceGuidance, distance: Double, at time: TimeInterval,
                         panelDriftWarning: String?, isSpeaking: Bool, sayingWarning: Bool) -> Turn? {
        if guidance == .holding {
            // Stop outranks a panel warning: it cuts one off, and none starts
            // during the arrival hold.
            if let cues = directions.update(guidance, distance: distance, at: time, isSpeaking: isSpeaking) {
                return .cues(cues)
            }
            return sayingWarning ? .cutWarning : nil
        }
        switch drift.update(panelDriftWarning, isSpeaking: isSpeaking, at: time) {
        case .wait: return nil
        case let .speak(text): return .warning(text)
        case .guide: if sayingWarning { return nil }
        }
        return directions.update(guidance, distance: distance, at: time, isSpeaking: isSpeaking).map(Turn.cues)
    }

    /// The drift warning to say when there's no direction to give, if it's time.
    mutating func warning(_ text: String?, at time: TimeInterval, isSpeaking: Bool) -> String? {
        guard case let .speak(text) = drift.update(text, isSpeaking: isSpeaking, at: time) else { return nil }
        return text
    }

    /// A panel warning was said to the end.
    mutating func warningEnded() {
        directions.sayDirectionAgain()
    }

    mutating func beginTrackingGap() {
        directions.beginTrackingGap()
    }

    /// Directions start over. A warning still current is said again only if
    /// its cooldown is up.
    mutating func startOver() {
        directions = ExperienceVoicePolicy()
        drift.endWarning()
    }
}

/// Retain for the test session. The caller stops this engine on mute, navigation,
/// backgrounding, interruption, and headphone disconnection.
@MainActor
@Observable
public final class VoiceExperienceEngine {
    public private(set) var isRunning = false
    public private(set) var isSpeaking = false
    public private(set) var lastError: String?

    /// The panel warning being said, if one is.
    public private(set) var panelWarning: String?

    @ObservationIgnored private var turns = VoiceGuidanceTurns()
    @ObservationIgnored private var players: [ExperienceVoiceCue: AVAudioPlayer] = [:]
    @ObservationIgnored private var playbackTask: Task<Void, Never>?
    @ObservationIgnored private var playbackID: UUID?
    @ObservationIgnored private lazy var synthesizer = AVSpeechSynthesizer()

    /// The clips' speed, and the panel warnings' on top of the default speech rate.
    public var playbackRate: Float = 1
    /// The voice the panel warnings are said in. The app passes its own, so they
    /// sound like everything else it says; nil is the system's default voice.
    @ObservationIgnored public var speechVoice: @MainActor () -> AVSpeechSynthesisVoice? = { nil }

    public init() {}

    isolated deinit {
        playbackTask?.cancel()
        for player in players.values { player.stop() }
    }

    public func start() throws {
        guard !isRunning else { return }
        lastError = nil
        do {
            // Preload the small vocabulary once; direction changes need no I/O.
            for cue in ExperienceVoiceCue.allCases where players[cue] == nil {
                guard let url = Self.resourceURL(for: cue) else {
                    throw VoiceError.missingClip(cue.rawValue)
                }
                let player = try AVAudioPlayer(contentsOf: url)
                player.enableRate = true
                guard player.prepareToPlay() else { throw VoiceError.playbackFailed }
                players[cue] = player
            }
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            #endif
            turns.startOver()
            isRunning = true
        } catch {
            stop()
            lastError = error.localizedDescription
            throw error
        }
    }

    public func update(_ guidance: ExperienceVoiceGuidance, distance: Double, at time: TimeInterval,
                       panelDriftWarning: String? = nil) {
        guard isRunning else { return }
        let cues: [ExperienceVoiceCue]
        switch turns.update(guidance, distance: distance, at: time, panelDriftWarning: panelDriftWarning,
                            isSpeaking: isSpeaking, sayingWarning: panelWarning != nil) {
        case nil: return
        case .cutWarning:
            cancelPlayback()
            return
        case let .warning(text):
            speakPanelWarning(text)
            return
        case let .cues(next):
            cues = next
        }
        cancelPlayback()
        let id = UUID()
        playbackID = id
        isSpeaking = true
        // Hold entry says Stop; confirmed arrival says Target reached.
        // Any new state cancels old instructions immediately.
        playbackTask = Task { @MainActor [weak self] in
            for cue in cues {
                guard !Task.isCancelled, let player = self?.players[cue] else { return }
                player.currentTime = 0
                player.rate = self?.playbackRate ?? 1
                guard player.play() else {
                    self?.failPlayback(id: id)
                    return
                }
                while player.isPlaying {
                    do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                    guard self?.playbackID == id else { return }
                }
            }
            guard let self, self.playbackID == id else { return }
            self.isSpeaking = false
            self.playbackTask = nil
            self.playbackID = nil
        }
    }

    /// Preserve the current cue and direction history while tracking recovers.
    func beginTrackingGap() {
        turns.beginTrackingGap()
    }

    /// A drift warning when there's no direction to give, said if it's time.
    func updatePanelDriftWarning(_ warning: String?, at time: TimeInterval) {
        guard isRunning, let text = turns.warning(warning, at: time, isSpeaking: isSpeaking) else { return }
        speakPanelWarning(text)
    }

    /// Said in the app's voice and at its Voice Speed. Once it has been said to
    /// the end, the next update says the direction again.
    func speakPanelWarning(_ text: String) {
        guard isRunning else { return }
        cancelPlayback()
        let id = UUID()
        playbackID = id
        isSpeaking = true
        panelWarning = text
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = speechVoice()
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * playbackRate
        synthesizer.speak(utterance)
        playbackTask = Task { @MainActor [weak self] in
            // Speech can take a moment to start, longer while a voice loads, so
            // the warning is over only once it has started and stopped, or never
            // started within 2 s.
            var started = false
            let begun = ContinuousClock.now
            while true {
                do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                guard let self, self.playbackID == id else { return }
                if self.synthesizer.isSpeaking {
                    started = true
                } else if started || begun.duration(to: .now) > .seconds(2) {
                    break
                }
            }
            self?.panelWarning = nil
            self?.isSpeaking = false
            self?.playbackID = nil
            self?.playbackTask = nil
            self?.turns.warningEnded()
        }
    }

    public func stop() {
        cancelPlayback()
        isRunning = false
        turns.startOver()
    }

    static func resourceURL(for cue: ExperienceVoiceCue) -> URL? {
        Bundle.module.url(forResource: cue.rawValue, withExtension: "wav", subdirectory: "VoicePrompts")
    }

    private func cancelPlayback() {
        playbackID = nil
        playbackTask?.cancel()
        playbackTask = nil
        for player in players.values { player.stop() }
        if panelWarning != nil || synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        panelWarning = nil
        isSpeaking = false
    }

    private func failPlayback(id: UUID) {
        guard playbackID == id else { return }
        stop()
        lastError = VoiceError.playbackFailed.localizedDescription
    }

    private enum VoiceError: LocalizedError {
        case missingClip(String), playbackFailed
        var errorDescription: String? {
            switch self {
            case let .missingClip(name): "Missing voice recording: \(name)."
            case .playbackFailed: "Unable to play voice guidance. Press Start to retry."
            }
        }
    }
}
