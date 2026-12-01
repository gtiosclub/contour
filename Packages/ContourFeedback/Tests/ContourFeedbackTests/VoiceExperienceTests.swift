import AVFoundation
import Foundation
import Testing
@testable import ContourFeedback

@Test("Direction changes replace speech immediately; wording changes wait")
func voiceDirectionPriority() {
    var policy = ExperienceVoicePolicy()
    #expect(policy.update(.direction(.right, near: false), distance: 1, at: 0, isSpeaking: false) == [.moveRight])
    #expect(policy.update(.direction(.right, near: false), distance: 0.8, at: 0.2, isSpeaking: true) == nil)
    #expect(policy.update(.direction(.right, near: true), distance: 0.2, at: 0.3, isSpeaking: true) == nil)
    #expect(policy.update(.direction(.down, near: true), distance: 0.2, at: 0.4, isSpeaking: true) == [.nowDown])
    #expect(policy.update(.direction(.up, near: true), distance: 0.2, at: 0.6, isSpeaking: true) == [.nowUp])
    #expect(policy.update(.direction(.up, near: true), distance: 0.19, at: 1, isSpeaking: false) == nil)
}

@Test("Slow approach and stationary positions never trigger repeated reminders")
func voiceReminderTiming() {
    var policy = ExperienceVoicePolicy()
    #expect(policy.update(.direction(.left, near: true), distance: 0.24, at: 0, isSpeaking: false) == [.nearLeft])
    for second in 1...30 {
        #expect(policy.update(.direction(.left, near: true), distance: 0.24 - Double(second) * 0.001,
                              at: Double(second), isSpeaking: false) == nil)
    }
    #expect(policy.update(.direction(.left, near: true), distance: 0.21, at: 60, isSpeaking: false) == nil)
}

@Test("Retreat reminders are two seconds apart and require renewed movement away")
func voiceRetreatReminders() {
    var policy = ExperienceVoicePolicy()
    _ = policy.update(.direction(.left, near: true), distance: 0.2, at: 0, isSpeaking: false)
    #expect(policy.update(.direction(.left, near: true), distance: 0.23, at: 1, isSpeaking: false) == nil)
    #expect(policy.update(.direction(.left, near: true), distance: 0.24, at: 2, isSpeaking: false) == [.nearLeft])
    #expect(policy.update(.direction(.left, near: true), distance: 0.27, at: 3, isSpeaking: false) == nil)
    #expect(policy.update(.direction(.left, near: true), distance: 0.28, at: 4, isSpeaking: true) == nil)
    #expect(policy.update(.direction(.left, near: true), distance: 0.29, at: 4.1, isSpeaking: false) == [.nearLeft])
    #expect(policy.update(.direction(.left, near: true), distance: 0.29, at: 10, isSpeaking: false) == nil)
    #expect(policy.update(.direction(.left, near: true), distance: 0.295, at: 11, isSpeaking: false) == nil)
    #expect(policy.update(.direction(.left, near: true), distance: 0.28, at: 12, isSpeaking: false) == nil)
}

@Test("Retreat is measured from recent progress, without stale reminders on recovery")
func voiceRetreatAfterProgress() {
    var policy = ExperienceVoicePolicy()
    _ = policy.update(.direction(.right, near: false), distance: 0.8, at: 0, isSpeaking: false)
    _ = policy.update(.direction(.right, near: false), distance: 0.4, at: 1, isSpeaking: false)
    #expect(policy.update(.direction(.right, near: false), distance: 0.45, at: 1.5, isSpeaking: false) == nil)
    #expect(policy.update(.direction(.right, near: false), distance: 0.44, at: 3, isSpeaking: false) == nil)
    #expect(policy.update(.direction(.right, near: false), distance: 0.44, at: 5, isSpeaking: false) == nil)
    #expect(policy.update(.direction(.right, near: false), distance: 0.46, at: 6, isSpeaking: false) == [.moveRight])
}

@Test("Arrival and loss interrupt once, with fresh direction after resumption")
func voiceArrivalAndLoss() {
    var policy = ExperienceVoicePolicy()
    _ = policy.update(.direction(.right, near: false), distance: 1, at: 0, isSpeaking: false)
    #expect(policy.update(.arrived, distance: 0, at: 0.1, isSpeaking: true) == [.reached])
    #expect(policy.update(.arrived, distance: 0, at: 20, isSpeaking: false) == nil)
    #expect(policy.update(.direction(.up, near: true), distance: 0.1, at: 21, isSpeaking: true) == [.nearUp])
    #expect(policy.update(.paused, distance: .nan, at: 22, isSpeaking: true) == [.paused])
    #expect(policy.update(.paused, distance: .nan, at: 30, isSpeaking: false) == nil)
    #expect(policy.update(.direction(.down, near: false), distance: 1, at: 31, isSpeaking: false) == [.moveDown])
    #expect(policy.update(.arrived, distance: 0, at: 30, isSpeaking: false) == nil)
}

