import ContourCore
import Foundation
import Testing
@testable import ContourFeedback

@MainActor
@Suite("Shared experience guidance")
struct LiveFeedbackIntegrationTests {
    private func state(_ distance: Double, dx: Double = 1, dy: Double = 0) -> GuidanceState {
        GuidanceState(timestamp: Date(), vector: GuidanceVector(
            direction: PanelVector(dx: dx, dy: dy), normalizedDistance: distance))
    }

    @Test("Direction locks an axis, then confirms an actual overshoot")
    func directionLock() {
        var policy = ExperienceDirectionInstruction()
        policy.update(state(0.5, dx: 0.8, dy: 0.6).vector!, at: 1)
        #expect(policy.voiceGuidance == .direction(.right, near: false))
        policy.update(state(0.5, dx: 0.2, dy: 0.98).vector!, at: 2)
        #expect(policy.voiceGuidance == .direction(.right, near: false))
        policy.update(state(0.5, dx: -0.2, dy: 0.98).vector!, at: 3)
        #expect(policy.voiceGuidance == .direction(.right, near: false))
        policy.update(state(0.5, dx: -0.2, dy: 0.98).vector!, at: 3.13)
        #expect(policy.voiceGuidance == .direction(.left, near: false))
    }

    @Test("A little outside the smallest arrival zone still gets a direction")
    func deadZoneAtTheOval() {
        // 0.015 panel units right of a key with the floor-sized zone, divided by
        // the panel diagonal the way MockGuidance reports it.
        var policy = ExperienceDirectionInstruction()
        policy.update(state(0.016 / 2.0.squareRoot(), dx: 1, dy: 0).vector!, at: 1)
        #expect(policy.voiceGuidance == .direction(.right, near: true))

        // Inside it there's nothing left to correct on either axis.
        var inside = ExperienceDirectionInstruction()
        inside.update(state(0.009, dx: 1, dy: 0).vector!, at: 1)
        #expect(inside.voiceGuidance == .slowly)
    }

    @Test("Zero distance alone does not invent arrival")
    func zeroDistance() async {
        let engine = LiveFeedbackEngine()
        engine.setChannels(audio: false, voice: false, haptics: false)
        await engine.present(state(0))
        #expect(!engine.didReachTarget)
        #expect(engine.instructionText == "Stop. Hold here.")
        await engine.present(.outcome(.arrived, at: Date()))
        #expect(engine.didReachTarget)
        await engine.present(.outcome(.arrived, at: Date()))
        #expect(engine.didReachTarget)
        await engine.present(state(0.4))
        #expect(!engine.didReachTarget)
        engine.stop()
    }

    @Test("Arrival can skip saying Target reached and still confirm it", arguments: [true, false])
    func quietArrival(speaks: Bool) async {
        let engine = LiveFeedbackEngine()
        engine.setChannels(audio: false, voice: true, haptics: false)
        engine.speaksArrival = speaks
        await engine.present(.outcome(.arrived, at: Date()))
        #expect(engine.didReachTarget)
        // Whether the voice tried to start, even on a machine that can't play it.
        #expect((engine.voice.isRunning || engine.voice.lastError != nil) == speaks)
        engine.stop()
    }

    @Test("A drift warning shows under the finger's direction while guiding, never over the arrival hold")
    func driftWarningYieldsToHold() async {
        let engine = LiveFeedbackEngine()
        engine.setChannels(audio: false, voice: false, haptics: false)
        let drift = "Panel near the edge. Aim your phone a little left."
        await engine.present(state(0.4), panelDriftWarning: drift)
        #expect(engine.instructionText == "Move right.\n" + drift)
        await engine.present(state(0.4), panelDriftWarning: nil)
        #expect(engine.instructionText == "Move right.")
        await engine.present(state(0), panelDriftWarning: drift)
        #expect(engine.instructionText == "Stop. Hold here.")
        engine.stop()
    }

