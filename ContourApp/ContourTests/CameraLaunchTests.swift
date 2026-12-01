import ContourCore
import ContourFeedback
import ContourMocks
import Foundation
import SurfaceUnderstanding
import Testing
import Tracking
@testable import ContourApp

@MainActor
@Suite("Launch experience")
struct CameraLaunchTests {
    private func pipeline(tracking: any TrackingSource = LaunchArrivalFrames(),
                          surface: any ContourCore.SurfaceUnderstanding = MockSurfaceUnderstanding()) -> ContourPipeline {
        let epoch = ContinuousClock.now
        var tick = 0
        return ContourPipeline(surfaceUnderstanding: surface, tracking: tracking,
                        feedback: PrintingFeedbackEngine(isPrinting: false), liveComponents: [], guidanceNow: {
                            defer { tick += 1 }
                            return epoch.advanced(by: .milliseconds(tick * 100))
                        })
    }

    /// Scans say what they found out loud now, so these models use a voice that
    /// says nothing instead of the real one.
    private func makeModel(_ pipeline: ContourPipeline,
                           listen: @escaping @MainActor (SurfaceMap) async throws -> VoiceRequest.Heard = { _ in
                               VoiceRequest.Heard(text: "", button: nil)
                           }) -> CameraLaunchModel {
        CameraLaunchModel(camera: CameraService(), pipeline: pipeline, listen: listen, speaker: QuietSpeaker())
    }

    /// A model whose voice is recorded, with VoiceOver on or off.
    private func speakingModel(_ pipeline: ContourPipeline, speaker: RecordingSpeaker, voiceOver: Bool = false,
                               warmingUp: Bool = false) -> CameraLaunchModel {
        CameraLaunchModel(camera: CameraService(), pipeline: pipeline, listen: { _ in VoiceRequest.Heard(text: "", button: nil) },
                          speaker: speaker, voiceOverRunning: { voiceOver }, warmingUp: { warmingUp })
    }

    private func until(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    @Test("A failed automatic scan followed by a valid manual reference exposes its target immediately")
    func manualReferenceRecoversFailedScan() async throws {
        let pipeline = ContourPipeline(surfaceUnderstanding: FailingMenuSurface(),
            tracking: EmptyLaunchFrames(), feedback: PrintingFeedbackEngine(isPrinting: false), liveComponents: [])
        let model = makeModel(pipeline)
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        #expect(model.status == "That scan didn't work. Try again")
        #expect(model.error == nil)
        #expect(!model.hasSelectionContent)
        let photo = PanelPhoto(data: Data(), pixelSize: PixelSize(width: 100, height: 100), timestamp: Date())
        let reference = try PanelReference(photo: photo, detection: PanelDetection(
            referencePhotoID: photo.id, quad: .fullFrame, map: MockSurfaceMaps.microwave))
        await pipeline.replaceReference(with: reference)
        model.referenceChanged()
        #expect(model.hasSelectionContent)
        #expect(model.map?.buttons.count == 6)
        model.scan()
        await model.waitForWork()
        #expect(!model.hasSelectionContent)
        #expect(model.map == nil)
    }

    @Test("No panel found produces the correct spoken status")
    func noPanelFoundUsesSpokenStatus() async {
        let pipeline = ContourPipeline(
            surfaceUnderstanding: MockSurfaceUnderstanding(failure: .noPanelFound),
            tracking: EmptyLaunchFrames(),
            feedback: PrintingFeedbackEngine(isPrinting: false),
            liveComponents: []
        )
        let model = makeModel(pipeline)

        await model.setActive(true).value
        model.scan()
        await model.waitForWork()

        #expect(model.status == "Point at the panel and scan again")
        #expect(model.error == nil)
    }

    @Test("Leaving a failed scan restores the idle camera instruction")
    func leaveFailedScan() async {
        let model = makeModel(pipeline(surface: FailingMenuSurface()))
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        #expect(model.status == "That scan didn't work. Try again")

        model.returnToScanReady()
        await model.waitForWork()
        #expect(model.ready && !model.busy && !model.scanning)
        #expect(model.error == nil)
        #expect(model.status == "Aim at the whole control panel, then scan.")
    }

    @Test("Retry scans fresh photos after the first scan finds no panel")
    func retryAfterFailedScan() async {
        let failures = Array(repeating: Result<SurfaceMap, SurfaceUnderstandingError>.failure(.noPanelFound),
                             count: CameraLaunchModel.scanPhotos)
        let sequence = ScanSequence(failures + [.success(everyKey)])
        let model = makeModel(pipeline(surface: sequence))
        model.scanBudget = .seconds(60)
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        #expect(!model.hasSelectionContent)

        model.scan()
        #expect(model.busy)
        await model.waitForWork()
        #expect(model.hasSelectionContent)
    }

    @Test("Undecodable image produces the retry message")
    func undecodableImageUsesSpokenStatus() async {
        let pipeline = ContourPipeline(
            surfaceUnderstanding: MockSurfaceUnderstanding(failure: .undecodableImage),
            tracking: EmptyLaunchFrames(),
            feedback: PrintingFeedbackEngine(isPrinting: false),
            liveComponents: []
        )
        let model = makeModel(pipeline)

        await model.setActive(true).value
        model.scan()
        await model.waitForWork()

        #expect(model.status == "That scan didn't work. Try again")
        #expect(model.error == nil)
    }

    @Test("Cancelled scans do not announce a failure")
    func cancelledScanDoesNotReportFailure() async {
        let pipeline = ContourPipeline(
            surfaceUnderstanding: MockSurfaceUnderstanding(failure: .cancelled),
            tracking: EmptyLaunchFrames(),
            feedback: PrintingFeedbackEngine(isPrinting: false),
            liveComponents: []
        )
        let model = makeModel(pipeline)

        await model.setActive(true).value
        model.scan()
        await model.waitForWork()

        #expect(model.error == nil)
        #expect(model.status != "Unable to complete the request")
    }

    @Test("A scan without buttons produces the correct spoken status")
    func noButtonsUsesSpokenStatus() async {
        let pipeline = ContourPipeline(
            surfaceUnderstanding: MockSurfaceUnderstanding(
                map: SurfaceMap(buttons: [], confidence: 1)
            ),
            tracking: EmptyLaunchFrames(),
            feedback: PrintingFeedbackEngine(isPrinting: false),
            liveComponents: []
        )
        let model = makeModel(pipeline)

        await model.setActive(true).value
        model.scan()
        await model.waitForWork()

        #expect(
            model.status ==
            "No buttons found. Point at the panel"
        )
        #expect(model.error == nil)
    }

