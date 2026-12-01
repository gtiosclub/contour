//
//  PlanWalkTests.swift
//  ContourTests
//
//  Throwaway multi-step demo: walking a plan through CameraLaunchModel with a fake
//  microphone, a fake voice and scripted fingers. Nothing here proves the real
//  microphone, speech or tracking.
//

import ContourCore
import ContourFeedback
import ContourMocks
import Foundation
import Observation
import Testing
import Tracking
@testable import ContourApp

/// A panel with every key a plan needs. Fresh ids on every call, like a real scan.
private func panel(timeCook: Bool = true, digits: String = "1234567890") -> SurfaceMap {
    var labels = digits.map(String.init) + ["Start/Pause", "Add 30 Sec"]
    if timeCook { labels.append("Time Cook") }
    return SurfaceMap(buttons: labels.enumerated().map { i, label in
        SurfaceMap.Button(label: label, bounds: PanelRect(x: Double(i % 4) * 0.25, y: Double(i / 4) * 0.25,
                                                          width: 0.2, height: 0.2), confidence: 1)
    }, confidence: 1)
}

/// The Demo Day microwave: no Time Cook, and a quick tap on a number doesn't cook.
/// `sign` is the one label that shows it.
private func newPanel(sign: String? = "Sound", extra: [String] = []) -> SurfaceMap {
    let labels = Array("1234567890").map(String.init) + ["Stop", "Start", "Popcorn"] + (sign.map { [$0] } ?? []) + extra
    return SurfaceMap(buttons: labels.enumerated().map { i, label in
        SurfaceMap.Button(label: label, bounds: PanelRect(x: Double(i % 4) * 0.25, y: Double(i / 4) * 0.25,
                                                          width: 0.2, height: 0.2), confidence: 1)
    }, confidence: 1)
}

/// Each `frames()` puts the finger on the key `target` names, long enough to hold.
private final class FingerOnTheKey: TrackingSource, @unchecked Sendable {
    private let lock = NSLock()
    private var streams = 0
    private let target: @MainActor () -> PanelPoint?
    init(target: @escaping @MainActor () -> PanelPoint?) { self.target = target }

    var streamCount: Int { lock.withLock { streams } }

    func frames() -> AsyncStream<TrackingFrame> {
        lock.withLock { streams += 1 }
        let target = target
        return AsyncStream { continuation in
            Task { @MainActor in
                for _ in 0..<14 {
                    continuation.yield(TrackingFrame(timestamp: Date(), fingertip: target(),
                        panel: PanelPose(column0: SIMD4(1,0,0,0), column1: SIMD4(0,1,0,0),
                            column2: SIMD4(0,0,1,0), column3: SIMD4(0,0,0,1), confidence: 1), trackingQuality: .good))
                }
                continuation.finish()
            }
        }
    }
}

/// Never arrives and never ends, like a phone that can't see the finger.
private struct NoFingertipEver: TrackingSource {
    func frames() -> AsyncStream<TrackingFrame> {
        AsyncStream { continuation in
            for _ in 0..<4 {
                continuation.yield(TrackingFrame(timestamp: Date(), fingertip: nil,
                    panel: PanelPose(column0: SIMD4(1,0,0,0), column1: SIMD4(0,1,0,0),
                        column2: SIMD4(0,0,1,0), column3: SIMD4(0,0,0,1), confidence: 1), trackingQuality: .degraded))
            }
        }
    }
}