@Test("A deferred near phrase is spoken once after the current sentence")
func voiceNearTransition() {
    var policy = ExperienceVoicePolicy()
    _ = policy.update(.direction(.up, near: false), distance: 0.5, at: 0, isSpeaking: false)
    #expect(policy.update(.direction(.up, near: true), distance: 0.2, at: 0.1, isSpeaking: true) == nil)
    #expect(policy.update(.direction(.up, near: true), distance: 0.2, at: 1, isSpeaking: false) == [.nearUp])
    #expect(policy.update(.direction(.up, near: true), distance: 0.2, at: 2, isSpeaking: false) == nil)
}

@Test("Every vocabulary clip is bundled, decodable, audible, and unclipped")
// File decoding and sample scans must not block main-actor feedback timing tests.
@concurrent
func voiceResources() async throws {
    for cue in ExperienceVoiceCue.allCases {
        let url = try #require(await VoiceExperienceEngine.resourceURL(for: cue))
        let file = try AVAudioFile(forReading: url)
        let duration = Double(file.length) / file.processingFormat.sampleRate
        #expect(duration > 0.15 && duration < 4, "\(cue.rawValue): unreasonable duration")
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                 frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let channel = try #require(buffer.floatChannelData?[0])
        let samples = UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
        #expect(samples.allSatisfy { $0.isFinite && abs($0) < 0.99 })
        #expect(samples.contains { abs($0) > 0.05 }, "\(cue.rawValue): silent recording")
        #expect(abs(samples.first ?? 1) < 0.01 && abs(samples.last ?? 1) < 0.01)
    }
}

@Test("Stop interrupts on hold entry once, before confirmed success; re-entry says Stop again")
func stopBeforeHold() {
    var policy = ExperienceVoicePolicy()
    _ = policy.update(.direction(.right, near: true), distance: 0.1, at: 0, isSpeaking: false)
    #expect(policy.update(.holding, distance: 0, at: 0.1, isSpeaking: true) == [.stop])
    #expect(policy.update(.holding, distance: 0, at: 0.2, isSpeaking: true) == nil)
    #expect(policy.update(.holding, distance: 0, at: 1.3, isSpeaking: false) == nil)
    #expect(policy.update(.arrived, distance: 0, at: 1.35, isSpeaking: false) == [.reached])
    #expect(policy.update(.arrived, distance: 0, at: 1.4, isSpeaking: false) == nil)
    _ = policy.update(.direction(.left, near: true), distance: 0.1, at: 2, isSpeaking: true)
    #expect(policy.update(.holding, distance: 0, at: 2.1, isSpeaking: true) == [.stop])
    #expect(policy.update(.paused, distance: .nan, at: 2.2, isSpeaking: true) == [.paused])
}

@Test("A brief tracking gap keeps the last spoken direction and rebases retreat")
func voiceTrackingGap() {
    var policy = ExperienceVoicePolicy()
    #expect(policy.update(.direction(.left, near: true), distance: 0.1,
                          at: 0, isSpeaking: false) == [.nearLeft])
    policy.beginTrackingGap()
    #expect(policy.update(.direction(.left, near: false), distance: 0.3,
                          at: 3, isSpeaking: false) == nil)
    #expect(policy.update(.direction(.left, near: false), distance: 0.31,
                          at: 3.1, isSpeaking: false) == nil)
    policy.beginTrackingGap()
    #expect(policy.update(.direction(.right, near: true), distance: 0.12,
                          at: 3.5, isSpeaking: true) == [.nowRight])
    policy.beginTrackingGap()
    #expect(policy.update(.holding, distance: 0, at: 3.9, isSpeaking: true) == [.stop])
    policy.beginTrackingGap()
    #expect(policy.update(.paused, distance: 0, at: 4.4, isSpeaking: true) == [.paused])
    #expect(policy.update(.direction(.right, near: true), distance: 0.12,
                          at: 4.8, isSpeaking: false) == [.nearRight])
}

@Test func panelDriftGetsTheNextFreeSpeechSlotOnlyWhileCurrent() {
    var warning = PanelDriftSpeechPolicy()
    #expect(warning.update("Aim right.", isSpeaking: true, at: 0) == .wait)
    #expect(warning.update(nil, isSpeaking: false, at: 0.1) == .guide)
    #expect(warning.update("Aim right.", isSpeaking: true, at: 0.2) == .wait)
    #expect(warning.update("Aim up.", isSpeaking: false, at: 0.3) == .speak("Aim up."))
    #expect(warning.update("Aim up.", isSpeaking: false, at: 0.4) == .guide)
    #expect(warning.update(nil, isSpeaking: false, at: 0.5) == .guide)
    #expect(warning.update("Aim left.", isSpeaking: false, at: 0.6) == .speak("Aim left."))
}