    @Test("The beat keeps going while the panel drifts")
    func driftKeepsTheBeat() async throws {
        var beats = 0
        let haptics = HapticsExperienceEngine(onPulse: { beats += 1 })
        let engine = LiveFeedbackEngine(haptics: haptics)
        engine.setChannels(audio: false, voice: false, haptics: true)
        let drift = "Panel near the edge. Aim your phone a little left."
        // 2.8 beats a second at this distance.
        await engine.present(state(0.6), panelDriftWarning: drift)
        #expect(haptics.isRunning && haptics.mode == .pulsed)
        try await Task.sleep(for: .milliseconds(30))
        let before = beats
        #expect(before > 0)
        // A frame every 100 ms, as tracking sends them, all drifting.
        for _ in 0..<8 {
            try await Task.sleep(for: .milliseconds(100))
            await engine.present(state(0.6), panelDriftWarning: drift)
        }
        #expect(haptics.isRunning && beats > before)
        engine.stop()
    }

    @Test("An out-of-view warning replaces Guidance paused, once per change")
    func lossWarning() async {
        let engine = LiveFeedbackEngine()
        engine.setChannels(audio: false, voice: false, haptics: false)
        await engine.present(.outcome(.lostTracking, at: Date()))
        #expect(engine.instructionText == "Guidance paused.")
        let lost = "Panel out of view. Aim your phone right."
        await engine.present(.outcome(.lostTracking, at: Date()), panelDriftWarning: nil, panelLossWarning: lost)
        #expect(engine.instructionText == lost)
        await engine.present(state(0.4))
        #expect(engine.instructionText != lost)
        engine.stop()
    }

    @Test("Missing or invalid guidance resets arrival and direction; stop is repeatable")
    func reset() async {
        let engine = LiveFeedbackEngine()
        engine.setChannels(audio: false, voice: false, haptics: false)
        await engine.present(.outcome(.arrived, at: Date()))
        await engine.present(GuidanceState(timestamp: Date(), vector: nil))
        #expect(!engine.didReachTarget)
        await engine.present(state(.nan))
        #expect(engine.instructionText == "Guidance paused.")
        engine.stop()
        engine.stop()
        #expect(!engine.audio.isRunning && !engine.voice.isRunning && !engine.haptics.isRunning)
        #expect(engine.instructionText == "Press Start to begin.")
    }

    @Test("Guidance drives shared beats and stop cancels them before restart")
    func playbackLifecycle() async throws {
        var beats = 0
        let haptics = HapticsExperienceEngine(onPulse: { beats += 1 })
        let engine = LiveFeedbackEngine(haptics: haptics)
        engine.setChannels(audio: false, voice: false, haptics: true)
        await engine.present(state(0.8))
        #expect(haptics.isRunning && haptics.mode == .pulsed)
        // Yield to the shared scheduler; its first beat is immediate.
        try await Task.sleep(for: .milliseconds(30))
        #expect(beats > 0)
        await engine.present(state(0.2))
        #expect(haptics.mode == .continuous && haptics.continuousPlayerActive)
        engine.setChannels(audio: false, voice: false, haptics: false)
        #expect(!haptics.isRunning)
        engine.setChannels(audio: false, voice: false, haptics: true)
        #expect(haptics.isRunning)
        engine.stop()
        let stoppedBeats = beats
        try await Task.sleep(for: .milliseconds(30))
        #expect(beats == stoppedBeats && !haptics.isRunning)
        // Changing settings after stop must not revive the previous guidance.
        engine.setChannels(audio: false, voice: false, haptics: true)
        #expect(!haptics.isRunning)
        await engine.present(state(0.8))
        #expect(haptics.isRunning && haptics.mode == .pulsed)
        await engine.present(GuidanceState(timestamp: Date(), vector: nil))
        #expect(!haptics.isRunning)
    }

    @Test("Channel settings are independent and intensity is clamped")
    func settings() {
        let engine = LiveFeedbackEngine()
        engine.setChannels(audio: false, voice: true, haptics: false, intensity: 2)
        #expect(!engine.audioEnabled && engine.voiceEnabled && !engine.hapticsEnabled)
        #expect(engine.haptics.overallIntensity == 1)
        engine.setChannels(audio: true, voice: false, haptics: true, intensity: -1)
        #expect(engine.audioEnabled && !engine.voiceEnabled && engine.hapticsEnabled)
        #expect(engine.haptics.overallIntensity == 0)
        engine.stop()
    }
}