    @Test("Successful scans preserve the panel ready message")
    func successfulScanKeepsReadyStatus() async {
        let pipeline = pipeline()
        let model = makeModel(pipeline)

        await model.setActive(true).value
        model.scan()
        await model.waitForWork()

        // "Ready." or what's missing, depending on the panel's keys.
        #expect(model.status == model.map.map { CameraLaunchModel.readyStatus(for: $0) })
        #expect(model.error == nil)
    }

    @Test("Mock launch scans and a spoken target starts guidance")
    func spokenTarget() async throws {
        let pipeline = pipeline()
        let model = makeModel(pipeline) { map in
            VoiceRequest.Heard(text: "Start", button: map.button(labelled: "Start"))
        }
        await model.setActive(true).value
        #expect(model.ready)
        model.scan()
        await model.waitForWork()
        #expect(model.map?.buttons.count == 6)
        model.sayAButton()
        await model.waitForWork()
        #expect(pipeline.guidanceArrived)
        #expect(model.status == "Reached Start.")
        #expect(!model.busy)
    }

    @Test("Typed requests ignore whitespace and route a named button without opening the microphone")
    func typedTarget() async {
        let pipeline = pipeline()
        let model = makeModel(pipeline) { _ in
            Issue.record("Typed input must not open the microphone")
            return VoiceRequest.Heard(text: "", button: nil)
        }
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        let readyStatus = model.status
        model.submitTypedRequest("   ")
        #expect(!model.busy)
        #expect(model.status == readyStatus)

        model.submitTypedRequest("  Start  ")
        await model.waitForWork()
        #expect(pipeline.guidanceArrived)
        #expect(model.status == "Reached Start.")
        #expect(model.voiceTranscript == "Start")
    }