/// Lost frames that never end, like a phone pointed away from the panel. One
/// lost frame alone is ridden out, so they keep coming.
private struct PanelLostForever: TrackingSource {
    func frames() -> AsyncStream<TrackingFrame> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                while !Task.isCancelled {
                    continuation.yield(.lost(at: Date()))
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// A tracker that can't register the scanned panel, so every frame is lost.
private actor UnusablePanel: GuidanceTrackingSession {
    func use(_ reference: PanelReference) {}
    func stop() {}
    func registrationError() -> PanelTrackingError? { .registrationFailed }
    func hybridStatus() -> HybridTrackingDiagnostics? { nil }
    nonisolated func frames() -> AsyncStream<TrackingFrame> { PanelLostForever().frames() }
}

/// Lost frames, each keeping tracking busy for 0.3 s in a way cancelling can't
/// cut short, like a frame already being processed on a phone under load.
private actor BusyLostSession: GuidanceTrackingSession {
    func use(_ reference: PanelReference) {}
    func stop() {}
    func registrationError() async -> PanelTrackingError? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { continuation.resume() }
        }
        return nil
    }
    func hybridStatus() -> HybridTrackingDiagnostics? { nil }
    nonisolated func frames() -> AsyncStream<TrackingFrame> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                while !Task.isCancelled {
                    continuation.yield(.lost(at: Date()))
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Frames the test sends one at a time, for one key's guidance.
private final class SentFrames: TrackingSource, @unchecked Sendable {
    private let pair = AsyncStream<TrackingFrame>.makeStream()
    func frames() -> AsyncStream<TrackingFrame> { pair.stream }
    func send(_ frame: TrackingFrame) { pair.continuation.yield(frame) }
    /// Lost for longer than guidance rides out, so the panel counts as lost:
    /// these pipelines' clock moves 100 ms a frame, and 300 ms are ridden out.
    func sendLoss() {
        for _ in 0..<5 { send(.lost(at: Date())) }
    }
    func send(fingertip: PanelPoint?) {
        send(TrackingFrame(timestamp: Date(), fingertip: fingertip,
            panel: PanelPose(column0: SIMD4(1,0,0,0), column1: SIMD4(0,1,0,0),
                column2: SIMD4(0,0,1,0), column3: SIMD4(0,0,0,1), confidence: 1), trackingQuality: .good))
    }
}

/// No fingertip ever, like `NoFingertipEver`, and counts each time tracking is
/// told to stop, which makes the real tracker register the panel again.
private actor StopCountingSession: GuidanceTrackingSession {
    private(set) var stops = 0
    func use(_ reference: PanelReference) {}
    func stop() { stops += 1 }
    func registrationError() -> PanelTrackingError? { nil }
    func hybridStatus() -> HybridTrackingDiagnostics? { nil }
    nonisolated func frames() -> AsyncStream<TrackingFrame> { NoFingertipEver().frames() }
}

/// Records what's said, and when it finished relative to the microphone.
private final class FakeSpeaker: PlanSpeaking {
    var log: [String] = []
    var stops = 0
    /// Sentences starting with this take long enough to tap Next during.
    var slow: String?
    /// A sentence starting with this isn't finished until `finish()`, or until
    /// it's cut off by `stop()` like the real one.
    var held: String?
    private var holding: CheckedContinuation<Void, Never>?
    var isHolding: Bool { holding != nil }
    var spoken: [String] { log.filter { !$0.hasPrefix("[") } }
    /// When the last sentence finished.
    private(set) var finishedAt = ContinuousClock.now

    func speak(_ text: String) async {
        log.append(text)
        if let held, text.hasPrefix(held) {
            await withCheckedContinuation { holding = $0 }
        } else {
            // A real sentence takes a while. The model must wait for all of it.
            try? await Task.sleep(for: .milliseconds(slow.map { text.hasPrefix($0) } == true ? 300 : 5))
        }
        log.append("[finished]")
        finishedAt = .now
    }

    func finish() {
        holding?.resume()
        holding = nil
    }

    func stop() {
        stops += 1
        finish()
    }
}

@MainActor
@Suite("Walking a plan")
struct PlanWalkTests {
    private func pipeline(map: SurfaceMap, tracking: any TrackingSource) -> ContourPipeline {
        let epoch = ContinuousClock.now
        var tick = 0
        return ContourPipeline(surfaceUnderstanding: MockSurfaceUnderstanding(map: map), tracking: tracking,
            feedback: PrintingFeedbackEngine(isPrinting: false), liveComponents: [], guidanceNow: {
                defer { tick += 1 }
                return epoch.advanced(by: .milliseconds(tick * 100))
            })
    }

    /// A model with a scanned panel. `say` is what the user asks for, and
    /// `next` answers each time the model listens for "next". Reminders are off
    /// unless a test asks for them.
    private func scanned(say: String = "cook for a minute and a half", map: SurfaceMap = panel(),
                         tracking: (any TrackingSource)? = nil, speaker: FakeSpeaker,
                         next: @escaping @MainActor () async throws -> Bool = { true },
                         reminderDelay: Duration = .seconds(60), numbersFirst: Bool? = false)
        async -> (model: CameraLaunchModel, finger: FingerOnTheKey) {
        // The finger follows the plan: whichever key the model is on right now.
        var read: (() -> PanelPoint?)?
        let finger = FingerOnTheKey { read?() }
        let model = CameraLaunchModel(camera: CameraService(), pipeline: pipeline(map: map, tracking: tracking ?? finger),
            listen: { map in VoiceRequest.Heard(text: say, button: ButtonLookup.button(for: say, in: map)) },
            listenForNext: next, speaker: speaker, numbersFirst: { numbersFirst }, reminderDelay: reminderDelay)
        read = { [weak model] in
            guard let model, let plan = model.plan else { return nil }
            return plan.steps[model.planIndex].button.bounds.center
        }
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        // What the scan said isn't part of the plan.
        speaker.log.removeAll()
        return (model, finger)
    }

    private func until(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    private static let hangs: @MainActor () async throws -> Bool = {
        try await Task.sleep(for: .seconds(60))
        return false
    }

    @Test("Time Cook, 1, 3, 0, Start, one key at a time, saying each one")
    func walksEveryKey() async {
        let speaker = FakeSpeaker()
        let (model, finger) = await scanned(speaker: speaker)
        model.sayAButton()
        await model.waitForWork()
        #expect(speaker.spoken == [
            "Minute and a half: Time Cook, 1, 3, 0, Start.",
            "Press it, then say next.",
            "Now 1.", "Press it.",
            "Now 3.", "Press it.",
            "Now 0.", "Press it.",
            "Now Start.", "Press Start. Done.",
        ])
        #expect(finger.streamCount == 5)
        #expect(model.plan == nil)
        #expect(!model.busy && !model.listening && !model.guiding)
        #expect(model.status == "Press Start. Done.")
    }

    @Test("The same button twice in a row is guided twice")
    func repeatedDigit() async {
        let speaker = FakeSpeaker()
        let (model, finger) = await scanned(say: "2 minutes", speaker: speaker)
        model.sayAButton()
        await model.waitForWork()
        #expect(finger.streamCount == 5)
        #expect(speaker.spoken.filter { $0 == "Now 0." }.count == 2)
        #expect(model.status == "Press Start. Done.")
    }

    @Test("The microphone opens only after the app has finished talking")
    func speechFinishesBeforeTheMicrophone() async {
        let speaker = FakeSpeaker()
        let (model, _) = await scanned(speaker: speaker, next: { speaker.log.append("[mic]"); return true })
        model.sayAButton()
        await model.waitForWork()
        let mic = speaker.log.indices.filter { speaker.log[$0] == "[mic]" }
        #expect(mic.count == 4)
        for index in mic {
            #expect(speaker.log[index - 1] == "[finished]")
            #expect(speaker.log[index - 2].hasPrefix("Press it"))
        }
    }

    @Test("After the first key's line, which ends on next, the microphone waits out its echo")
    func waitsOutTheEchoOfNext() async {
        let speaker = FakeSpeaker()
        var waits: [Duration] = []
        let (model, _) = await scanned(speaker: speaker, next: {
            waits.append(speaker.finishedAt.duration(to: .now))
            return true
        })
        model.sayAButton()
        await model.waitForWork()
        #expect(waits.count == 4)
        #expect(waits.first.map { $0 >= CameraLaunchModel.echoOfNext } == true)
    }

    @Test("Not hearing next means waiting, not moving on")
    func waitsForNext() async {
        let speaker = FakeSpeaker()
        var answers = [false, false, true]
        let (model, _) = await scanned(say: "30 seconds", speaker: speaker, next: {
            answers.isEmpty ? try await Self.hangs() : answers.removeFirst()
        })
        model.sayAButton()
        await until { model.planIndex == 1 && model.listening }
        #expect(answers.isEmpty)
        #expect(model.planProgress == "Step 2 of 4: 3")
        model.stop()
        await model.waitForWork()
    }

    @Test("The Next button works during guidance, when arrival never triggers")
    func nextDuringGuidance() async {
        let speaker = FakeSpeaker()
        let (model, _) = await scanned(tracking: NoFingertipEver(), speaker: speaker)
        model.sayAButton()
        await until { model.guiding && model.planIndex == 0 }
        model.next()
        #expect(model.planProgress == "Step 2 of 5: 1")
        await until { model.guiding && model.planIndex == 1 }
        #expect(speaker.spoken.contains("Now 1."))
        #expect(model.displayStatus.hasPrefix("Step 2 of 5: 1. "))
        #expect(model.busy)
        model.stop()
        await model.waitForWork()
    }

    @Test("The Next button keeps tracking the panel, and Stop ends it")
    func nextKeepsTracking() async {
        let speaker = FakeSpeaker()
        let session = StopCountingSession()
        let (model, _) = await scanned(tracking: session, speaker: speaker)
        model.sayAButton()
        await until { model.guiding && model.planIndex == 0 }
        let stops = await session.stops
        model.next()
        await until { model.guiding && model.planIndex == 1 }
        #expect(await session.stops == stops)
        model.stop()
        await model.waitForWork()
        #expect(await session.stops > stops)
    }

    @Test("Pause closes confirmation listening and Resume waits at the same step")
    func pauseWhileWaitingForConfirmation() async {
        let (model, finger) = await scanned(speaker: FakeSpeaker(), next: Self.hangs)
        model.sayAButton()
        await until { model.listening && model.canMoveOn }
        #expect(finger.streamCount == 1)

        model.pauseGuidance()
        await model.waitForWork()
        #expect(model.isPaused)
        #expect(!model.listening)
        model.next()
        #expect(model.planIndex == 0)

        model.resumeGuidance()
        await until { model.listening && model.canMoveOn }
        #expect(model.planIndex == 0)
        #expect(finger.streamCount == 1)

        model.next()
        await until { model.listening && model.canMoveOn && model.planIndex == 1 }
        #expect(finger.streamCount == 2)
        model.stop()
        await model.waitForWork()
    }

    @Test("The Next button works while listening for next")
    func nextWhileListening() async {
        let speaker = FakeSpeaker()
        let (model, _) = await scanned(speaker: speaker, next: Self.hangs)
        model.sayAButton()
        await until { model.listening && model.planIndex == 0 }
        model.next()
        await until { model.listening && model.planIndex == 1 }
        #expect(Array(speaker.spoken.suffix(2)) == ["Now 1.", "Press it."])
        model.stop()
        await model.waitForWork()
    }

    @Test("Two quick taps on Next move on one key, and that key is said")
    func twoQuickNexts() async {
        let speaker = FakeSpeaker()
        let (model, _) = await scanned(speaker: speaker, next: Self.hangs)
        model.sayAButton()
        await until { model.listening && model.planIndex == 0 }
        model.next(); model.next()
        await until { model.listening }
        #expect(model.planProgress == "Step 2 of 5: 1")
        #expect(speaker.spoken.contains("Now 1."))
        model.stop()
        await model.waitForWork()
    }

    @Test("Next while the plan is read back skips nothing")
    func nextDuringReadBack() async {
        let speaker = FakeSpeaker()
        speaker.slow = "Minute and a half"
        let (model, _) = await scanned(tracking: NoFingertipEver(), speaker: speaker)
        model.sayAButton()
        await until { model.status.hasPrefix("Minute and a half") }
        #expect(!model.canMoveOn, "The Next button is off")
        model.next()
        await until { model.guiding }
        #expect(model.planProgress == "Step 1 of 5: Time Cook")
        // The read-back named the first key, so its guidance starts straight after.
        #expect(speaker.spoken == ["Minute and a half: Time Cook, 1, 3, 0, Start."])
        model.stop()
        await model.waitForWork()
    }

    @Test("The Next button on the last key ends the plan")
    func nextOnTheLastKey() async {
        let speaker = FakeSpeaker()
        let (model, _) = await scanned(say: "30 seconds", tracking: NoFingertipEver(), speaker: speaker)
        model.sayAButton()
        await until { model.guiding }
        // A tap only counts once that key's guidance has started.
        for step in 1...3 {
            model.next()
            await until { model.guiding && model.planIndex == step }
        }
        #expect(model.planProgress == "Step 4 of 4: Start")
        #expect(model.canMoveOn, "The Next button is on while the last key is guided")
        model.next()
        #expect(model.plan == nil)
        await model.waitForWork()
        #expect(model.status == "That was the last key.")
        #expect(!model.busy && !model.guiding)
    }

    @Test("Next as soon as a key is reached, before anything is said, guides the following key")
    func nextOnceReached() async {
        let speaker = FakeSpeaker()
        let (model, finger) = await scanned(speaker: speaker, next: Self.hangs)
        nextWhenGuidanceEnds(model)
        model.sayAButton()
        await until { model.listening && model.planIndex == 1 }
        #expect(!speaker.spoken.contains("Press it, then say next."))
        #expect(speaker.spoken.contains("Now 1."))
        #expect(speaker.spoken.last == "Press it.")
        #expect(finger.streamCount == 2)
        model.stop()
        await model.waitForWork()
    }

    @Test("Next while the key is being named cuts it off and guides the following key")
    func nextWhileNamingTheKey() async {
        let speaker = FakeSpeaker()
        speaker.held = "Press it, then"
        let (model, finger) = await scanned(speaker: speaker, next: Self.hangs)
        model.sayAButton()
        await until { speaker.isHolding }
        #expect(model.status == "Press Time Cook. Listening to move on.")
        #expect(model.canMoveOn, "The Next button is on")
        let stops = speaker.stops
        model.next()
        #expect(!model.canMoveOn, "A second tap waits for the following key")
        #expect(speaker.stops > stops)
        await until { model.listening && model.planIndex == 1 }
        #expect(Array(speaker.spoken.suffix(2)) == ["Now 1.", "Press it."])
        #expect(finger.streamCount == 2)
        #expect(model.canMoveOn)
        model.stop()
        await model.waitForWork()
    }

    @Test("While the following key is announced, Next is off and a tap skips nothing")
    func nextWhileAnnouncingTheStep() async {
        let speaker = FakeSpeaker()
        speaker.held = "Now 1"
        // "next" is heard once, after the first key.
        var answers = [true]
        let (model, finger) = await scanned(speaker: speaker, next: {
            answers.isEmpty ? try await Self.hangs() : answers.removeFirst()
        })
        model.sayAButton()
        await until { speaker.isHolding }
        #expect(model.status == "Step 2 of 5: 1")
        #expect(!model.canMoveOn, "The Next button is off")
        model.next()
        #expect(model.plan != nil && model.planIndex == 1)
        speaker.finish()
        await until { model.listening && model.planIndex == 1 }
        #expect(model.canMoveOn)
        #expect(speaker.spoken.last == "Press it.")
        #expect(!speaker.spoken.contains("Now 3."))
        #expect(finger.streamCount == 2)
        model.stop()
        await model.waitForWork()
    }

    @Test("Once the last key is reached, Next is off and doesn't cut off what to do")
    func nextAfterTheLastKey() async {
        let speaker = FakeSpeaker()
        speaker.held = "Press Start"
        let (model, _) = await scanned(say: "30 seconds", speaker: speaker)
        model.sayAButton()
        await until { speaker.isHolding }
        #expect(model.status == "Press Start. Done.")
        #expect(!model.canMoveOn, "The Next button is off")
        let stops = speaker.stops
        model.next()
        #expect(speaker.stops == stops && model.plan != nil)
        speaker.finish()
        await model.waitForWork()
        #expect(model.status == "Press Start. Done.")
        #expect(!speaker.spoken.contains("That was the last key."))
        #expect(model.plan == nil && !model.canMoveOn)
    }

    @Test("Stop and choosing a button turn the Next button off", arguments: [false, true])
    func stopTurnsNextOff(choosing: Bool) async throws {
        let speaker = FakeSpeaker()
        let (model, _) = await scanned(speaker: speaker, next: Self.hangs)
        model.sayAButton()
        await until { model.listening }
        #expect(model.canMoveOn)
        if choosing {
            model.choose(try #require(model.map?.button(labelled: "Add 30 Sec")))
        } else {
            model.stop()
        }
        #expect(!model.canMoveOn)
        await model.waitForWork()
        #expect(!model.canMoveOn && model.plan == nil)
    }

    @Test("Stop ends the whole plan", arguments: [true, false])
    func stopEndsThePlan(whileListening: Bool) async {
        let speaker = FakeSpeaker()
        let (model, _) = await scanned(tracking: whileListening ? nil : NoFingertipEver(), speaker: speaker,
                                       next: Self.hangs)
        model.sayAButton()
        await until { whileListening ? model.listening : model.guiding }
        let said = speaker.spoken.count
        let stops = speaker.stops
        model.stop()
        #expect(model.plan == nil && model.planProgress == nil)
        #expect(speaker.stops > stops)
        await model.waitForWork()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(speaker.spoken.count == said)
        #expect(!model.busy && !model.listening && !model.guiding)
        #expect(model.status.hasPrefix("Stopped"))
        model.next()
        #expect(!model.busy)
    }

    @Test("Stop after a key is reached is said, and says what still works")
    func stopAfterArrivalIsSaid() async {
        let speaker = FakeSpeaker()
        let (model, _) = await scanned(speaker: speaker, next: Self.hangs)
        model.sayAButton()
        await until { model.listening && model.plan != nil }
        #expect(model.pipeline.guidanceArrived, "Arrival stands until the plan's work unwinds")
        model.stop(aloud: true)
        // What the screen checks before VoiceOver reads a new status.
        #expect(!model.listening && !model.speaksOwnStatus && !model.status.hasPrefix("Reached "))
        await model.waitForWork()
        #expect(speaker.spoken.last == "Stopped.")
        #expect(model.status == speaker.spoken.last && model.hasSelectionContent)
    }

    @Test("A rescan ends the plan, and the old ids are never guided to")
    func rescanEndsThePlan() async throws {
        let speaker = FakeSpeaker()
        let (model, finger) = await scanned(speaker: speaker, next: Self.hangs)
        model.sayAButton()
        await until { model.listening }
        let streams = finger.streamCount
        model.scan()
        #expect(model.plan == nil)
        await model.waitForWork()
        #expect(!model.busy && model.plan == nil)
        #expect(finger.streamCount == streams)
        #expect(model.status == "Ready.")
    }

    @Test("A panel replaced behind the plan's back ends it")
    func replacedPanelEndsThePlan() async throws {
        let speaker = FakeSpeaker()
        let (model, finger) = await scanned(speaker: speaker, next: Self.hangs)
        model.sayAButton()
        await until { model.listening }
        _ = try await model.pipeline.detectPanel(in: PanelPhoto(data: Data(),
            pixelSize: PixelSize(width: 100, height: 100), timestamp: Date()))
        let streams = finger.streamCount
        // The screen hasn't told the model yet. Moving on must not use the old map.
        model.next()
        await until { model.plan == nil }
        await model.waitForWork()
        #expect(finger.streamCount == streams)
        #expect(!model.busy)

        model.referenceChanged()
        #expect(model.plan == nil)
    }

    @Test("Going to the background ends the plan")
    func backgroundEndsThePlan() async {
        let speaker = FakeSpeaker()
        let (model, _) = await scanned(speaker: speaker, next: Self.hangs)
        model.sayAButton()
        await until { model.listening }
        await model.setActive(false).value
        #expect(model.plan == nil && !model.busy && !model.listening)
    }

    @Test("Choosing a button on screen ends the plan")
    func chooseEndsThePlan() async throws {
        let speaker = FakeSpeaker()
        let (model, _) = await scanned(speaker: speaker, next: Self.hangs)
        model.sayAButton()
        await until { model.listening }
        model.choose(try #require(model.map?.button(labelled: "Add 30 Sec")))
        #expect(model.plan == nil)
        await model.waitForWork()
        #expect(model.status == "Reached Add 30 Sec." || model.status.contains("Guidance ended"))
        #expect(!model.busy)
    }

    @Test("A missing digit guides nowhere and says which key")
    func missingDigit() async {
        let speaker = FakeSpeaker()
        let (model, finger) = await scanned(map: panel(digits: "124567890"), speaker: speaker)
        model.sayAButton()
        await model.waitForWork()
        #expect(finger.streamCount == 0)
        #expect(model.plan == nil && !model.busy)
        #expect(model.status == "I can't find 3. Scan again.")
        #expect(speaker.spoken == [model.status])
    }

    @Test("No Time Cook: no number is guided, since one pressed first can start cooking, and it says to scan again")
    func noTimeCook() async {
        let speaker = FakeSpeaker()
        let (model, finger) = await scanned(map: panel(timeCook: false), speaker: speaker, next: Self.hangs)
        model.sayAButton()
        await model.waitForWork()
        #expect(finger.streamCount == 0)
        #expect(model.plan == nil && !model.busy)
        #expect(model.status == CookTimePlan.noClearKey(for: ["Time Cook"]))
        #expect(model.status.hasSuffix("Scan again."))
        #expect(speaker.spoken == [model.status])
    }

    @Test("No Time Cook, but Sound on the panel: 1, 3, 0, Start, tapping each number")
    func numbersFirst() async {
        let speaker = FakeSpeaker()
        let (model, finger) = await scanned(map: newPanel(), speaker: speaker)
        #expect(model.status == "Ready.")
        model.sayAButton()
        await model.waitForWork()
        #expect(speaker.spoken == [
            "Minute and a half: 1, 3, 0, Start.",
            "Tap it, then say next.",
            "Now 3.", "Tap it.",
            "Now 0.", "Tap it.",
            "Now Start.", "Press Start. Done.",
        ])
        #expect(finger.streamCount == 4)
        #expect(model.plan == nil)
    }

    @Test("Numbers first: the screen counts four steps and says to tap the number")
    func numbersFirstOnScreen() async {
        let speaker = FakeSpeaker()
        let (model, _) = await scanned(map: newPanel(), speaker: speaker, next: Self.hangs)
        model.sayAButton()
        await until { model.listening && model.planIndex == 0 && model.canMoveOn }
        #expect(model.planProgress == "Step 1 of 4: 1")
        #expect(model.status == "Tap 1. Listening to move on.")
        model.stop()
        await model.waitForWork()
    }

    @Test("The override guides digits and Start when the scan reads Magic Chef labels")
    func numbersFirstSwitch() async {
        let speaker = FakeSpeaker()
        let (model, finger) = await scanned(map: panel(timeCook: false), speaker: speaker, numbersFirst: true)
        model.sayAButton()
        await model.waitForWork()
        #expect(speaker.spoken.first == "Minute and a half: 1, 3, 0, Start.")
        #expect(finger.streamCount == 4)

        let refused = FakeSpeaker()
        let (magicChef, untouched) = await scanned(map: panel(timeCook: false), speaker: refused, numbersFirst: nil)
        magicChef.sayAButton()
        await magicChef.waitForWork()
        #expect(untouched.streamCount == 0)
        #expect(refused.spoken == [CookTimePlan.noClearKey(for: ["Time Cook"])])
    }

    @Test("No Time Cook and nothing to show a number is safe: no number is guided, and it says why")
    func numbersFirstWithoutASign() async {
        let speaker = FakeSpeaker()
        let (model, finger) = await scanned(map: newPanel(sign: nil), speaker: speaker, next: Self.hangs)
        #expect(model.status == "Missing Time Cook. Scan again.")
        model.sayAButton()
        await model.waitForWork()
        #expect(finger.streamCount == 0)
        #expect(model.plan == nil && !model.busy)
        #expect(speaker.spoken == [CookTimePlan.noTimeCookKey])
    }

    @Test("The microphone failing doesn't end the plan, is said once out loud, and Next still works")
    func listeningFails() async {
        let speaker = FakeSpeaker()
        var tries = 0
        let (model, _) = await scanned(speaker: speaker, next: {
            tries += 1
            throw NSError(domain: "VoiceTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "No microphone."])
        })
        model.sayAButton()
        await until { tries >= 2 }
        #expect(model.plan != nil && model.busy)
        #expect(model.status.contains("No microphone."))
        #expect(!NextWord.isIn(model.displayStatus))
        #expect(speaker.spoken.filter { $0 == CameraLaunchModel.cannotListen }.count == 1)
        #expect(speaker.spoken.last == CameraLaunchModel.cannotListen)
        model.next()
        await until { model.planIndex == 1 && model.status.contains("No microphone.") }
        model.stop()
        await model.waitForWork()
    }

    @Test("Can't see the panel or the finger during a key: it keeps saying what's missing, and the plan goes on",
          arguments: [true, false])
    func remindsWhileQuiet(panelLost: Bool) async {
        let speaker = FakeSpeaker()
        let (model, _) = await scanned(tracking: panelLost ? PanelLostForever() : NoFingertipEver(),
                                       speaker: speaker, reminderDelay: .milliseconds(50))
        model.sayAButton()
        let gap = panelLost ? ContourPipeline.panelLost : "No fingertip seen."
        let first = CameraLaunchModel.reminder(for: gap, inPlan: true, again: false)
        let again = CameraLaunchModel.reminder(for: gap, inPlan: true, again: true)
        #expect(first == (panelLost ? "Can't see the panel." : "Can't see your finger."))
        // A finger taken away after pressing the key, before arrival fired, is how
        // a plan gets stuck, so from the second time on that reminder says how to
        // move on.
        #expect(again == (panelLost ? first : "Can't see your finger. Pressed it? Tap Move on."))
        #expect(!NextWord.isIn(first) && !NextWord.isIn(again))
        #expect(CameraLaunchModel.reminder(for: gap, inPlan: false, again: true) == first, "Move on is only in a plan")
        await until { speaker.spoken.filter { $0 == again }.count >= 2 }
        #expect(speaker.spoken.first { $0.hasPrefix("Can't see") } == first)
        #expect(model.plan != nil && model.guiding && model.planIndex == 0 && model.canMoveOn)
        #expect(model.status.hasPrefix("Guiding to"), "The reminder is said, not put on screen")
        model.stop()
        await model.waitForWork()
        let said = speaker.spoken.count
        try? await Task.sleep(for: .milliseconds(300))
        #expect(speaker.spoken.count == said, "Nothing more once it's stopped")
    }

    @Test("A reminder stops as soon as guidance has a direction again")
    func reminderGivesWay() async {
        let speaker = FakeSpeaker()
        speaker.held = "Can't see"
        let frames = SentFrames()
        let (model, _) = await scanned(tracking: frames, speaker: speaker, reminderDelay: .milliseconds(50))
        model.sayAButton()
        await until { model.guiding }
        frames.sendLoss()
        await until { speaker.isHolding }
        let stops = speaker.stops
        for _ in 0..<3 { frames.send(fingertip: PanelPoint(x: 0.95, y: 0.95)) }
        await until { !speaker.isHolding }
        #expect(speaker.stops > stops)
        #expect(model.guiding && model.plan != nil && model.pipeline.guidanceGap == nil)
        model.stop()
        await model.waitForWork()
    }

    @Test("A reminder about the finger stops when the panel is lost, and the panel's comes later")
    func reminderChangesWithTheGap() async {
        let speaker = FakeSpeaker()
        speaker.held = "Can't see"
        let frames = SentFrames()
        let (model, _) = await scanned(tracking: frames, speaker: speaker, reminderDelay: .milliseconds(50))
        model.sayAButton()
        await until { model.guiding }
        for _ in 0..<4 { frames.send(fingertip: nil) }
        let finger = CameraLaunchModel.reminder(for: "No fingertip seen.", inPlan: true, again: false)
        await until { speaker.isHolding && speaker.spoken.last == finger }
        let stops = speaker.stops
        frames.sendLoss()
        await until { !speaker.isHolding }
        #expect(speaker.stops > stops)
        let panel = CameraLaunchModel.reminder(for: ContourPipeline.panelLost, inPlan: true, again: false)
        await until { speaker.isHolding && speaker.spoken.last == panel }
        #expect(model.guiding && model.plan != nil && model.planIndex == 0)
        model.stop()
        await model.waitForWork()
    }

    @Test("Next while a reminder is said cuts it off and guides the following key")
    func nextDuringAReminder() async {
        let speaker = FakeSpeaker()
        speaker.held = "Can't see"
        let (model, _) = await scanned(tracking: NoFingertipEver(), speaker: speaker,
                                       reminderDelay: .milliseconds(50))
        model.sayAButton()
        await until { speaker.isHolding && model.planIndex == 0 }
        let stops = speaker.stops
        model.next()
        #expect(speaker.stops > stops)
        await until { model.guiding && model.planIndex == 1 }
        #expect(speaker.spoken.contains("Now 1."))
        model.stop()
        await model.waitForWork()
    }

    @Test("A panel the phone can't follow ends the plan and says to scan again")
    func cannotFollowThePanel() async throws {
        let speaker = FakeSpeaker()
        speaker.held = CameraLaunchModel.cannotFollow
        let (model, _) = await scanned(tracking: UnusablePanel(), speaker: speaker, next: Self.hangs)
        model.sayAButton()
        await until { speaker.isHolding }
        // Nothing to move on to: every key would fail the same way.
        #expect(!model.canMoveOn)
        let stops = speaker.stops
        model.next()
        #expect(speaker.stops == stops && model.plan != nil)
        speaker.finish()
        await model.waitForWork()
        #expect(speaker.spoken == ["Minute and a half: Time Cook, 1, 3, 0, Start.", CameraLaunchModel.cannotFollow])
        #expect(model.plan == nil && !model.busy && !model.canMoveOn && !model.guiding)
        #expect(model.status == CameraLaunchModel.cannotFollow && model.error == nil)

        // One button is said out loud too, and the developer's reason isn't read out.
        speaker.held = nil
        model.choose(try #require(model.map?.button(labelled: "Start/Pause")))
        await model.waitForWork()
        #expect(model.status == CameraLaunchModel.cannotFollow && model.error == nil)
        #expect(speaker.spoken.count == 3 && speaker.spoken.last == CameraLaunchModel.cannotFollow)
        #expect(!model.busy && !model.guiding)
    }

    @Test("Stop while tracking is still busy with a frame says nothing more")
    func stopWhileTrackingIsBusy() async {
        let speaker = FakeSpeaker()
        let (model, _) = await scanned(tracking: BusyLostSession(), speaker: speaker,
                                       reminderDelay: .milliseconds(50))
        model.sayAButton()
        let reminder = CameraLaunchModel.reminder(for: ContourPipeline.panelLost, inPlan: true, again: false)
        await until { speaker.spoken.contains(reminder) }
        model.stop()
        let said = speaker.spoken.count
        // Guidance takes up to 0.3 s more to end, and reminders come every 0.1 s.
        await model.waitForWork()
        try? await Task.sleep(for: .milliseconds(300))
        #expect(speaker.spoken.count == said)
        #expect(model.status.hasPrefix("Stopped"))
    }

    @Test("A listening error after Stop leaves Stop's status")
    func listeningErrorAfterStop() async {
        let speaker = FakeSpeaker()
        let (model, _) = await scanned(speaker: speaker, next: {
            // Like a recognizer that fails its own way, not as a cancellation.
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            throw NSError(domain: "VoiceTest", code: 2, userInfo: [NSLocalizedDescriptionKey: "Recognizer stopped."])
        })
        model.sayAButton()
        await until { model.listening }
        model.stop()
        await model.waitForWork()
        #expect(model.status.hasPrefix("Stopped"))
        #expect(!speaker.spoken.contains(CameraLaunchModel.cannotListen))
    }

    @Test("Guidance ending early doesn't claim the finger got there")
    func guidanceEnded() async {
        let speaker = FakeSpeaker()
        let (model, _) = await scanned(tracking: LaunchEmptyFrames(), speaker: speaker, next: Self.hangs)
        model.sayAButton()
        await until { model.listening }
        #expect(speaker.spoken.contains("Lost Time Cook. Say next to move on."))
        #expect(!speaker.spoken.contains { $0.hasPrefix("Press") })
        model.stop()
        await model.waitForWork()
    }

    @Test("The status never shows the word next while the microphone may be open")
    func statusAvoidsTheWord() async {
        let speaker = FakeSpeaker()
        let (model, _) = await scanned(speaker: speaker, next: Self.hangs)
        model.sayAButton()
        await until { model.listening }
        #expect(model.status == "Press Time Cook. Listening to move on.")
        #expect(!NextWord.isIn(model.displayStatus))
        model.stop()
        await model.waitForWork()
    }

    @Test("VoiceOver stays out of it while the model does its own talking")
    func speaksOwnStatus() async {
        let speaker = FakeSpeaker()
        let (model, _) = await scanned(speaker: speaker, next: Self.hangs)
        #expect(!model.speaksOwnStatus)
        model.sayAButton()
        await until { model.listening }
        #expect(model.speaksOwnStatus)
        model.stop()
        #expect(!model.speaksOwnStatus)
        await model.waitForWork()
    }

    @Test("A request with no cook time still guides to one button", arguments: ["add 30 seconds", "start", "go"])
    func oneButton(request: String) async {
        let speaker = FakeSpeaker()
        let (model, _) = await scanned(say: request, tracking: LaunchEmptyFrames(), speaker: speaker)
        model.sayAButton()
        await model.waitForWork()
        #expect(speaker.spoken.isEmpty)
        #expect(model.plan == nil)
        #expect(model.status.contains("Guidance ended"))
    }

    @Test("What's missing is plain: panel lost, or no fingertip")
    func gap() {
        #expect(ContourPipeline.gap(in: .lost(at: Date())) == "Panel lost.")
        let pose = PanelPose(column0: SIMD4(1,0,0,0), column1: SIMD4(0,1,0,0), column2: SIMD4(0,0,1,0),
                             column3: SIMD4(0,0,0,1), confidence: 1)
        #expect(ContourPipeline.gap(in: TrackingFrame(timestamp: Date(), fingertip: nil, panel: pose,
                                                      trackingQuality: .degraded)) == "No fingertip seen.")
        #expect(ContourPipeline.gap(in: TrackingFrame(timestamp: Date(), fingertip: PanelPoint(x: 0.5, y: 0.5),
                                                      panel: pose, trackingQuality: .good)) == nil)
    }

    @Test("The pipeline reports the gap while it's guiding")
    func pipelineReportsGap() async {
        let speaker = FakeSpeaker()
        let (model, _) = await scanned(tracking: NoFingertipEver(), speaker: speaker)
        model.sayAButton()
        await until { model.pipeline.guidanceGap == "No fingertip seen." }
        model.stop()
        await model.waitForWork()
    }
}

private struct LaunchEmptyFrames: TrackingSource {
    func frames() -> AsyncStream<TrackingFrame> { AsyncStream { $0.finish() } }
}

/// Taps Next the moment guidance to a key ends, before anything is said about it.
/// On a phone that moment lasts while the arrival chime finishes. With these fakes
/// it takes no time, so this catches the status as it changes away from "Guiding
/// to", which happens just after `guiding` goes false.
@MainActor
private func nextWhenGuidanceEnds(_ model: CameraLaunchModel) {
    withObservationTracking { _ = model.status } onChange: {
        MainActor.assumeIsolated {
            // Called just before the change, so the status still says "Guiding to".
            if !model.guiding && model.status.hasPrefix("Guiding to") {
                model.next()
            } else {
                nextWhenGuidanceEnds(model)
            }
        }
    }
}
