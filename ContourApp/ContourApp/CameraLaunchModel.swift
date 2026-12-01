import ContourCore
import ContourFeedback
import Foundation
import Observation
import SurfaceUnderstanding
import UIKit

/// Coordinates cancellation before the shared camera changes ownership or a new request starts.
@MainActor @Observable
final class CameraLaunchModel {
    let camera: CameraService
    let pipeline: ContourPipeline
    private(set) var status = "Aim at the whole control panel, then scan."
    private(set) var busy = false
    private(set) var ready = false
    private(set) var error: String?
    private(set) var listening = false
    private(set) var guiding = false
    private(set) var scanning = false
    /// The keys being walked through, one `guide` at a time. Button ids change on
    /// every scan, so anything that stops the current work ends the plan with it.
    private(set) var plan: CookTimePlan?
    private(set) var planIndex = 0
    /// Whether a tap on Next does anything: from the start of a key's guidance until
    /// the following key is announced, or on the last key until its guidance ends.
    /// `next` checks this and the button is off without it, so they always agree.
    private(set) var canMoveOn = false
    private var planReferenceID: UUID?
    /// Goes in front of the status, so the demo can't be fooled by a silent failure:
    /// "Plan from OpenAI" or "Plan from phone". `nil` with no OpenAI set up.
    private(set) var planNote: String?
    private let openAI: OpenAIPlans?
    private struct GuidancePosition {
        let button: SurfaceMap.Button
        let referenceID: UUID?
    }

    private var currentTarget: GuidancePosition?
    private var pausedTarget: GuidancePosition?
    private var pausedAfterStep = false
    private var waitingForNext = false
    private var speaking = false
    private var repeatTask: Task<Void, Never>?

    var guidanceTargetName: String? { (pausedTarget ?? currentTarget)?.button.label }

    var guidanceInstruction: String {
        if guiding, let feedback = pipeline.feedback as? LiveFeedbackEngine {
            return [feedback.instructionText, pipeline.guidanceGap].compactMap { $0 }.joined(separator: " ")
        }
        return status
    }

    var isPaused: Bool { pausedTarget != nil }
    var canPause: Bool { currentTarget != nil && (guiding || waitingForNext) }
    var hasGuidanceControls: Bool { currentTarget != nil || isPaused }
    var canRepeat: Bool { currentTarget != nil && !speaking && (!listening || waitingForNext) }
    private(set) var voiceTranscript = ""
    private(set) var voiceLevel = 0.0
    private let listen: VoiceRequest.Listener
    private let listenForNext: @MainActor () async throws -> Bool
    private let speaker: any PlanSpeaking
    private let voiceOverRunning: @MainActor () -> Bool
    private let warmingUp: @MainActor () -> Bool
    /// The presenter's switch in Developer tools: this panel has no Time Cook key
    /// and a tap on a number doesn't cook, so cook times type the numbers first.
    /// Read each time it's needed, so flipping it counts from the next request.
    let numbersFirst: @MainActor () -> Bool
    /// How long guidance can go without a direction to give before the user is
    /// told what's missing. Each reminder after that waits half as long again.
    private let reminderDelay: Duration
    private var knownReferenceID: UUID?
    private var active = false
    private var work: Task<Void, Never>?
    private var requestID = UUID()
    private var transition: Task<Void, Never>?
    private var lifecycleID = UUID()

    init(camera: CameraService, pipeline: ContourPipeline,
         listen: (@MainActor (SurfaceMap) async throws -> VoiceRequest.Heard)? = nil,
         listenWithUpdates: @escaping VoiceRequest.Listener = { map, report in
             try await VoiceRequest().listen(for: map, onProgress: report)
         },
         listenForNext: @escaping @MainActor () async throws -> Bool = { try await VoiceRequest().listenForNext() },
         speaker: any PlanSpeaking = PlanSpeaker(),
         openAI: OpenAIPlans? = nil,
         voiceOverRunning: @escaping @MainActor () -> Bool = { UIAccessibility.isVoiceOverRunning },
         warmingUp: @escaping @MainActor () -> Bool = { LabelReader.isWarmingUp },
         numbersFirst: @escaping @MainActor () -> Bool = { false },
         reminderDelay: Duration = .seconds(4)) {
        self.camera = camera
        self.pipeline = pipeline
        // `listen` is a listener with nothing to show while it listens, like a test stub.
        if let listen {
            self.listen = { map, _ in try await listen(map) }
        } else {
            self.listen = listenWithUpdates
        }
        self.listenForNext = listenForNext
        self.speaker = speaker
        self.openAI = openAI
        self.voiceOverRunning = voiceOverRunning
        self.warmingUp = warmingUp
        self.numbersFirst = numbersFirst
        self.reminderDelay = reminderDelay
        knownReferenceID = pipeline.panelReference?.photo.id
    }