@Test("The same drift line isn't said again for five seconds, even if the warning comes and goes")
func panelDriftCooldown() {
    var warning = PanelDriftSpeechPolicy()
    #expect(warning.update("Aim left.", isSpeaking: false, at: 0) == .speak("Aim left."))
    #expect(warning.update(nil, isSpeaking: false, at: 1) == .guide)
    #expect(warning.update("Aim left.", isSpeaking: false, at: 2) == .guide)
    #expect(warning.update(nil, isSpeaking: false, at: 3) == .guide)
    #expect(warning.update("Aim left.", isSpeaking: false, at: 4.9) == .guide)
    // A new way to aim is said at once.
    #expect(warning.update("Aim up.", isSpeaking: false, at: 4.95) == .speak("Aim up."))
    #expect(warning.update(nil, isSpeaking: false, at: 6) == .guide)
    #expect(warning.update("Aim left.", isSpeaking: false, at: 6.5) == .speak("Aim left."))
    // Stopping the voice doesn't start the cooldown over.
    warning.endWarning()
    #expect(warning.update("Aim left.", isSpeaking: false, at: 7) == .guide)
}

/// Plays `VoiceGuidanceTurns` through a guided drift, at 30 frames a second. A
/// clip takes 0.6 s and a warning 2.5 s, and a turn starts at once.
private struct SpokenDrift {
    var turns = VoiceGuidanceTurns()
    var said: [String] = []
    private var speakingUntil = -1.0
    private var warningUntil: Double?

    mutating func frame(at time: Double, _ guidance: ExperienceVoiceGuidance = .direction(.right, near: false),
                        distance: Double = 0.5, drift: String?) {
        if let end = warningUntil, time >= end {
            warningUntil = nil
            turns.warningEnded()
        }
        switch turns.update(guidance, distance: distance, at: time, panelDriftWarning: drift,
                            isSpeaking: time < speakingUntil, sayingWarning: warningUntil != nil) {
        case nil: break
        case .cutWarning:
            warningUntil = nil
            speakingUntil = time
        case let .warning(text):
            said.append(text)
            warningUntil = time + 2.5
            speakingUntil = time + 2.5
        case let .cues(cues):
            said += cues.map(\.rawValue)
            warningUntil = nil
            speakingUntil = time + 0.6
        }
    }
}

private let aimLeft = "Panel near the edge. Aim your phone a little left."

@Test("A sustained drift says its line once between clips, then the finger's direction again, and directions carry on")
func sustainedDriftKeepsDirections() {
    var voice = SpokenDrift()
    for frame in 0...30 { voice.frame(at: Double(frame) / 30, drift: nil) }
    // The drift starts while "Move right" is still playing, and lasts 6 s.
    for frame in 31...210 { voice.frame(at: Double(frame) / 30, drift: aimLeft) }
    // The finger's direction changes during the drift: it's said at once.
    for frame in 211...240 {
        voice.frame(at: Double(frame) / 30, .direction(.up, near: false), drift: aimLeft)
    }
    #expect(voice.said == ["move_right", aimLeft, "move_right", "now_up"])
}

@Test("A drift warning flickering at the margin isn't said again and again")
func flickeringDriftSaysOneLine() {
    var voice = SpokenDrift()
    // On for 0.2 s, off for 0.2 s, for 4.8 s, the way it came and went with the
    // jitter at the margin before it held.
    for frame in 0...144 {
        let on = (frame / 6) % 2 == 0
        voice.frame(at: Double(frame) / 30, drift: on ? aimLeft : nil)
    }
    #expect(voice.said.filter { $0 == aimLeft }.count == 1)
    #expect(voice.said.first == aimLeft)
    #expect(voice.said.last == "move_right")
}

@Test("A drift line waits for the clip that's playing, and the hold's Stop cuts it")
func driftLineYieldsToTheClipAndTheHold() {
    var voice = SpokenDrift()
    voice.frame(at: 0, drift: nil)
    voice.frame(at: 0.1, drift: aimLeft)
    #expect(voice.said == ["move_right"])
    voice.frame(at: 0.6, drift: aimLeft)
    #expect(voice.said == ["move_right", aimLeft])
    voice.frame(at: 1, .holding, distance: 0, drift: aimLeft)
    #expect(voice.said == ["move_right", aimLeft, "stop"])
    // No drift line starts during the hold.
    voice.frame(at: 2, .holding, distance: 0, drift: aimLeft)
    #expect(voice.said == ["move_right", aimLeft, "stop"])
}

@Test("Once the voice starts over, as it does when the panel comes back after being out of view, the direction comes first")
func directionFirstAfterStartingOver() {
    var voice = SpokenDrift()
    voice.frame(at: 0, drift: nil)
    voice.turns.startOver()
    voice.frame(at: 3, drift: nil)
    #expect(voice.said == ["move_right", "move_right"])
}
