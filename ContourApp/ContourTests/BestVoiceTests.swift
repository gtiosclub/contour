import AVFoundation
import Testing
@testable import ContourApp

@Suite("The app's own voice")
struct BestVoiceTests {
    private func voice(_ name: String, _ quality: AVSpeechSynthesisVoiceQuality, _ language: String = "en-US",
                       novelty: Bool = false) -> VoiceChoice {
        VoiceChoice(identifier: "test.\(language).\(name).\(quality.rawValue)", name: name, language: language,
                    quality: quality, isNovelty: novelty)
    }

    @Test("Premium Ava, over Enhanced, over the default voice")
    func qualityFirst() {
        let ava = voice("Ava", .premium)
        let zoe = voice("Zoe", .enhanced)
        let samantha = voice("Samantha", .default)
        #expect(BestVoice.pick(from: [samantha, zoe, ava]) == ava)
        #expect(BestVoice.pick(from: [samantha, zoe]) == zoe)
        #expect(BestVoice.pick(from: [samantha]) == samantha)
    }

    @Test("American English, then the preferred names in order, and never a novelty or another language")
    func thenLanguageAndName() {
        let serena = voice("Serena", .premium, "en-GB")
        let evan = voice("Evan", .premium)
        let zoe = voice("Zoe (Premium)", .premium)
        let unknown = voice("Tom", .premium)
        #expect(BestVoice.pick(from: [serena, evan]) == evan)
        #expect(BestVoice.pick(from: [unknown, evan, zoe]) == zoe)
        #expect(BestVoice.pick(from: [voice("Bubbles", .default, novelty: true), voice("Thomas", .premium, "fr-FR")]) == nil)
        #expect(BestVoice.pick(from: [voice("Bubbles", .default, novelty: true), serena]) == serena)
        #expect(BestVoice.pick(from: []) == nil)
    }

    @Test("Every earcon is bundled, short, soft, and starts and ends in silence", arguments: Earcon.allCases)
    func earcons(earcon: Earcon) throws {
        let file = try AVAudioFile(forReading: try #require(earcon.url))
        let duration = Double(file.length) / file.processingFormat.sampleRate
        #expect(duration > 0.02 && duration <= 0.4)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                 frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let channel = try #require(buffer.floatChannelData?[0])
        let samples = UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
        #expect(samples.allSatisfy { abs($0) <= 0.5 }, "Gentle, well below full scale")
        #expect(samples.contains { abs($0) > 0.1 }, "Audible")
        #expect(abs(samples.first ?? 1) < 0.01 && abs(samples.last ?? 1) < 0.01)
    }
}