    /// Share visual instructions with the same policy that drives speech/haptics.
    var displayStatus: String {
        var line = status
        if guiding, let feedback = pipeline.feedback as? LiveFeedbackEngine {
            line = [feedback.instructionText, pipeline.guidanceGap].compactMap { $0 }.joined(separator: " ")
        }
        if let planProgress, line != planProgress { line = "\(planProgress). \(line)" }
        if let planNote { line = "\(planNote). \(line)" }
        return line
    }

    var planProgress: String? { plan?.progress(at: planIndex) }

    /// This model is saying its status out loud, so VoiceOver shouldn't read it
    /// on top, and can't be reading it when the microphone opens.
    var speaksOwnStatus: Bool { speaking || (plan != nil && !isPaused) }

    var map: SurfaceMap? { pipeline.panelReference?.detection.map }
    /// Current reference/readiness owns selection availability, including manual
    /// setup after a failed scan. A past scan failure cannot hide a new target.
    var hasSelectionContent: Bool { pipeline.canGuide && !(map?.buttons.isEmpty ?? true) }
    var usesCamera: Bool {
        pipeline.liveComponents.contains(.surfaceUnderstanding) || pipeline.liveComponents.contains(.tracking)
    }

    @discardableResult
    func setActive(_ value: Bool, restartCamera: Bool = false) -> Task<Void, Never> {
        active = value
        ready = false
        let previous = transition
        let cleanup = stopWork()
        let id = UUID()
        lifecycleID = id
        let task = Task {
            await previous?.value
            await cleanup.value
            guard lifecycleID == id else { return }
            if !value {
                await camera.stop()
            } else if active {
                do {
                    if usesCamera {
                        if restartCamera {
                            await camera.stop()
                            guard lifecycleID == id, active else { return }
                        }
                        try await camera.start()
                    }
                    guard lifecycleID == id, active else { return }
                    DebugTrace.log("camera.ready", ["panel": map != nil])
                    ready = true
                    error = nil
                    status = map.map { Self.readyStatus(for: $0, numbersFirst: numbersFirst()) }
                        ?? "Aim at the whole control panel, then scan."
                } catch {
                    guard lifecycleID == id, active else { return }
                    DebugTrace.log("camera.fail", ["error": error.localizedDescription])
                    self.error = error.localizedDescription
                    status = "Camera unavailable. Enable camera access in Settings, then retry."
                }
            }
        }
        transition = task
        return task
    }

    /// What to say once a panel is ready, and whether every cook time can be guided
    /// on it: the digits and Start, each one clear key, and Time Cook unless the
    /// panel types numbers first, the same check a plan makes. Ovens and some panels
    /// really have no number keys, so the advice has to hold for those too. While
    /// the text model is still loading, a scan gets no digit keys wherever the
    /// phone is, so then it says to wait.
    nonisolated static func readyStatus(for map: SurfaceMap, warmingUp: Bool = false, numbersFirst: Bool = false) -> String {
        guard !CookTimePlan.canGuideACookTime(on: map, numbersFirst: numbersFirst) else { return readyLine }
        if warmingUp { return "Almost ready. Scan again in a moment." }
        return "Missing \(spoken(CookTimePlan.missingKeys(in: map, numbersFirst: numbersFirst))). Scan again."
    }

    /// A scan that can guide a cook time. The chime after it says the same.
    nonisolated static let readyLine = "Ready."

    /// `keys` as a list to say, with "the number keys" for all of the digits.
    nonisolated private static func spoken(_ keys: [String]) -> String {
        let digits = CookTimePlan.cookTimeKeys.filter { $0.allSatisfy(\.isNumber) }
        var names = keys
        if let first = names.firstIndex(of: digits[0]), digits.allSatisfy(keys.contains) {
            names.removeAll(where: digits.contains)
            names.insert("the number keys", at: first)
        }
        return names.formatted(.list(type: .and))
    }

    func waitForWork() async { await work?.value }

    func referenceChanged() {
        let current = pipeline.panelReference?.photo.id
        guard current != knownReferenceID else { return }
        knownReferenceID = current
        DebugTrace.log("panel.changed", ["during": traceActivity])
        guard !scanning else { return }
        stopWork()
        error = nil
        status = map.map { Self.readyStatus(for: $0, numbersFirst: numbersFirst()) } ?? "Aim at the whole control panel, then scan."
    }

    /// Await this barrier before presenting diagnostics or starting replacement work.
    ///
    /// `endingGuidance: false` is for work that guides again straight away, like the
    /// next key of a plan. Cancelling the work still ends its guidance, but tracking
    /// keeps the panel instead of registering it again from the scan photo.
    @discardableResult
    func stopWork(endingGuidance: Bool = true) -> Task<Void, Never> {
        requestID = UUID()
        let previous = work
        previous?.cancel()
        // Silence immediately, even while a camera/recognizer operation unwinds.
        (pipeline.feedback as? LiveFeedbackEngine)?.stop()
        let repeating = repeatTask
        repeatTask = nil
        speaker.stop()
        currentTarget = nil
        pausedTarget = nil
        pausedAfterStep = false
        waitingForNext = false
        busy = false
        listening = false
        voiceTranscript = ""
        voiceLevel = 0
        guiding = false
        scanning = false
        plan = nil
        planNote = nil
        canMoveOn = false
        speaking = false
        let cleanup = Task {
            await previous?.value
            await repeating?.value
            if endingGuidance { await pipeline.stopGuidance() }
        }
        work = cleanup
        return cleanup
    }

