import AVFoundation
import ContourCore
import ContourFeedback
import SwiftUI
import Tracking
import UIKit

/// Practice uses camera-image coordinates only. The center is visible in either an
/// aspect-fit or aspect-fill preview, and positive y is down in both systems.
struct PracticeGuidance {
    static let target = ImagePoint(x: 0.5, y: 0.5)
    static let radius = 0.07
    private var enteredAt: Date?
    private var lastSample: Date?

    mutating func reset() {
        enteredAt = nil
        lastSample = nil
    }

    mutating func update(fingertip: ImagePoint?, timestamp: Date, imageAspectRatio: Double = 1) -> GuidanceState {
        guard let fingertip, (0...1).contains(fingertip.x), (0...1).contains(fingertip.y) else {
            reset()
            return GuidanceState(timestamp: timestamp, vector: nil)
        }
        if let lastSample {
            let interval = timestamp.timeIntervalSince(lastSample)
            if interval < 0 || interval > 0.35 { enteredAt = nil }
        }
        lastSample = timestamp
        let xScale = max(1, imageAspectRatio)
        let yScale = max(1, 1 / imageAspectRatio)
        let offset = PanelVector(dx: (Self.target.x - fingertip.x) * xScale,
                                 dy: (Self.target.y - fingertip.y) * yScale)
        if offset.magnitude <= Self.radius {
            let entry = enteredAt ?? timestamp
            enteredAt = entry
            if timestamp.timeIntervalSince(entry) >= 0.55 { return .outcome(.arrived, at: timestamp) }
            return GuidanceState(timestamp: timestamp, vector: .onTarget)
        }
        enteredAt = nil
        let vector = GuidanceVector(direction: offset.normalized ?? .zero,
                                    normalizedDistance: offset.magnitude / hypot(xScale, yScale))
        return GuidanceState(timestamp: timestamp, vector: vector)
    }
}

struct LivePracticeView: View {
    let camera: CameraService
    let prepare: () async -> Void

    private enum Phase { case ready, listening, guiding, paused, arrived }
    private struct PreviewFrame {
        let image: CGImage
        let fingertip: ImagePoint?
    }
    private struct RunID: Equatable {
        let revision: Int
        let active: Bool
    }

    private static let target = SurfaceMap.Button(
        label: "Target", bounds: PanelRect(x: 0.43, y: 0.43, width: 0.14, height: 0.14), confidence: 1)
    private static let map = SurfaceMap(buttons: [target], confidence: 1)

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(FeedbackPreferenceKeys.audio) private var sound = true
    @AppStorage(FeedbackPreferenceKeys.voice) private var voice = true
    @AppStorage(FeedbackPreferenceKeys.voiceSpeed) private var speed = GuidanceVoiceSpeed.normal
    @AppStorage(FeedbackPreferenceKeys.haptics) private var haptics = true
    @AppStorage(FeedbackPreferenceKeys.intensity) private var intensity = 0.85
    @State private var phase = Phase.ready
    @State private var prepared = false
    @State private var preview: PreviewFrame?
    @State private var cameraUnavailable = false
    @State private var message: String?
    @State private var transcript = ""
    @State private var typedRequest = ""
    @State private var showTyping = false
    @State private var showButtons = false
    @State private var requestWork: Task<Void, Never>?
    @State private var instructionWork: Task<Void, Never>?
    @State private var missingFingerSince: Date?
    @State private var promptedForFinger = false
    @State private var speaking = false
    @State private var guidance = PracticeGuidance()
    @State private var feedback = LiveFeedbackEngine()
    @State private var speaker = PlanSpeaker()

