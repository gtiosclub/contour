//
//  BestVoice.swift
//  ContourApp — Officers (integration)
//
//  The most natural English voice on the phone, for every sentence the app says
//  with AVSpeechSynthesizer. ContourFeedback plays recorded clips, not speech,
//  so it has nothing to pick.
//

import AVFoundation

/// One installed voice, as the picker sees it. Tests make these up.
nonisolated struct VoiceChoice: Equatable {
    var identifier: String
    var name: String
    var language: String
    var quality: AVSpeechSynthesisVoiceQuality
    var isNovelty = false
}

nonisolated extension VoiceChoice {
    init(_ voice: AVSpeechSynthesisVoice) {
        self.init(identifier: voice.identifier, name: voice.name, language: voice.language,
                  quality: voice.quality, isNovelty: voice.voiceTraits.contains(.isNoveltyVoice))
    }
}

enum BestVoice {
    /// The voices that sound most like a person, best first, when they're installed.
    nonisolated static let preferredNames = ["Ava", "Zoe", "Evan", "Nathan", "Joelle", "Noelle", "Samantha"]

    /// Premium, then Enhanced, then the rest; American English before other
    /// English; then the names above in order. Never a novelty voice like Bubbles.
    nonisolated static func pick(from voices: [VoiceChoice]) -> VoiceChoice? {
        voices.filter { $0.language.hasPrefix("en") && !$0.isNovelty }.min { rank($0) < rank($1) }
    }

    nonisolated private static func rank(_ voice: VoiceChoice) -> (Int, Int, Int) {
        let quality = switch voice.quality {
        case .premium: 0
        case .enhanced: 1
        default: 2
        }
        // "Ava" and "Ava (Premium)" are both Ava.
        let name = voice.name.split(separator: " ").first.map(String.init) ?? voice.name
        return (quality, voice.language == "en-US" ? 0 : 1, preferredNames.firstIndex(of: name) ?? preferredNames.count)
    }

    /// Picked once, and again when voices are downloaded or removed. With no
    /// Premium or Enhanced voice downloaded, this is the plain default one.
    /// Download one, like Ava (Premium), in Settings > Accessibility > Read & Speak >
    /// Voices > English. Before iOS 26 that section was Spoken Content. VoiceOver >
    /// Speech > Voice downloads them too.
    static var voice: AVSpeechSynthesisVoice? {
        if let picked { return picked.voice }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated { picked = nil }
            }
        }
        let best = pick(from: AVSpeechSynthesisVoice.speechVoices().map(VoiceChoice.init))
            .flatMap { AVSpeechSynthesisVoice(identifier: $0.identifier) }
            ?? AVSpeechSynthesisVoice(language: "en-US")
        picked = Picked(voice: best)
        return best
    }

    /// `text` in the best voice, at the natural rate.
    static func utterance(_ text: String) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        return utterance
    }

    /// A pick that found nothing is still a pick, so it isn't made again every sentence.
    private struct Picked { var voice: AVSpeechSynthesisVoice? }
    private static var picked: Picked?
    private static var observer: (any NSObjectProtocol)?
}