    /// `aloud` is for the user's own Stop. VoiceOver reads the status out, so the
    /// line is only said without it, and the next tap cuts it off like a scan's
    /// last line. A call or Siri taking the audio stops quietly.
    func stop(aloud: Bool = false) {
        DebugTrace.log("stop", ["aloud": aloud, "during": traceActivity])
        let cleanup = stopWork()
        status = "Stopped."
        guard aloud else { return }
        let line = status
        let id = requestID
        work = Task {
            await cleanup.value
            guard requestID == id, !Task.isCancelled, active else { return }
            await sayUnlessVoiceOver(line)
        }
    }

    func returnToScanReady() {
        stopWork()
        error = nil
        if hasSelectionContent, let map {
            status = Self.readyStatus(for: map, numbersFirst: numbersFirst())
        } else {
            status = "Aim at the whole control panel, then scan."
        }
    }

    /// A scan takes up to this many photos, and no more once the next one would
    /// likely end after `scanBudget`.
    static let scanPhotos = 3
    /// Tests that count photos raise this, so a slow machine can't cut them short.
    var scanBudget: Duration = .seconds(6)

    func scan() {
        guard ready else { return }
        DebugTrace.log("scan.start", ["during": traceActivity])
        replaceWork {
            let started = ContinuousClock.now
            self.scanning = true
            defer { self.scanning = false }
            self.status = "Scanning. Hold still."
            // Said out loud while the photos are taken, not before them.
            async let cue: Void = self.sayUnlessVoiceOver("Scanning. Hold still.")
            let line: String
            do {
                line = try await self.scanForBest()
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                self.error = error.localizedDescription
                line = "Unable to complete the request. Retry or choose a button below."
            }
            DebugTrace.log("scan.result", ["line": line, "cookTimes": self.traceCookTimes, "error": self.error,
                                           "ms": DebugTrace.ms(since: started)])
            await cue
            try Task.checkCancellation()
            await self.finish(line)
        }
    }

    /// One photo's scan, ranked against the others from the same tap.
    struct ScanAttempt {
        var reference: PanelReference?
        /// Why the scan threw, when it did.
        var problem: ScanProblem?
        var guidable = false
        var missing: [String] = []
        var buttons = 0
        var warmingUp = false

        /// A scan that came back, then one that can guide, then the cook-time
        /// keys, then more buttons.
        var rank: (Int, Int, Int, Int) { (reference == nil ? 0 : 1, guidable ? 1 : 0, -missing.count, buttons) }

        /// Another photo can't do better: it guides, and has every cook-time key
        /// or can't have them until the text model has loaded.
        var isEnough: Bool { guidable && (missing.isEmpty || warmingUp) }
    }

    /// Scans new photos until one can guide and has every cook-time key, keeps the
    /// best as the panel, and returns what to say about it.
    ///
    /// Every photo is a new camera frame, but frames a second apart from the same
    /// spot look much alike. Trying again gets past the detector missing something
    /// on one frame, not a bad angle or distance, so a bad result still ends on
    /// what to change.
    private func scanForBest() async throws -> String {
        let started = ContinuousClock.now
        var best: ScanAttempt?
        var photos = 0
        defer { DebugTrace.log("scan.photos", ["photos": photos, "ms": DebugTrace.ms(since: started), "buttons": best?.buttons]) }
        for index in 0..<Self.scanPhotos {
            photos = index + 1
            let photoStarted = ContinuousClock.now
            let attempt: ScanAttempt
            do {
                attempt = try await scanOnce()
            } catch {
                DebugTrace.log("scan.photo", ["index": index, "ms": DebugTrace.ms(since: photoStarted), "error": error.localizedDescription])
                // The camera failing on a later photo leaves the ones before it.
                guard best != nil, !(error is CancellationError) else { throw error }
                try Task.checkCancellation()
                break
            }
            DebugTrace.log("scan.photo", attempt.traceFields(index: index, ms: DebugTrace.ms(since: photoStarted)))
            if best.map({ attempt.rank >= $0.rank }) ?? true { best = attempt }
            if best?.isEnough == true
                || started.duration(to: .now) + photoStarted.duration(to: .now) > scanBudget { break }
        }
        guard let best else { throw CancellationError() }
        if let reference = best.reference, pipeline.panelReference?.photo.id != reference.photo.id {
            await pipeline.replaceReference(with: reference)
            try Task.checkCancellation()
        }
        knownReferenceID = pipeline.panelReference?.photo.id

        guard let reference = best.reference else { return (best.problem ?? .scanFailed).spoken }
        guard !reference.detection.map.buttons.isEmpty else { return ScanProblem.noButtons.spoken }
        guard pipeline.canGuide else {
            return ScanProblem.after(reference.detection, photo: reference.photo, target: nil)?.spoken
                ?? "Panel outline unclear. Show all four corners and scan again."
        }
        warmUpOpenAI()
        return Self.readyStatus(for: reference.detection.map, warmingUp: best.warmingUp, numbersFirst: numbersFirst())
    }