    var body: some View {
        VStack(spacing: 0) {
            ContourPageHeader(title: "Practice Guidance")
            previewArea
            controls
        }
        .background(ContourScreenStyle.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .preferredColorScheme(.dark)
        .tint(ContourScreenStyle.yellow)
        .task {
            await prepare()
            if !Task.isCancelled {
                prepared = true
                announceInstruction(Self.openingInstruction)
            }
        }
        .task(id: RunID(revision: camera.status.revision, active: prepared && scenePhase != .background)) {
            guard prepared, scenePhase != .background else {
                preview = nil
                suspendPractice()
                return
            }
            await streamPreview()
        }
        .onDisappear { suspendPractice() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notice in
            if AppLifecycle.audioWasTaken(notice.userInfo) { suspendPractice() }
        }
        .onChange(of: camera.status.isInterrupted) { _, interrupted in
            if interrupted {
                preview = nil
                suspendPractice()
            }
        }
        .onChange(of: camera.status.error) { _, error in
            if error != nil { suspendPractice() }
        }
        .onChange(of: sound) { _, _ in applyPreferences() }
        .alert("Type Instead", isPresented: $showTyping) {
            TextField("Find Target", text: $typedRequest)
            Button("Ask") { submit(typedRequest) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var previewArea: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                if let preview, camera.status.error == nil, !camera.status.isInterrupted {
                    let scale = min(geometry.size.width / CGFloat(preview.image.width),
                                    geometry.size.height / CGFloat(preview.image.height))
                    let width = CGFloat(preview.image.width) * scale
                    let height = CGFloat(preview.image.height) * scale
                    Image(decorative: preview.image, scale: 1)
                        .resizable()
                        .frame(width: width, height: height)
                        .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                    let targetSize = min(width, height) * PracticeGuidance.radius * 2
                    Circle()
                        .strokeBorder(.black, lineWidth: 7)
                        .overlay { Circle().strokeBorder(ContourScreenStyle.yellow, lineWidth: 4) }
                        .frame(width: targetSize, height: targetSize)
                        .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                    if let fingertip = preview.fingertip {
                        Circle()
                            .strokeBorder(.black, lineWidth: 6)
                            .overlay { Circle().strokeBorder(.cyan, lineWidth: 3) }
                            .frame(width: 22, height: 22)
                            .position(x: geometry.size.width / 2 + (fingertip.x - 0.5) * width,
                                      y: geometry.size.height / 2 + (fingertip.y - 0.5) * height)
                    }
                }
            }
            .clipped()
        }
        .accessibilityHidden(true)
    }

    private static let openingInstruction = "Point the rear camera at a table. Tap Ask and say Find Target, or choose Buttons."
    private static let fingerInstruction = "Extend your index finger over the table in view of the rear camera."
    private static let finishedInstruction = "To use Contour with an appliance, frame the whole panel and tap Scan Panel. When following guidance, keep your fingertip in contact with the surface and slide it along the panel."

    private var instruction: String {
        if let message { return message }
        if camera.status.isInterrupted { return "Camera interrupted. Resume when the camera returns." }
        if cameraUnavailable || camera.status.error != nil { return "Camera unavailable. Check camera access and reopen Practice Guidance." }
        switch phase {
        case .ready: return Self.openingInstruction
        case .listening: return transcript.isEmpty ? "Listening for “Find Target”…" : transcript
        case .guiding:
            return preview?.fingertip == nil ? Self.fingerInstruction
                : feedback.instructionText
        case .paused: return "Guidance paused."
        case .arrived: return "Target reached. \(Self.finishedInstruction)"
        }
    }

    private var controls: some View {
        ViewThatFits(in: .vertical) {
            controlContent.fixedSize(horizontal: false, vertical: true)
            ScrollView { controlContent }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(ContourScreenStyle.background,
                    in: UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28))
    }

    private var controlContent: some View {
        VStack(spacing: 10) {
            Text(instruction)
                .font(.contour(.headline, weight: .semibold))
                .multilineTextAlignment(.center)

            if phase == .arrived {
                Button("Done") { dismiss() }
                    .buttonStyle(ContourActionStyle())
            } else if phase == .guiding || phase == .paused {
                HStack(alignment: .top, spacing: 8) {
                    control("Repeat", icon: "repeat", action: repeatInstruction)
                        .disabled(phase == .paused || speaking)
                        .frame(maxWidth: .infinity)
                    control(phase == .paused ? "Resume" : "Pause",
                            icon: phase == .paused ? "play.fill" : "pause.fill", primary: true) {
                        if phase == .paused {
                            guidance.reset()
                            phase = .guiding
                        } else {
                            suspendPractice()
                        }
                    }
                    control("Done", icon: "checkmark") { dismiss() }
                        .frame(maxWidth: .infinity)
                }
            } else {
                HStack(alignment: .top, spacing: 8) {
                    control(sound ? "Sound On" : "Sound Off",
                            icon: sound ? "speaker.wave.2.fill" : "speaker.slash.fill") { sound.toggle() }
                        .frame(maxWidth: .infinity)
                    control(phase == .listening ? "Stop" : "Ask",
                            icon: phase == .listening ? "stop.fill" : "mic.fill", primary: true) {
                        if phase == .listening { suspendPractice() }
                        else { listen() }
                    }
                    control("Buttons", icon: "square.grid.3x3.square") { showButtons.toggle() }
                        .disabled(phase == .listening)
                        .frame(maxWidth: .infinity)
                }
                if showButtons && phase == .ready {
                    Button("Target") { startGuiding() }
                        .buttonStyle(ContourActionStyle(primary: false))
                }
                if phase == .ready {
                    Button {
                        typedRequest = ""
                        showTyping = true
                    } label: {
                        Label("Type Instead", systemImage: "keyboard")
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func control(_ title: String, icon: String, primary: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ContourCameraActionIcon(symbol: icon, diameter: primary ? 80 : 48,
                                        fill: primary ? ContourScreenStyle.yellow : nil,
                                        ink: primary ? ContourScreenStyle.ink : .white)
                Text(title).font(.contour(.callout, weight: .semibold))
                    .foregroundStyle(primary ? ContourScreenStyle.yellow : .white)
            }
            .multilineTextAlignment(.center)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func applyPreferences() {
        feedback.setChannels(audio: sound, voice: voice, haptics: haptics,
                             intensity: intensity, voiceRate: speed.multiplier)
    }

    private func streamPreview() async {
        let processor = FingertipFrameProcessor()
        let renderer = FrameImageRenderer()
        applyPreferences()
        cameraUnavailable = false
        let clock = ContinuousClock()
        for await frame in await camera.cameraFrames() {
            guard !Task.isCancelled else { return }
            let tick = clock.now
            let detection = await processor.process(frame)
            guard !Task.isCancelled else { return }
            if let image = await renderer.previewImage(for: frame), !Task.isCancelled {
                let fingertip = detection.fingertip.flatMap { point in
                    (0...1).contains(point.x) && (0...1).contains(point.y) ? point : nil
                }
                preview = PreviewFrame(image: image, fingertip: fingertip)
                if phase == .guiding && !speaking && !camera.status.isInterrupted && camera.status.error == nil {
                    guard scenePhase == .active else {
                        guidance.reset()
                        feedback.stop()
                        continue
                    }
                    let state = guidance.update(fingertip: fingertip, timestamp: frame.timestamp,
                                                imageAspectRatio: Double(image.width) / Double(image.height))
                    if state.outcome == .arrived {
                        phase = .arrived
                        await feedback.present(state)
                        announceInstruction(voice ? Self.finishedInstruction : instruction, afterArrivalCue: voice)
                    } else {
                        await feedback.present(state)
                        announceMissingFingerIfNeeded(fingertip, at: frame.timestamp)
                    }
                }
            } else if !Task.isCancelled {
                preview = nil
                guidance.reset()
                feedback.stop()
            }
            try? await clock.sleep(until: tick.advanced(by: .milliseconds(75)))
        }
        guard !Task.isCancelled else { return }
        preview = nil
        cameraUnavailable = true
        suspendPractice()
    }

    private func listen() {
        stopInstruction()
        message = nil
        transcript = ""
        phase = .listening
        requestWork = Task {
            do {
                let heard = try await VoiceRequest().listen(for: Self.map) { progress in
                    guard !Task.isCancelled, phase == .listening else { return }
                    if case .transcript(let text) = progress { transcript = text }
                }
                guard !Task.isCancelled, phase == .listening else { return }
                if heard.button?.id == Self.target.id { startGuiding() }
                else { submit(heard.text) }
            } catch {
                guard !Task.isCancelled, phase == .listening else { return }
                phase = .ready
                message = "Voice request unavailable. Use Type Instead or Buttons."
            }
        }
    }

    private func submit(_ input: String) {
        if ButtonLookup.button(for: input, in: Self.map)?.id == Self.target.id {
            startGuiding()
        } else {
            phase = .ready
            message = "Try “Find Target,” or pick Target from Buttons."
        }
    }

    private func startGuiding() {
        stopInstruction()
        missingFingerSince = nil
        promptedForFinger = false
        message = nil
        showButtons = false
        guidance.reset()
        phase = .guiding
    }

    private func announceMissingFingerIfNeeded(_ fingertip: ImagePoint?, at timestamp: Date) {
        if fingertip != nil {
            missingFingerSince = nil
            promptedForFinger = false
            return
        }
        let since = missingFingerSince ?? timestamp
        missingFingerSince = since
        if !promptedForFinger && timestamp.timeIntervalSince(since) >= 0.75 {
            promptedForFinger = true
            announceInstruction(Self.fingerInstruction)
        }
    }

    private func announceInstruction(_ line: String, afterArrivalCue: Bool = false, requested: Bool = false) {
        let voiceOver = UIAccessibility.isVoiceOverRunning
        guard voiceOver || voice || requested else { return }
        stopInstruction()
        speaking = true
        if phase == .guiding {
            guidance.reset()
            feedback.stop()
        }
        instructionWork = Task {
            if afterArrivalCue {
                for _ in 0..<60 where feedback.voice.isSpeaking && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
            guard !Task.isCancelled else { return }
            if voiceOver {
                UIAccessibility.post(notification: .announcement, argument: line)
                if phase == .guiding { try? await Task.sleep(for: .seconds(3)) }
            } else {
                await speaker.speak(line)
            }
            if !Task.isCancelled { speaking = false }
        }
    }

    private func stopInstruction() {
        instructionWork?.cancel()
        instructionWork = nil
        speaker.stop()
        speaking = false
    }

    private func repeatInstruction() {
        guard phase == .guiding, !speaking else { return }
        announceInstruction(instruction, requested: true)
    }

    private func suspendPractice() {
        requestWork?.cancel()
        requestWork = nil
        stopInstruction()
        feedback.stop()
        guidance.reset()
        missingFingerSince = nil
        promptedForFinger = false
        if phase == .listening { phase = .ready }
        if phase == .guiding { phase = .paused }
    }
}
