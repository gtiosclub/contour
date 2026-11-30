#if DEBUG
import ContourCore
import ContourMocks
import SwiftUI
import Tracking

struct TrackingDebugView: View {
    let camera: CameraService
    let pipeline: ContourPipeline
    @State private var model: TrackingDebugModel
    @State private var comparison: TrackingComparisonModel
    @State private var showOverlay = true
    @State private var showReferenceSetup = false
    @State private var showManualSetup = false
    @State private var manualPhoto: PanelPhoto?
    @State private var capture: Task<Void, Never>?
    @State private var capturing = false
    @State private var captureError: String?
    @State private var manualReference = ManualReferenceState()
    @Environment(\.scenePhase) private var scenePhase

    init(camera: CameraService, pipeline: ContourPipeline) {
        self.camera = camera
        self.pipeline = pipeline
        _model = State(initialValue: TrackingDebugModel(sessionFactory: pipeline.sessionFactory))
        _comparison = State(initialValue: TrackingComparisonModel(
            supportsManualExposure: !camera.usesWorldTracking,
            setExposure: { try await camera.setExposureBias($0) },
            requestSettings: { method, options in
                pipeline.requestTrackingSettings(method: method, options: options)
            }))
    }

    private struct RunID: Hashable {
        let reference: UUID?; let active: Bool
        let method: PanelTrackingMethod; let options: FeatureTrackingOptions
        let cameraRevision: Int
    }
    private var runID: RunID {
        RunID(reference: manualReference.reference?.photo.id, active: scenePhase == .active,
              method: pipeline.trackingMethod, options: pipeline.featureOptions,
              cameraRevision: camera.status.revision)
    }