    /// Scans one new photo. A scan that throws is a result too: the next photo may work.
    private func scanOnce() async throws -> ScanAttempt {
        let photo: PanelPhoto
        if usesCamera {
            // Always a frame from after this call, never one an earlier scan used.
            photo = try await camera.capturePanelPhoto()
        } else {
            photo = PanelPhoto(data: Data(), pixelSize: PixelSize(width: 4032, height: 3024), timestamp: Date())
        }
        try Task.checkCancellation()
        // A load still going when the scan starts can leave its keypad read with nothing.
        let loading = warmingUp()
        do {
            // Every photo tried is kept, not just the one the scan settles on.
            #if DEBUG
            let map = try await ScanArchive.shared.detectPanel(in: photo, with: pipeline)
            #else
            let map = try await pipeline.detectPanel(in: photo)
            #endif
            try Task.checkCancellation()
            let numbersFirst = self.numbersFirst()
            return ScanAttempt(reference: pipeline.panelReference, guidable: !map.buttons.isEmpty && pipeline.canGuide,
                               missing: CookTimePlan.canGuideACookTime(on: map, numbersFirst: numbersFirst) ? []
                                   : CookTimePlan.missingKeys(in: map, numbersFirst: numbersFirst),
                               buttons: map.buttons.count, warmingUp: loading)
        } catch {
            DebugTrace.log("scan.error", ["error": String(describing: error)])
            guard let problem = ScanProblem.after(error) else { throw CancellationError() }
            try Task.checkCancellation()
            return ScanAttempt(problem: problem)
        }
    }

    /// The last thing a piece of work says. The buttons work while it's said, and
    /// whatever the user does next cuts it off. VoiceOver reads the status line out
    /// itself, so this only speaks when VoiceOver is off: either way it's heard once.
    /// "Ready." is followed by a chime either way, which a tap cuts off too.
    private func finish(_ line: String) async {
        busy = false
        scanning = false
        if voiceOverRunning() {
            status = line
        } else {
            await announce(line)
        }
        if line == Self.readyLine, !Task.isCancelled { await speaker.play(.ready) }
    }

    /// Says `text` when VoiceOver is off, where nothing else would. It doesn't
    /// change the status.
    private func sayUnlessVoiceOver(_ text: String) async {
        guard !voiceOverRunning() else { return }
        await speaker.speak(text)
    }

    /// Gets a token now so the first request doesn't spend its time limit on one.
    /// This only talks to App Check. Nothing goes to the plan server during a scan.
    private func warmUpOpenAI() {
        guard let openAI else { return }
        let referenceID = pipeline.panelReference?.photo.id
        Task {
            let note: String
            do {
                _ = try await openAI.token()
                note = "OpenAI ready"
            } catch is CancellationError {
                return
            } catch {
                note = "OpenAI not ready, \(error.localizedDescription)"
            }
            DebugTrace.log("openai.token", ["note": note])
            guard pipeline.panelReference?.photo.id == referenceID, planNote == nil else { return }
            planNote = note
        }
    }