    @Test("Pausing preserves the reference and resumes guidance to the same target")
    func pauseAndResume() async throws {
        let pipeline = pipeline(tracking: HoldingLaunchFrames())
        let model = makeModel(pipeline)
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        let referenceID = try #require(pipeline.panelReference?.photo.id)
        model.choose(try #require(model.map?.button(labelled: "Start")))
        await until { model.canPause }

        model.pauseGuidance()
        await model.waitForWork()
        #expect(model.isPaused)
        #expect(model.ready)
        #expect(!model.guiding)
        #expect(pipeline.panelReference?.photo.id == referenceID)

        model.resumeGuidance()
        await until { model.guiding }
        #expect(!model.isPaused)
        #expect(model.status.contains("Guiding to Start"))
        model.stop()
        await model.waitForWork()
        #expect(!model.hasGuidanceControls)
    }

    @Test("Silence and unmatched speech leave the panel available for manual selection", arguments: ["", "defrost"])
    func retrySpeech(text: String) async {
        let model = makeModel(pipeline()) { _ in
            VoiceRequest.Heard(text: text, button: nil)
        }
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        model.sayAButton()
        await model.waitForWork()
        #expect(model.map != nil)
        #expect(!model.busy && !model.listening)
        #expect(model.status == (text.isEmpty ? "Didn't catch that." : "I don't see \(text)."))
    }

    @Test("Manual selection handles an ended stream without announcing arrival")
    func endedStream() async throws {
        let model = makeModel(pipeline(tracking: EmptyLaunchFrames()))
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        model.choose(try #require(model.map?.buttons.first))
        await model.waitForWork()
        #expect(!model.pipeline.guidanceArrived)
        #expect(model.status.contains("Guidance ended"))
    }

    @Test("Recognition errors remain recoverable without discarding the panel, and say so out loud")
    func recognitionError() async throws {
        let speaker = SpokenLines()
        let model = CameraLaunchModel(camera: CameraService(), pipeline: pipeline(), listen: { _ in
            throw NSError(domain: "VoiceTest", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Microphone access denied"])
        }, speaker: speaker)
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        speaker.lines.removeAll()
        model.sayAButton()
        await model.waitForWork()
        #expect(model.error == "Microphone access denied")
        #expect(model.map != nil && !model.busy && !model.listening && model.ready)
        #expect(speaker.lines == ["Voice isn't working. Use the buttons."])
        #expect(model.status == "Voice isn't working. Use the buttons.")
        // Tapping a button still guides.
        model.choose(try #require(model.map?.button(labelled: "Start")))
        await model.waitForWork()
        #expect(model.status == "Reached Start.")
    }

    @Test("Replacing a panel cancels a pending voice selection")
    func changedReference() async throws {
        let gate = ListeningGate()
        let pipeline = pipeline()
        let model = makeModel(pipeline) { _ in
            gate.started()
            try await Task.sleep(for: .seconds(60))
            return VoiceRequest.Heard(text: "Start", button: MockSurfaceMaps.microwaveStartButton)
        }
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        model.sayAButton()
        await gate.waitForStart()
        _ = try await pipeline.detectPanel(in: PanelPhoto(data: Data(),
            pixelSize: PixelSize(width: 100, height: 100), timestamp: Date()))
        model.referenceChanged()
        await model.waitForWork()
        #expect(!model.listening && !model.guiding && !model.busy)
        #expect(model.status == model.map.map { CameraLaunchModel.readyStatus(for: $0) })
    }

    @Test("Voice progress appears during listening and late updates are ignored after Stop")
    func liveVoiceProgress() async {
        let gate = ListeningGate()
        let model = CameraLaunchModel(camera: CameraService(), pipeline: pipeline(),
                                      listenWithUpdates: { _, report in
            report(.transcript("Sta"))
            report(.level(0.65))
            gate.started()
            do { try await Task.sleep(for: .seconds(60)) }
            catch {
                report(.transcript("Stale result"))
                report(.level(1))
                throw error
            }
            return VoiceRequest.Heard(text: "", button: nil)
        }, speaker: QuietSpeaker())
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        model.sayAButton()
        await gate.waitForStart()
        #expect(model.listening && model.displayStatus == "Listening...")
        #expect(model.voiceTranscript == "Sta")
        #expect(model.voiceLevel == 0.65)

        model.stop()
        await model.waitForWork()
        #expect(!model.listening && model.voiceTranscript.isEmpty)
        #expect(model.voiceLevel == 0)
    }

    @Test("What was heard leaves the screen once a plan starts")
    func transcriptClearsWhenAPlanStarts() async {
        let request = "cook for a minute and a half"
        let speaker = RecordingSpeaker()
        // The plan's first sentence is held, so the plan is still running when checked.
        speaker.held = "Minute and a half"
        let model = CameraLaunchModel(camera: CameraService(), pipeline: pipeline(surface: ScanSequence([.success(everyKey)])),
                                      listenWithUpdates: { _, report in
            report(.transcript(request))
            report(.level(0.5))
            return VoiceRequest.Heard(text: request, button: nil)
        }, speaker: speaker)
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        model.sayAButton()
        await until { speaker.isHolding }
        #expect(model.plan != nil)
        #expect(model.voiceTranscript.isEmpty && model.voiceLevel == 0)
        model.stop()
        await model.waitForWork()
    }

    @Test("Backgrounding cancels listening and foregrounding allows another request")
    func cancelAndResume() async {
        let gate = ListeningGate()
        let model = makeModel(pipeline()) { _ in
            gate.started()
            try await Task.sleep(for: .seconds(60))
            return VoiceRequest.Heard(text: "", button: nil)
        }
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        model.sayAButton()
        await gate.waitForStart()
        await model.setActive(false).value
        #expect(!model.busy && !model.listening && !model.ready)
        await model.setActive(true).value
        #expect(model.ready && model.map != nil)
        model.scan()
        await model.waitForWork()
        #expect(model.map?.buttons.count == 6)
    }
    @Test("Launch selection uses the integrated feedback engine and confirmed dwell result")
    func integratedFeedback() async throws {
        let engine = LiveFeedbackEngine()
        engine.setChannels(audio: false, voice: false, haptics: false)
        let epoch = ContinuousClock.now
        var tick = 0
        let pipeline = ContourPipeline(surfaceUnderstanding: MockSurfaceUnderstanding(),
            tracking: LaunchArrivalFrames(), feedback: engine, liveComponents: [.feedback], guidanceNow: {
                defer { tick += 1 }
                return epoch.advanced(by: .milliseconds(tick * 100))
            })
        let model = makeModel(pipeline)
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        #expect(model.ready && model.map != nil)
        model.choose(try #require(model.map?.button(labelled: "Start")))
        await model.waitForWork()
        #expect(pipeline.guidanceArrived && engine.didReachTarget)
        #expect(model.status == "Reached Start.")
        model.stop()
        #expect(!engine.didReachTarget, "Stopping must clear confirmation before async cleanup finishes")
        await model.waitForWork()
        #expect(!pipeline.guidanceArrived)
    }

    @Test("The ready message says whether a cook time can be guided, and what's missing")
    func readyStatus() {
        func map(_ labels: String?...) -> SurfaceMap {
            SurfaceMap(buttons: labels.map { SurfaceMap.Button(label: $0, bounds: PanelRect(x: 0, y: 0, width: 0.1, height: 0.1), confidence: 1) },
                       confidence: 1)
        }
        let all = map("Time Cook", "1", "2", "3", "0", "Start/Pause")
        #expect(CameraLaunchModel.readyStatus(for: all) == "Ready.")
        #expect(CameraLaunchModel.readyStatus(for: map("Start", "5")) == "Missing Time Cook and the number keys. Scan again.")
        // A minute and a half works without the 2, so a missing 2 isn't a reason to scan again.
        #expect(CameraLaunchModel.readyStatus(for: map("Time Cook", "1", "3", "0", "Start")) == "Ready.")
        // 0:30 could still be guided without the 1, but the demo asks for a minute and a half.
        #expect(CameraLaunchModel.readyStatus(for: map("Time Cook", "3", "0", "Start")) == "Missing 1 and 2. Scan again.")
        // One stray digit used to hide that the cook times couldn't be guided.
        #expect(CameraLaunchModel.readyStatus(for: map("Time Cook", "1", "Start"))
                == "Missing \(["3", "0", "2"].formatted(.list(type: .and))). Scan again.")
        #expect(CameraLaunchModel.readyStatus(for: map("1", "2", "3", "0", "Start/Pause", "Express Cook"))
                == "Missing Time Cook. Scan again.")
        // Two of a key would be a guess, so the plan wouldn't use either.
        #expect(CameraLaunchModel.readyStatus(for: map("Time Cook", "Cook Time", "1", "2", "3", "0", "Start"))
                .contains("Missing Time Cook."))
        #expect(CameraLaunchModel.readyStatus(for: map("Time Cook", "1", "2", "3", "0", "0", "Start"))
                .contains("Missing 0."))
        // While the text model loads, aiming differently wouldn't help.
        #expect(CameraLaunchModel.readyStatus(for: map("Start", nil), warmingUp: true) == "Almost ready. Scan again in a moment.")
        #expect(CameraLaunchModel.readyStatus(for: all, warmingUp: true) == "Ready.")
    }

    @Test("A panel with no Time Cook is ready when it shows a number is safe to press first, or the switch says so")
    func readyStatusWithoutTimeCook() {
        #expect(CameraLaunchModel.readyStatus(for: keys(newPanelKeys + ["Sound"])) == "Ready.")
        #expect(CameraLaunchModel.readyStatus(for: keys(newPanelKeys + ["Hold for Express Cook"])) == "Ready.")
        // A rescan may still read Sound, so it says to scan again.
        #expect(CameraLaunchModel.readyStatus(for: keys(newPanelKeys)) == "Missing Time Cook. Scan again.")
        #expect(CameraLaunchModel.readyStatus(for: keys(newPanelKeys), numbersFirst: true) == "Ready.")
        // Automatic mode: a Magic Chef key means the scan missed Time Cook. The override goes past it.
        #expect(CameraLaunchModel.readyStatus(for: keys(newPanelKeys + ["Sound", "Kitchen Timer"]), numbersFirst: nil)
                == "Missing Time Cook. Scan again.")
        #expect(CameraLaunchModel.readyStatus(for: keys(newPanelKeys + ["Sound", "Kitchen Timer"]), numbersFirst: true)
                == "Ready.")
        #expect(CameraLaunchModel.readyStatus(for: keys(newPanelKeys.filter { $0 != "Start" } + ["Leftovers"]))
                == "Missing Start. Scan again.")
    }

    @Test("A scan without the cook-time keys says so, and still does after leaving and coming back")
    func numberKeysWarning() async {
        // The mock panel has Start, but no Time Cook or digit keys.
        let model = makeModel(pipeline())
        await model.setActive(true).value
        #expect(!model.status.contains("Missing"), "Nothing has been scanned yet")
        model.scan()
        await model.waitForWork()
        let missing = "Missing Time Cook and the number keys. Scan again."
        #expect(model.status == missing)
        await model.setActive(false).value
        await model.setActive(true).value
        #expect(model.status == missing)
    }

    // MARK: Hearing what a scan found

    @Test("Without VoiceOver, a scan says it's scanning and then what it found, once each, then chimes")
    func scanSpeaksWithoutVoiceOver() async {
        let speaker = RecordingSpeaker()
        let model = speakingModel(pipeline(surface: ScanSequence([.success(everyKey)])), speaker: speaker)
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        #expect(speaker.spoken == ["Scanning. Hold still.", "Ready."])
        #expect(speaker.earcons == [.ready])
        #expect(model.status == speaker.spoken.last)
    }

    @Test("With VoiceOver on, the app says nothing itself, so VoiceOver reads the status once, and it still chimes")
    func scanQuietWithVoiceOver() async {
        let speaker = RecordingSpeaker()
        let model = speakingModel(pipeline(surface: ScanSequence([.success(everyKey)])), speaker: speaker, voiceOver: true)
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        #expect(speaker.spoken.isEmpty)
        #expect(speaker.earcons == [.ready])
        #expect(model.status == "Ready.")
        #expect(!model.speaksOwnStatus, "VoiceOver is left to read it")
    }

    @Test("Without VoiceOver, a failed scan is said too, with no chime", arguments: [
        (Result<SurfaceMap, SurfaceUnderstandingError>.failure(.noPanelFound), "Point at the panel and scan again"),
        (.failure(.undecodableImage), "That scan didn't work. Try again"),
        (.success(SurfaceMap(buttons: [], confidence: 1)), "No buttons found. Point at the panel"),
    ])
    func failureSpoken(answer: Result<SurfaceMap, SurfaceUnderstandingError>, line: String) async {
        let speaker = RecordingSpeaker()
        let model = speakingModel(pipeline(surface: ScanSequence([answer])), speaker: speaker)
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        #expect(speaker.spoken == ["Scanning. Hold still.", line])
        #expect(speaker.earcons.isEmpty)
        #expect(model.status == line && model.error == nil)
    }

    @Test("The buttons work while the result is said, and choosing one cuts it off before guiding")
    func choosingCutsOffTheResult() async throws {
        let speaker = RecordingSpeaker()
        speaker.held = "Ready"
        let model = speakingModel(pipeline(surface: ScanSequence([.success(everyKey)])), speaker: speaker)
        await model.setActive(true).value
        model.scan()
        await until { speaker.isHolding }
        #expect(!model.busy && !model.scanning && model.hasSelectionContent)
        model.choose(try #require(model.map?.button(labelled: "Popcorn")))
        #expect(!speaker.isHolding)
        await model.waitForWork()
        #expect(speaker.spoken.count == 2, "Nothing else is said over the guidance")
        #expect(speaker.earcons.isEmpty, "The chime is cut off with the line")
        #expect(model.status == "Reached Popcorn." || model.status.hasPrefix("Guidance ended"))
    }

    @Test("Without VoiceOver, not hearing a button name is said out loud", arguments: ["", "defrost"])
    func unmatchedSpeechSpoken(text: String) async {
        let speaker = RecordingSpeaker()
        let model = CameraLaunchModel(camera: CameraService(), pipeline: pipeline(),
                                      listen: { _ in VoiceRequest.Heard(text: text, button: nil) },
                                      speaker: speaker, voiceOverRunning: { false })
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        model.sayAButton()
        await model.waitForWork()
        #expect(speaker.spoken.last == model.status)
        #expect(model.status == (text.isEmpty ? "Didn't catch that." : "I don't see \(text)."))
        #expect(!model.busy)
    }

    @Test("Before a scan, asking out loud or typing says to scan first, not nothing, and the microphone stays shut",
          arguments: [false, true])
    func requestBeforeAScan(voiceOver: Bool) async {
        let speaker = RecordingSpeaker()
        let model = CameraLaunchModel(camera: CameraService(), pipeline: pipeline(), listen: { _ in
            Issue.record("There's no panel to guide on, so the microphone stays shut")
            return VoiceRequest.Heard(text: "", button: nil)
        }, speaker: speaker, voiceOverRunning: { voiceOver })
        await model.setActive(true).value
        #expect(!model.pipeline.canGuide)
        model.sayAButton()
        await model.waitForWork()
        #expect(model.status == CameraLaunchModel.scanFirstLine)
        #expect(!model.busy && !model.listening)
        model.submitTypedRequest("start")
        await model.waitForWork()
        #expect(model.status == CameraLaunchModel.scanFirstLine)
        #expect(!model.busy)
        // VoiceOver reads the status line itself, so the app only says it without.
        #expect(speaker.spoken == (voiceOver ? [] : [CameraLaunchModel.scanFirstLine, CameraLaunchModel.scanFirstLine]))
        #expect(!model.speaksOwnStatus)
    }

    @Test("A panel that can't be guided gets the same answer, like a scan with no outline under live tracking")
    func requestOnAPanelThatCannotGuide() async throws {
        // The tracker can't start, so the scanned panel can't guide, the same
        // pipeline.canGuide a full-frame scan fails under live tracking.
        let pipeline = ContourPipeline(surfaceUnderstanding: MockSurfaceUnderstanding(), tracking: EmptyLaunchFrames(),
            feedback: PrintingFeedbackEngine(isPrinting: false), liveComponents: [],
            sessionFactory: { _, method, _, _ in throw GuidanceSessionFactoryError.unimplemented(method) },
            sessionCamera: NoCameraFrames())
        let speaker = RecordingSpeaker()
        let model = speakingModel(pipeline, speaker: speaker)
        await model.setActive(true).value
        let photo = PanelPhoto(data: Data(), pixelSize: PixelSize(width: 100, height: 100), timestamp: Date())
        await pipeline.replaceReference(with: try PanelReference(photo: photo, detection: PanelDetection(
            referencePhotoID: photo.id, quad: .fullFrame, map: everyKey)))
        model.referenceChanged()
        #expect(model.map != nil && !pipeline.canGuide && !model.hasSelectionContent)
        model.submitTypedRequest("cook for a minute and a half")
        await model.waitForWork()
        model.sayAButton()
        await model.waitForWork()
        #expect(speaker.spoken == [CameraLaunchModel.scanFirstLine, CameraLaunchModel.scanFirstLine])
        #expect(model.status == CameraLaunchModel.scanFirstLine)
        #expect(model.plan == nil && !model.guiding)
    }

    // MARK: Scanning again by itself

    @Test("Missing cook-time keys: new photos until one has them, then it stops")
    func rescansUntilReady() async {
        let surface = ScanSequence([.success(missingTimeCook), .success(everyKey), .success(everyKey)])
        let model = makeModel(pipeline(surface: surface))
        model.scanBudget = .seconds(600)
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        #expect(surface.photoIDs.count == 2)
        #expect(Set(surface.photoIDs).count == 2, "Every try is a new photo")
        #expect(model.pipeline.panelReference?.photo.id == surface.photoIDs.last)
        #expect(model.status == "Ready.")
    }

    @Test("No Time Cook: new photos until one shows a number is safe to press first, then it stops")
    func rescansUntilASign() async {
        let surface = ScanSequence([.success(keys(newPanelKeys)), .success(keys(newPanelKeys + ["Sound"])),
                                    .success(keys(newPanelKeys + ["Sound"]))])
        let model = makeModel(pipeline(surface: surface))
        model.scanBudget = .seconds(600)
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        #expect(surface.photoIDs.count == 2)
        #expect(model.pipeline.panelReference?.photo.id == surface.photoIDs.last)
        #expect(model.status == "Ready.")
    }

    @Test("At most three photos, and the best one stays as the panel, said once")
    func keepsTheBest() async {
        let speaker = RecordingSpeaker()
        let surface = ScanSequence([
            .success(missingStart), .success(SurfaceMap(buttons: [], confidence: 1)), .failure(.noPanelFound),
            .success(everyKey),
        ])
        let model = speakingModel(pipeline(surface: surface), speaker: speaker)
        model.scanBudget = .seconds(600)
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        #expect(surface.photoIDs.count == 3)
        #expect(model.pipeline.panelReference?.photo.id == surface.photoIDs.first)
        #expect(model.map?.buttons.map(\.label) == missingStart.buttons.map(\.label))
        #expect(model.hasSelectionContent)
        #expect(model.status == "Missing Start. Scan again.")
        #expect(speaker.spoken == ["Scanning. Hold still.", model.status])
    }

    @Test("While the text model loads, one photo, and it says to wait instead of how to aim")
    func noRetryWhileWarmingUp() async {
        let surface = ScanSequence([.success(MockSurfaceMaps.microwave)])
        let model = speakingModel(pipeline(surface: surface), speaker: RecordingSpeaker(), warmingUp: true)
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        #expect(surface.photoIDs.count == 1)
        #expect(model.status == "Almost ready. Scan again in a moment.")
    }

    @Test("Stop and going to the background end the tries, and nothing more is said", arguments: [false, true])
    func stopEndsTheTries(background: Bool) async {
        let surface = ScanSequence([.success(MockSurfaceMaps.microwave)], latency: .milliseconds(300))
        let speaker = RecordingSpeaker()
        let model = speakingModel(pipeline(surface: surface), speaker: speaker)
        await model.setActive(true).value
        model.scan()
        await until { surface.photoIDs.count == 1 }
        if background { await model.setActive(false).value } else { model.stop() }
        await model.waitForWork()
        try? await Task.sleep(for: .milliseconds(500))
        #expect(surface.photoIDs.count == 1)
        #expect(!model.busy && !model.scanning)
        #expect(speaker.spoken == ["Scanning. Hold still."])
        if !background { #expect(model.status.hasPrefix("Stopped")) }
    }

    @Test("The user's Stop is said once, by the app only without VoiceOver", arguments: [false, true])
    func stopIsSaid(voiceOver: Bool) async {
        let surface = ScanSequence([.success(MockSurfaceMaps.microwave)], latency: .milliseconds(300))
        let speaker = RecordingSpeaker()
        let model = speakingModel(pipeline(surface: surface), speaker: speaker, voiceOver: voiceOver)
        await model.setActive(true).value
        model.scan()
        await until { surface.photoIDs.count == 1 }
        model.stop(aloud: true)
        await model.waitForWork()
        #expect(model.status == "Stopped.")
        #expect(!model.busy && !model.listening && !model.speaksOwnStatus, "VoiceOver reads the status")
        #expect(speaker.spoken == (voiceOver ? [] : ["Scanning. Hold still.", "Stopped."]))
    }

    @Test("The buttons work while Stop is said, and the next tap cuts it off")
    func tapCutsOffStop() async {
        let surface = ScanSequence([.success(MockSurfaceMaps.microwave)], latency: .milliseconds(300))
        let speaker = RecordingSpeaker()
        speaker.held = "Stopped"
        let model = speakingModel(pipeline(surface: surface), speaker: speaker)
        await model.setActive(true).value
        model.scan()
        await until { surface.photoIDs.count == 1 }
        model.stop(aloud: true)
        await until { speaker.isHolding }
        #expect(!model.busy)
        model.scan()
        #expect(!speaker.isHolding)
        model.stop()
        await model.waitForWork()
        #expect(Array(speaker.spoken.prefix(2)) == ["Scanning. Hold still.", "Stopped."])
    }

    @Test("The best photo: one that can guide, then the cook-time keys, then more buttons")
    func ranking() throws {
        typealias Attempt = CameraLaunchModel.ScanAttempt
        func beats(_ a: Attempt, _ b: Attempt) -> Bool { a.rank > b.rank }
        let photo = PanelPhoto(data: Data(), pixelSize: PixelSize(width: 100, height: 100), timestamp: Date())
        let reference = try PanelReference(photo: photo, detection: PanelDetection(
            referencePhotoID: photo.id, quad: .fullFrame, map: MockSurfaceMaps.microwave))
        let outline = Attempt(reference: reference, guidable: true, missing: ["Time Cook", "1"], buttons: 4)
        let fullFrame = Attempt(reference: reference, guidable: false, missing: [], buttons: 30)
        let ready = Attempt(reference: reference, guidable: true, missing: [], buttons: 3)
        let threw = Attempt(problem: .noPanel)
        #expect(beats(outline, fullFrame))
        #expect(beats(ready, outline))
        #expect(beats(fullFrame, threw))
        #expect(beats(Attempt(reference: reference, guidable: true, missing: ["Start"], buttons: 1), outline))
        #expect(beats(Attempt(reference: reference, guidable: true, missing: [], buttons: 9), ready))
        #expect(ready.isEnough && !outline.isEnough && !fullFrame.isEnough && !threw.isEnough)
        var loading = outline
        loading.warmingUp = true
        #expect(loading.isEnough, "No photo gets digit keys until the text model loads")
        var loadingFullFrame = fullFrame
        loadingFullFrame.warmingUp = true
        #expect(!loadingFullFrame.isEnough, "The text model doesn't find the outline")
    }

    @Test("A button belonging to an older panel cannot start guidance")
    func staleSelection() async throws {
        let model = makeModel(pipeline())
        await model.setActive(true).value
        model.scan()
        await model.waitForWork()
        let original = try #require(model.map?.buttons.first)
        let stale = SurfaceMap.Button(label: original.label, bounds: original.bounds, confidence: original.confidence)
        model.choose(stale)
        #expect(!model.busy && !model.guiding)
        #expect(!model.pipeline.guidanceArrived)
    }

}

/// Records what the model says out loud, and finishes each sentence at once.
private final class SpokenLines: PlanSpeaking {
    var lines: [String] = []
    func speak(_ text: String) async { lines.append(text) }
    func stop() {}
}

private struct EmptyLaunchFrames: TrackingSource {
    func frames() -> AsyncStream<TrackingFrame> { AsyncStream { $0.finish() } }
}

private struct NoCameraFrames: CameraFrameSource {
    func cameraFrames() async -> AsyncStream<CameraFrame> { AsyncStream { $0.finish() } }
}

/// Says nothing and finishes at once.
private final class QuietSpeaker: PlanSpeaking {
    func speak(_ text: String) async {}
    func stop() {}
}

/// Records what's said and played. A sentence starting with `held` isn't
/// finished until it's cut off by `stop()`, like the real one.
private final class RecordingSpeaker: PlanSpeaking {
    var spoken: [String] = []
    var earcons: [Earcon] = []
    var held: String?
    private var holding: CheckedContinuation<Void, Never>?
    var isHolding: Bool { holding != nil }

    func speak(_ text: String) async {
        spoken.append(text)
        if let held, text.hasPrefix(held) { await withCheckedContinuation { holding = $0 } }
    }

    func play(_ earcon: Earcon) async { earcons.append(earcon) }

    func stop() {
        holding?.resume()
        holding = nil
    }
}

/// Labels laid out on a grid, as a scan would give them.
private func keys(_ labels: [String]) -> SurfaceMap {
    SurfaceMap(buttons: labels.enumerated().map { i, label in
        SurfaceMap.Button(label: label, bounds: PanelRect(x: Double(i % 4) * 0.25, y: Double(i / 4) * 0.2,
                                                          width: 0.2, height: 0.15), confidence: 1)
    }, confidence: 1)
}

/// The Demo Day microwave's keys, with no Time Cook and nothing to show a tap on
/// a number is safe.
private let newPanelKeys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "Stop", "0", "Start", "Popcorn"]