    private var distanceToTarget: Double? {
        guard let frame = model.trackingFrame, frame.trackingQuality != .lost,
              let finger = frame.fingertip,
              let targetID = manualReference.selectedTargetID,
              let target = manualReference.reference?.detection.map.buttons.first(where: { $0.id == targetID })
        else { return nil }
        let distance = finger.distance(to: target.bounds.center)
        return distance.isFinite ? distance : nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    Label(trackingStatus, systemImage: "scope")
                        .font(.headline)
                    livePreview
                    Toggle("Show tracking overlay", isOn: $showOverlay)
                    if showOverlay {
                        Text("Yellow panel · Green fingertip · Cyan buttons · Orange target")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .contourCard()

                VStack(alignment: .leading, spacing: 10) {
                    Text("Panel Reference").font(.headline).accessibilityAddTraits(.isHeader)
                    Button(capturing ? "Capturing…" : "Capture Panel Reference") { capturePanel() }
                        .buttonStyle(ContourActionStyle()).disabled(capturing)
                    if let reference = manualReference.reference {
                        Picker("Target", selection: Binding(
                            get: { manualReference.selectedTargetID },
                            set: { manualReference.selectTarget($0) }
                        )) {
                            Text("No target").tag(UUID?.none)
                            ForEach(reference.detection.map.buttons) { button in
                                Text(button.label ?? "Unlabelled").tag(Optional(button.id))
                            }
                        }
                        LabeledContent("Distance to target") {
                            if let distance = distanceToTarget {
                                Text("\(distance.formatted(.number.precision(.fractionLength(3)))) panel units")
                                    .monospacedDigit()
                            } else {
                                Text("Unavailable").foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Text("Fingertip only. Capture a reference to track the panel and select a target.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if let captureError { Text(captureError).foregroundStyle(.red) }
                }
                .contourCard()

                DisclosureGroup("Tracking Evidence") {
                    VStack(alignment: .leading, spacing: 10) {
                        LabeledContent("Processed frames", value: "\(model.framesProcessed)")
                        if let frame = model.trackingFrame {
                            LabeledContent("Panel confidence", value: frame.panel.confidence.formatted(.percent))
                            if let point = frame.fingertip {
                                LabeledContent("Fingertip") {
                                    Text("x \(point.x.formatted(.number.precision(.fractionLength(3)))), y \(point.y.formatted(.number.precision(.fractionLength(3))))")
                                        .monospacedDigit()
                                }
                            }
                        }
                        if let latency = model.latency {
                            LabeledContent("Capture-to-display age", value: "\(Int(latency * 1_000)) ms")
                        }
                        if let assessment = model.displayedFrame?.assessment {
                            Text(assessment.reason.message).font(.callout)
                        }
                        TrackingEvidenceView(evidence: TrackingEvidence(sample: model.displayedFrame?.sample))
                    }
                    .padding(.top, 12)
                }
                .contourCard()

                DisclosureGroup("Tracking Configuration") {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("Tracking method", selection: Binding(
                            get: { pipeline.trackingMethod },
                            set: { requestSettings(method: $0, options: pipeline.featureOptions) }
                        )) {
                            ForEach(PanelTrackingMethod.allCases, id: \.self) { method in
                                Text(method.rawValue).tag(method)
                            }
                        }
                        Toggle("Exclude bright highlights", isOn: Binding(
                            get: { pipeline.featureOptions.excludeHighlights },
                            set: { value in
                                var options = pipeline.featureOptions
                                options.excludeHighlights = value
                                requestSettings(method: pipeline.trackingMethod, options: options)
                            }
                        ))
                        Toggle("Enhance contrast", isOn: Binding(
                            get: { pipeline.featureOptions.normalizeContrast },
                            set: { value in
                                var options = pipeline.featureOptions
                                options.normalizeContrast = value
                                requestSettings(method: pipeline.trackingMethod, options: options)
                            }
                        ))
                        if let trackingError = pipeline.trackingError {
                            Text(trackingError).foregroundStyle(.red)
                        }
                        exposureControls
                        Button("Prepare Microwave Fixture Reference") { showReferenceSetup = true }
                            .frame(minHeight: 44)
                        Text("Use the fixture reference with the supplied six-button layout.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding(.top, 12)
                }
                .contourCard()
            }
            .padding(ContourScreenStyle.padding)
        }
        .background(ContourScreenStyle.background.ignoresSafeArea())
        .safeAreaInset(edge: .top, spacing: 0) { ContourPageHeader(title: "Live Tracking") }
        .toolbar(.hidden, for: .navigationBar)
        .tint(ContourScreenStyle.yellow)
        .sheet(isPresented: $showManualSetup) {
            NavigationStack {
                if let photo = manualPhoto {
                    ManualTrackingSetupView(photo: photo) { reference in
                        await use(reference)
                    }
                }
            }
        }
        .sheet(isPresented: $showReferenceSetup) {
            NavigationStack {
                ManualReferenceSetupView(layout: MockSurfaceMaps.microwave,
                    layoutName: "six-button microwave fixture") { reference in
                        Task { await use(reference) }
                    }
            }
        }
        .onAppear {
            if let reference = pipeline.panelReference, reference.detection.quad != .fullFrame {
                manualReference.replace(with: reference)
                manualReference.selectTarget(reference.detection.map.buttons.first?.id)
            }
        }
        .task(id: runID) {
            guard runID.active else { model.clearDisplayedResults(); return }
            await model.run(camera: camera, reference: manualReference.reference,
                            method: pipeline.trackingMethod, options: pipeline.featureOptions)
        }
        .onDisappear {
            capture?.cancel()
            comparison.resetExposure()
        }
        .onChange(of: camera.status.revision) { _, _ in comparison.resetExposure() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { capture?.cancel() }
        }
    }

    private var trackingStatus: String {
        if let error = model.error { return error }
        if manualReference.reference == nil {
            if model.displayedFrame == nil { return "Waiting for camera frames…" }
            return model.displayedFrame?.diagnostics.fingertip == nil ? "Fingertip not detected" : "Fingertip detected"
        }
        guard let frame = model.trackingFrame else { return "Waiting for tracking…" }
        return "Tracking quality: \(frame.trackingQuality.rawValue.capitalized)"
    }

    @ViewBuilder
    private var livePreview: some View {
        if let displayed = model.displayedFrame {
            TrackingImageView(
                image: displayed.image,
                quad: showOverlay ? displayed.panelQuad : nil,
                fingertip: showOverlay ? displayed.diagnostics.fingertip : nil,
                buttons: showOverlay ? manualReference.reference?.detection.map.buttons ?? [] : [],
                targetID: manualReference.selectedTargetID,
                acceptedFeaturePoints: showOverlay ? model.acceptedFeaturePoints : []
            )
            .frame(maxHeight: 420)
            .background(.black, in: RoundedRectangle(cornerRadius: 10))
            .clipShape(.rect(cornerRadius: 10))
        } else {
            RoundedRectangle(cornerRadius: 10)
                .fill(.black)
                .frame(height: 230)
                .overlay { Image(systemName: "viewfinder").font(.largeTitle).foregroundStyle(.secondary) }
                .accessibilityHidden(true)
        }
    }

    private func use(_ reference: PanelReference) async {
        await pipeline.replaceReference(with: reference)
        guard !Task.isCancelled, pipeline.panelReference?.photo.id == reference.photo.id else { return }
        model.clearDisplayedResults()
        manualReference.replace(with: reference)
        manualReference.selectTarget(reference.detection.map.buttons.first?.id)
    }

    private func requestSettings(method: PanelTrackingMethod, options: FeatureTrackingOptions) {
        comparison.requestSettings(method: method, options: options)
    }

    private var exposureControls: some View {
        GroupBox("Exposure comparison") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    ForEach(CameraService.exposurePresets, id: \.self) { bias in
                        Button("\(bias.formatted(.number.precision(.fractionLength(1)))) EV") {
                            Task { await comparison.applyExposure(bias) }
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .disabled(!model.running || !comparison.supportsManualExposure || comparison.isApplyingExposure)
                if camera.usesWorldTracking {
                    Text("ARKit owns exposure during world tracking; manual presets are unavailable.")
                } else if let applied = comparison.appliedExposure {
                    Text("Applied bias: \(applied.formatted(.number.precision(.fractionLength(1)))) EV (device limits may clamp the request).")
                } else if comparison.automaticExposureConfirmed {
                    Text("Camera reports automatic exposure.")
                } else {
                    Text("Exposure has not been adjusted in this session.")
                }
                if let error = comparison.exposureError { Text(error).foregroundStyle(.red) }
                Text("Lower exposure can help compare bright highlights; it does not prove glare has been removed.")
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func capturePanel() {
        capturing = true
        captureError = nil
        capture = Task {
            defer { capturing = false }
            do {
                let photo = try await camera.capturePanelPhoto()
                try Task.checkCancellation()
                manualPhoto = photo
                showManualSetup = true
            } catch is CancellationError {
            } catch {
                captureError = error.localizedDescription
            }
        }
    }
}
#endif