    func sayAButton() {
        guard ready else { return }
        guard let map, pipeline.canGuide else { return scanFirst(for: "voice") }
        let referenceID = pipeline.panelReference?.photo.id
        DebugTrace.log("voice.listen", ["during": traceActivity])
        replaceWork {
            let voiceRequestID = self.requestID
            self.listening = true
            self.status = "Listening..."
            let heard: VoiceRequest.Heard
            do {
                heard = try await self.listen(map) { update in
                    guard self.requestID == voiceRequestID, self.listening, !Task.isCancelled else { return }
                    switch update {
                    case .level(let level):
                        self.voiceLevel = level
                    case .transcript(let text):
                        self.voiceTranscript = text
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                // Said out loud, VoiceOver or not. The camera, the panel and the
                // buttons all still work.
                guard !Task.isCancelled else { return }
                DebugTrace.log("voice.error", ["error": error.localizedDescription, "detail": String(describing: error)])
                self.listening = false
                self.voiceTranscript = ""
                self.voiceLevel = 0
                // Like a scan's last line, a tap cuts it off.
                self.busy = false
                await self.announce("Voice isn't working. Use the buttons.")
                if !Task.isCancelled { self.error = error.localizedDescription }
                return
            }
            try Task.checkCancellation()
            DebugTrace.log("voice.heard", ["text": heard.text, "matched": heard.button != nil, "button": heard.button?.label])
            self.listening = false
            self.voiceLevel = 0
            guard self.pipeline.panelReference?.photo.id == referenceID else {
                DebugTrace.log("voice.stale", ["why": "panel changed while listening"])
                self.voiceTranscript = ""
                return
            }
            guard !heard.text.isEmpty else {
                self.voiceTranscript = ""
                await self.finish("Didn't catch that.")
                return
            }
            if self.voiceTranscript.isEmpty { self.voiceTranscript = heard.text }
            await self.routeRequest(heard, in: map, referenceID: referenceID)
        }
    }

    func submitTypedRequest(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, ready, !busy else { return }
        guard let map, pipeline.canGuide else { return scanFirst(for: "typed") }
        let referenceID = pipeline.panelReference?.photo.id
        replaceWork {
            guard self.pipeline.panelReference?.photo.id == referenceID else { return }
            self.voiceTranscript = text
            let heard = VoiceRequest.Heard(text: text, button: ButtonLookup.button(for: text, in: map))
            await self.routeRequest(heard, in: map, referenceID: referenceID)
        }
    }

    /// Said for a request when there's no panel to guide on, like a scan that
    /// came back with no outline. It used to do nothing, which to someone who
    /// can't see the screen sounds like it never heard them. Said like a scan's
    /// last line: by the app only without VoiceOver, and a tap cuts it off.
    nonisolated static let scanFirstLine = "Scan the panel first. Show all four corners."

    private func scanFirst(for request: String) {
        DebugTrace.log("request.noPanel", ["from": request, "panel": map != nil, "during": traceActivity])
        replaceWork { await self.finish(Self.scanFirstLine) }
    }

    private func routeRequest(_ heard: VoiceRequest.Heard, in map: SurfaceMap, referenceID: UUID?) async {
        switch CookTimePlan.make(for: heard.text, in: map, numbersFirst: numbersFirst()) {
        case .missing(let sentence):
            DebugTrace.log("plan.refused", ["from": "phone", "reason": sentence])
            voiceTranscript = ""
            notePhonePlan()
            await announce(sentence)
            return
        case .plan(let plan):
            notePhonePlan()
            await start(plan, referenceID: referenceID)
            return
        case nil:
            break
        }
        // Any key the phone finds wins, even its guess at the next safest one: the
        // matcher's rules, like pause never becoming Cancel, don't hold on the server.
        if let openAI = openAI, heard.button == nil, !ButtonLookup.mentionsStopping(heard.text) {
            await ask(openAI, heard.text, map: map, referenceID: referenceID)
            return
        }
        guard let button = heard.button else {
            voiceTranscript = ""
            await finish("I don't see \(heard.text).")
            return
        }
        notePhonePlan()
        await guide(button, referenceID: referenceID)
    }

    func pauseGuidance() {
        guard canPause, let target = currentTarget else { return }
        let savedPlan = plan
        let index = planIndex
        let note = planNote
        let afterStep = waitingForNext
        stopWork(endingGuidance: false)
        pausedTarget = target
        pausedAfterStep = afterStep
        plan = savedPlan
        planIndex = index
        planNote = note
        status = "Guidance paused."
    }

    func resumeGuidance() {
        guard let target = pausedTarget else { return }
        guard pipeline.panelReference?.photo.id == target.referenceID, pipeline.canGuide else {
            stopWork()
            status = "Scan the panel again to resume guidance."
            return
        }
        restartGuidance(at: target, afterStep: pausedAfterStep)
    }

    private func restartGuidance(at target: GuidancePosition, afterStep: Bool, repeating line: String? = nil) {
        let savedPlan = plan
        let index = planIndex
        let note = planNote
        replaceWork(endingGuidance: false) {
            if let savedPlan {
                if afterStep {
                    self.currentTarget = target
                    self.canMoveOn = true
                    if let line { await self.announce(line) }
                    else { await self.announce("Say next when you’re ready to move on.", showing: "Move on when you’re ready.") }
                    guard !Task.isCancelled, await self.waitForNext() else { return }
                }
                await self.walk(savedPlan, from: index + (afterStep ? 1 : 0), referenceID: target.referenceID)
            } else {
                await self.guide(target.button, referenceID: target.referenceID)
            }
        }
        plan = savedPlan
        planIndex = index
        planReferenceID = target.referenceID
        planNote = note
    }

    func repeatGuidance() {
        guard canRepeat else { return }
        if waitingForNext, let target = currentTarget {
            restartGuidance(at: target, afterStep: true, repeating: status)
        } else {
            guard repeatTask == nil else { return }
            let line = displayStatus
            let id = requestID
            repeatTask = Task {
                guard requestID == id else { return }
                defer { if requestID == id { repeatTask = nil } }
                guard canRepeat, !waitingForNext else { return }
                await speaker.speak(line)
            }
        }
    }

    private func notePhonePlan() {
        if openAI != nil { planNote = "Plan from phone" }
    }

    /// What was heard stays on screen only until it's acted on: a plan starts, or
    /// there's nothing to guide.
    private func clearHeard() {
        voiceTranscript = ""
        voiceLevel = 0
    }

    private func start(_ plan: CookTimePlan, referenceID: UUID?) async {
        clearHeard()
        DebugTrace.log("plan.start", ["steps": plan.steps.map(\.name).joined(separator: ", "), "say": plan.say, "note": planNote])
        self.plan = plan
        planIndex = 0
        planReferenceID = referenceID
        await announce(plan.say)
        await walk(plan, from: 0, referenceID: referenceID)
    }

    /// Everything the phone can't do alone, like "heat up my coffee". The model can
    /// be silently wrong, so its whole plan is said out loud before the first key.
    private func ask(_ openAI: OpenAIPlans, _ request: String, map: SurfaceMap, referenceID: UUID?) async {
        guard !CookTime.mentionsATime(request) else {
            DebugTrace.log("plan.refused", ["from": "phone", "reason": "a time it can't do"])
            clearHeard()
            notePhonePlan()
            await announce("I can do 30 seconds, a minute and a half, or 2 minutes.")
            return
        }
        DebugTrace.log("ask.start", ["request": request])
        let asked = ContinuousClock.now
        async let answer = openAI.planner.plan(request, in: map)
        await announce("One sec.")
        let plan: TaskPlan
        do {
            // Leaving this block cancels the ticks and waits for them, so one can
            // never play over what's said next.
            async let _ = tickWhileWaiting()
            plan = await answer
        }
        guard !Task.isCancelled, pipeline.panelReference?.photo.id == referenceID else {
            DebugTrace.log("ask.cancelled", ["ms": DebugTrace.ms(since: asked), "stopped": Task.isCancelled])
            return
        }
        DebugTrace.log("ask.result", ["steps": plan.steps.traceLabels, "say": plan.say, "fallback": plan.fallback?.why,
                                      "ms": DebugTrace.ms(since: asked)])

        if let fallback = plan.fallback {
            // Why OpenAI failed is on screen, not said.
            planNote = "Plan from phone, OpenAI \(fallback.why)"
            guard let button = plan.steps.first else {
                clearHeard()
                await announce(Self.notFound)
                return
            }
            await announce(plan.say)
            await guide(button, referenceID: referenceID)
            return
        }
        planNote = "Plan from OpenAI"
        guard !plan.steps.isEmpty else {
            // Nothing to guide, so a sentence like "Press 1, 0, 0" would leave a finger
            // looking on its own. Only a reason that names no key is said.
            clearHeard()
            await announce(OpenAIPlans.soundsLikeKeys(plan.say, in: map) ? Self.notFound : plan.say)
            return
        }
        guard plan.steps.count <= OpenAIPlans.maxSteps else {
            DebugTrace.log("plan.refused", ["from": "openAI", "reason": "\(plan.steps.count) steps"])
            clearHeard()
            await announce("That plan has too many steps, so I won't run it.")
            return
        }
        switch CookTimePlan.make(serverSteps: plan.steps, in: map, numbersFirst: numbersFirst()) {
        case .missing(let sentence):
            DebugTrace.log("plan.refused", ["from": "openAI", "reason": sentence])
            clearHeard()
            await announce(sentence)
        case .plan(let plan):
            await start(plan, referenceID: referenceID)
        }
    }

    /// Nothing on this panel for the request, from OpenAI or the phone.
    nonisolated static let notFound = "Sorry, I couldn't find that."

    /// A soft tick every 1.5 s, so a long wait for OpenAI doesn't sound like nothing.
    private func tickWhileWaiting() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            await speaker.play(.thinking)
        }
    }

