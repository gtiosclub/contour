//
//  PlanSpeaker.swift
//  ContourApp — throwaway multi-step demo, not for merging
//
//  Says which key is next, whether or not VoiceOver is on. `speak` returns only
//  once the sentence is finished, so the microphone never hears it.
//

import AVFoundation

/// A short sound in place of words. Made by Scripts/generate-earcons.py.
nonisolated enum Earcon: String, CaseIterable {
    /// The microphone is about to open.
    case listening = "earcon_listening"
    /// After "Ready.", once a scan can guide a cook time.
    case ready = "earcon_ready"
    /// Every so often while OpenAI works on a plan.
    case thinking = "earcon_thinking"

    var url: URL? { Bundle.main.url(forResource: rawValue, withExtension: "wav") }
}

protocol PlanSpeaking: AnyObject {
    func speak(_ text: String) async
    /// Plays `earcon` and returns once it's finished, like `speak`.
    func play(_ earcon: Earcon) async
    func stop()
}

extension PlanSpeaking {
    /// Test voices that only record sentences play nothing.
    func play(_ earcon: Earcon) async {}
}

final class PlanSpeaker: NSObject, PlanSpeaking, AVSpeechSynthesizerDelegate {
    private lazy var synthesizer: AVSpeechSynthesizer = {
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = self
        return synthesizer
    }()
    private var utterance: AVSpeechUtterance?
    private var finished: CheckedContinuation<Void, Never>?
    private var limit: Task<Void, Never>?
    private var players: [Earcon: AVAudioPlayer] = [:]
    private var sound: AVAudioPlayer?

    func speak(_ text: String) async {
        stop()
        guard !Task.isCancelled else { return }
        DebugTrace.log("say", ["text": text])
        // The default category goes silent with the ringer switch. This is the
        // microphone's setup too, so listening for next after this changes nothing.
        try? AppAudioSession.activate()
        let next = BestVoice.utterance(text)
        // Voice Speed applies on top of the chosen voice's default rate.
        let savedSpeed = UserDefaults.standard.string(forKey: FeedbackPreferenceKeys.voiceSpeed)
        let speed = savedSpeed.flatMap(GuidanceVoiceSpeed.init(rawValue:)) ?? .normal
        next.rate = AVSpeechUtteranceDefaultSpeechRate * speed.multiplier
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                finished = continuation
                utterance = next
                synthesizer.speak(next)
                // Speech can fail without calling back. Don't leave the plan waiting.
                limit = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(15))
                    guard !Task.isCancelled else { return }
                    DebugTrace.log("say.timeout", ["text": text])
                    self?.stop()
                }
            }
        } onCancel: {
            Task { @MainActor in self.stop() }
        }
        // Let the room go quiet before anything opens the microphone.
        try? await Task.sleep(for: .milliseconds(250))
    }

    /// On the same audio setup as speech, so it's heard where the words are.
    func play(_ earcon: Earcon) async {
        stop()
        guard !Task.isCancelled, let player = player(for: earcon) else { return }
        DebugTrace.log("earcon", ["name": earcon.rawValue])
        try? AppAudioSession.activate()
        sound = player
        player.currentTime = 0
        guard player.play() else {
            sound = nil
            return
        }
        // Checked like the guidance clips. Stop, or this work being cancelled,
        // cuts it off. None is longer than 0.4 s, so 2 s means it never finished.
        let end = ContinuousClock.now.advanced(by: .seconds(2))
        while sound === player, player.isPlaying, !Task.isCancelled, ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(20))
        }
        if sound === player {
            player.stop()
            sound = nil
        }
        guard !Task.isCancelled else { return }
        // The same quiet as after a sentence, so the ding is over before the
        // microphone opens, even on AirPods.
        try? await Task.sleep(for: .milliseconds(250))
    }

    func stop() {
        limit?.cancel()
        limit = nil
        if utterance != nil {
            DebugTrace.log("say.cut")
            synthesizer.stopSpeaking(at: .immediate)
        }
        utterance = nil
        finished?.resume()
        finished = nil
        sound?.stop()
        sound = nil
    }

    /// Loaded the first time it's played, then kept.
    private func player(for earcon: Earcon) -> AVAudioPlayer? {
        if let player = players[earcon] { return player }
        guard let url = earcon.url, let player = try? AVAudioPlayer(contentsOf: url), player.prepareToPlay() else {
            return nil
        }
        players[earcon] = player
        return player
    }

    // The sentence itself goes to the main actor, not its address: kept alive
    // until it's compared, a new sentence can't be made at the same address.
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        nonisolated(unsafe) let utterance = utterance
        Task { @MainActor in self.done(utterance) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        nonisolated(unsafe) let utterance = utterance
        Task { @MainActor in self.done(utterance) }
    }

    /// A late callback from a sentence that was cut off must not end the one after it.
    private func done(_ ended: AVSpeechUtterance) {
        guard ended === utterance else { return }
        limit?.cancel()
        limit = nil
        utterance = nil
        finished?.resume()
        finished = nil
    }
}