private let everyKey = keys(["Time Cook", "1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "Start/Pause", "Popcorn"])
private let missingTimeCook = keys(["1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "Start/Pause", "Express Cook"])
private let missingStart = keys(["Time Cook", "1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "Popcorn"])

/// Answers each scan with the next answer, then the last one over and over, and
/// keeps which photos it was shown.
private final class ScanSequence: ContourCore.SurfaceUnderstanding, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [Result<SurfaceMap, SurfaceUnderstandingError>]
    private var shown: [UUID] = []
    private let latency: Duration

    init(_ answers: [Result<SurfaceMap, SurfaceUnderstandingError>], latency: Duration = .zero) {
        self.answers = answers
        self.latency = latency
    }

    var photoIDs: [UUID] { lock.withLock { shown } }

    func detectPanel(from photo: PanelPhoto) async throws -> PanelDetection {
        let answer = lock.withLock {
            shown.append(photo.id)
            return answers.count > 1 ? answers.removeFirst() : answers[0]
        }
        if latency > .zero { try await Task.sleep(for: latency) }
        return PanelDetection(referencePhotoID: photo.id, quad: .fullFrame, map: try answer.get())
    }
}

@MainActor
private final class ListeningGate {
    private var began = false
    private var waiter: CheckedContinuation<Void, Never>?
    func started() { began = true; waiter?.resume(); waiter = nil }
    func waitForStart() async {
        if began { return }
        await withCheckedContinuation { waiter = $0 }
    }
}

private struct LaunchArrivalFrames: TrackingSource {
    func frames() -> AsyncStream<TrackingFrame> {
        AsyncStream { continuation in
            for _ in 0..<14 {
                continuation.yield(TrackingFrame(timestamp: Date(),
                    fingertip: MockSurfaceMaps.microwaveStartButton.bounds.center,
                    panel: PanelPose(column0: SIMD4(1,0,0,0), column1: SIMD4(0,1,0,0),
                        column2: SIMD4(0,0,1,0), column3: SIMD4(0,0,0,1), confidence: 1), trackingQuality: .good))
            }
            continuation.finish()
        }
    }
}

private struct FailingMenuSurface: ContourCore.SurfaceUnderstanding {
    func detectPanel(from photo: PanelPhoto) async throws -> PanelDetection {
        throw NSError(domain: "MenuScan", code: 1, userInfo: [NSLocalizedDescriptionKey: "No panel detected"])
    }
}

private struct HoldingLaunchFrames: TrackingSource {
    func frames() -> AsyncStream<TrackingFrame> { AsyncStream { _ in } }
}