    func choose(_ button: SurfaceMap.Button) {
        guard ready, pipeline.canGuide, map?.buttons.contains(where: { $0.id == button.id }) == true else { return }
        let referenceID = pipeline.panelReference?.photo.id
        DebugTrace.log("ui.choose", ["key": button.label, "during": traceActivity])
        replaceWork { await self.guide(button, referenceID: referenceID) }
    }

    /// Said when the tracker can't follow the scanned panel at all. Only a new
    /// scan helps, so guidance ends, and so does a plan.
    nonisolated static let cannotFollow = "The phone can't follow this panel. Scan again."

    private func guide(_ button: SurfaceMap.Button, referenceID: UUID?) async {
        guard pipeline.panelReference?.photo.id == referenceID, !Task.isCancelled else { return }
        currentTarget = GuidancePosition(button: button, referenceID: referenceID)
        guiding = true
        // A plan says what to do on arrival itself, so its keys only get the chime.
        (pipeline.feedback as? LiveFeedbackEngine)?.speaksArrival = plan == nil
        status = "Guiding to \(button.label ?? "selected button"). Keep the panel in view and move your finger toward the target."
        // A child task, so Stop and Next cancel the reminders as they cancel this
        // work, not once guidance has finished unwinding.
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.remindWhileQuiet() }
            await pipeline.guide(to: button)
            group.cancelAll()
        }
        DebugTrace.log("key.end", ["key": button.label, "how": traceGuidanceEnd, "step": plan.map { _ in planIndex }])
        guard !Task.isCancelled, pipeline.panelReference?.photo.id == referenceID else { return }
        guiding = false
        // The tracking error is a developer's reason. Say what to do instead, out
        // loud, because guidance ends without a sound.
        if pipeline.trackingError != nil {
            currentTarget = nil
            canMoveOn = false
            await announce(Self.cannotFollow)
            return
        }
        status = pipeline.guidanceArrived ? "Reached \(button.label ?? "the selected button")."
            : "Guidance ended. Choose the button to retry, or scan again."
    }

    /// Guidance goes quiet while it can't see the panel or the finger, and would
    /// stay quiet until Stop. After `reminderDelay` of that, says what's missing,
    /// and again every half as long again while it goes on: 4 s, then every 6 s.
    /// Runs only while guiding, so it never talks over the plan's own sentences.
    private func remindWhileQuiet() async {
        var quiet: (gap: String, since: ContinuousClock.Instant, reminded: Bool)?
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
            guard let gap = pipeline.guidanceGap, !Task.isCancelled else {
                quiet = nil
                continue
            }
            // Something else missing starts the wait over, so its reminder can't
            // land on feedback's own word about it, like the loss said at 0.4 s.
            guard let current = quiet, current.gap == gap else {
                quiet = (gap, .now, false)
                continue
            }
            let wait = current.reminded ? reminderDelay * 3 / 2 : reminderDelay
            guard current.since.duration(to: .now) >= wait else { continue }
            DebugTrace.log("guide.reminder", ["gap": gap, "again": current.reminded])
            await say(Self.reminder(for: gap, inPlan: plan != nil, again: current.reminded), whileStill: gap)
            quiet = (gap, .now, true)
        }
    }

    /// In a plan, a finger taken away after pressing the key, before arrival
    /// fired, ends up here. Saying next does nothing until guidance ends, so
    /// from the second reminder on, say how to move on.
    nonisolated static func reminder(for gap: String, inPlan: Bool, again: Bool) -> String {
        if gap == ContourPipeline.panelLost { return "Can't see the panel." }
        return inPlan && again ? "Can't see your finger. Pressed it? Tap Move on." : "Can't see your finger."
    }

    /// Stops talking as soon as `gap` is over: guidance has a direction again, or
    /// something else is missing. The reminder and the guidance voice then never
    /// talk over each other, and a reminder is never about the wrong thing.
    private func say(_ text: String, whileStill gap: String) async {
        let watch = Task {
            while !Task.isCancelled, pipeline.guidanceGap == gap {
                try? await Task.sleep(for: .milliseconds(100))
            }
            if !Task.isCancelled { speaker.stop() }
        }
        await speaker.speak(text)
        watch.cancel()
        await watch.value
    }

    /// Moves on from the current key once its guidance has started, and through
    /// everything said about it after. Nothing detects a press, and arrival may
    /// never trigger, so this works then. Before that, a tap would skip a key
    /// nobody has heard about yet.
    func next() {
        guard let plan, canMoveOn else {
            DebugTrace.log("plan.next.ignored", ["inPlan": plan != nil, "during": traceActivity])
            return
        }
        let referenceID = planReferenceID
        let note = planNote
        let following = planIndex + 1
        DebugTrace.log("plan.next", ["from": planIndex, "key": plan.steps.dropFirst(planIndex).first?.name, "during": traceActivity])
        guard following < plan.steps.count else {
            replaceWork { await self.announce("That was the last key.") }
            planNote = note
            return
        }
        replaceWork(endingGuidance: false) { await self.walk(plan, from: following, referenceID: referenceID) }
        // Replacing the work ended the plan. This is the same plan, one key on, and
        // `canMoveOn` stays off until that key is guided, so a second tap does nothing.
        self.plan = plan
        planIndex = following
        planNote = note
    }

    /// One key at a time. Stop, a rescan and `next` all cancel this work, so a
    /// cancelled step just returns.
    private func walk(_ plan: CookTimePlan, from first: Int, referenceID: UUID?) async {
        for index in first..<plan.steps.count {
            // Until this key is guided, a tap would skip it.
            canMoveOn = false
            guard pipeline.panelReference?.photo.id == referenceID else {
                DebugTrace.log("plan.end", ["how": "panelChanged", "step": index])
                self.plan = nil
                return
            }
            planIndex = index
            currentTarget = nil
            let step = plan.steps[index]
            DebugTrace.log("plan.step", ["step": index, "key": step.name])
            // The read-back just named the first key, so guidance starts at once.
            // The screen keeps the step number.
            if index > 0 { await announce("Now \(step.name).", showing: plan.progress(at: index)) }
            if !Task.isCancelled { canMoveOn = true }
            await guide(step.button, referenceID: referenceID)
            guard !Task.isCancelled else { return }
            guard pipeline.panelReference?.photo.id == referenceID else {
                DebugTrace.log("plan.end", ["how": "panelChanged", "step": index])
                self.plan = nil
                return
            }
            // Every key after this one would fail the same way, and `guide` has
            // said to scan again.
            guard pipeline.trackingError == nil else {
                DebugTrace.log("plan.end", ["how": "cannotTrack", "step": index])
                self.plan = nil
                return
            }
            let reached = pipeline.guidanceArrived
            // After the last key there's nowhere to move on to, and a tap mustn't
            // cut off the instruction to press it.
            if index == plan.steps.count - 1 { canMoveOn = false }
            await quietFeedback()
            guard index < plan.steps.count - 1 else {
                await announce(reached ? "Press \(step.name). Done." : "Lost \(step.name). That was the last key.")
                DebugTrace.log("plan.end", ["how": reached ? "done" : "lostLastKey", "step": index])
                if !Task.isCancelled { self.plan = nil }
                return
            }
            // Only the first key says how to move on. Once the user knows, "Press
            // it." is enough, and the microphone still listens for next. A number
            // is tapped where holding it starts Express Cook.
            let press = plan.tapsNumbers && step.name.allSatisfy(\.isNumber) ? "Tap" : "Press"
            let said = reached ? (index == 0 ? "\(press) it, then say next." : "\(press) it.")
                : "Lost \(step.name). Say next to move on."
            // The screen names the key and leaves out the word: VoiceOver can read
            // this text aloud while the microphone is open.
            let lead = reached ? "\(press) \(step.name)" : "Guidance ended before \(step.name)"
            await announce(said, showing: "\(lead). Listening to move on.")
            // The first key's line ends on the word the microphone listens for. On
            // AirPods, or in a room with echo, its tail can still be heard once the
            // microphone opens, and would skip the first key before it's pressed.
            if reached && index == 0 { try? await Task.sleep(for: Self.echoOfNext) }
            guard await waitForNext() else { return }
        }
    }

    /// Lets the arrival chime finish, then goes silent so the microphone only
    /// hears the user. At most 3 s, in case it never reports finishing.
    private func quietFeedback() async {
        guard let live = pipeline.feedback as? LiveFeedbackEngine else { return }
        for _ in 0..<60 where (live.voice.isSpeaking || live.audio.isPlayingSuccess) && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
        live.stop()
    }

    /// More quiet after "Press it, then say next.", on top of the speaker's own
    /// 250 ms, before the microphone opens.
    nonisolated static let echoOfNext: Duration = .milliseconds(700)

    nonisolated static let cannotListen = "Can't listen. Tap Move on at the bottom of the screen."

    /// Listens until "next" is heard. False if this work was cancelled instead.
    /// Failing to listen doesn't end the plan, because the Next button still works.
    private func waitForNext() async -> Bool {
        let id = requestID
        waitingForNext = true
        listening = true
        defer {
            if requestID == id {
                listening = false
                waitingForNext = false
            }
        }
        var toldTheUser = false
        while !Task.isCancelled {
            DebugTrace.log("next.listen")
            do {
                if try await listenForNext() {
                    DebugTrace.log("next.heard")
                    return !Task.isCancelled
                }
                DebugTrace.log("next.notHeard")
            } catch is CancellationError {
                return false
            } catch {
                // A recognizer can fail its own way when it's cancelled. That's
                // Stop or Next, and what they put on screen stays.
                guard !Task.isCancelled else { return false }
                DebugTrace.log("next.error", ["error": error.localizedDescription])
                status = "Can't listen: \(error.localizedDescription) Use the button to move on."
                // VoiceOver stays quiet during a plan, so the screen alone would
                // leave someone saying "next" to nothing. The microphone is closed.
                // The button is named the way VoiceOver reads it.
                if !toldTheUser {
                    toldTheUser = true
                    await announce(Self.cannotListen, showing: status)
                }
            }
            // The microphone has to reopen, so don't spin if it ends straight away.
            try? await Task.sleep(for: .seconds(1))
        }
        return false
    }

    /// Shows `text` and says it out loud, whether or not VoiceOver is on, and
    /// returns once it's finished.
    private func announce(_ text: String, showing shown: String? = nil) async {
        guard !Task.isCancelled else { return }
        speaking = true
        if let repeatTask {
            speaker.stop()
            await repeatTask.value
        }
        guard !Task.isCancelled else { return }
        status = shown ?? text
        await speaker.speak(text)
        if !Task.isCancelled { speaking = false }
    }

    private func replaceWork(endingGuidance: Bool = true, _ operation: @escaping @MainActor () async throws -> Void) {
        let cleanup = stopWork(endingGuidance: endingGuidance)
        let id = UUID()
        requestID = id
        busy = true
        error = nil
        work = Task {
            await cleanup.value
            guard requestID == id, !Task.isCancelled, active else { return }
            defer {
                if requestID == id {
                    if listening {
                        voiceTranscript = ""
                        voiceLevel = 0
                    }
                    busy = false
                    listening = false
                    guiding = false
                    canMoveOn = false
                }
            }
            do { try await operation() }
            catch is CancellationError { }
            catch {
                guard requestID == id, !Task.isCancelled else { return }
                DebugTrace.log("work.error", ["error": error.localizedDescription])
                self.error = error.localizedDescription
                status = "Unable to complete the request. Retry or choose a button below."
            }
        }
    }
}
