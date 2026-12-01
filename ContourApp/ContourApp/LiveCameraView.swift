//
//  liveCameraView.swift
//  ContourApp
//
//  Created by Evan on 9/26/26.
//

import ContourCore
import ContourFeedback
import SwiftUI
import UIKit

struct LiveCameraView: View {
    let camera: CameraService
    let pipeline: ContourPipeline
    let experience: CameraLaunchModel
    @AccessibilityFocusState private var statusFocused: Bool
    @State private var sidePage: SidePage?
    @State private var helpPages: [HelpPage] = []
    @Environment(\.layoutDirection) private var layoutDirection

    private enum SidePage {
        case settings, help

        var comesFromLeft: Bool { self == .settings }
    }

    private enum HelpPage: Hashable { case status, developerTools }

    private var openDeveloperToolsFromHelp: (() -> Void)? {
        #if DEBUG
        return {
            Task {
                experience.stop()
                await experience.waitForWork()
                if sidePage == .help && helpPages.isEmpty { helpPages.append(.developerTools) }
            }
        }
        #else
        return nil
        #endif
    }

    @State private var showTypedRequest = false
    @State private var typedRequest = ""
    @FocusState private var typedRequestFocused: Bool
    @AppStorage(FeedbackPreferenceKeys.audio) private var soundEnabled = true
    @State private var attemptedScan = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var didLaunch = false
    @State private var cameraLaunchUnavailable = false
    @State private var restartingCamera = false
    @State private var headerBounds: CGRect = .zero
    @State private var trayTop: CGFloat = 0
    @State private var displayedButtons: [SurfaceMap.Button] = []
    @State private var displayedReferenceID: UUID?
    @State private var scanWasInFlight = false
    @State private var scanRequestID = UUID()
    @State private var panelDetent: PanelDetent = .collapsed
    @State private var namedRowHeight: CGFloat = 52
    @State private var allControlsHeight: CGFloat = 140
    @State private var dockActionsHeight: CGFloat = 110
    // Keep the last finger-driven height until the snap transaction commits.
    // GestureState resets before onEnded and used to briefly reopen the panel.
    @State private var panelDragHeight: CGFloat?
    @State private var panelDragStartHeight: CGFloat?

    private enum PanelLayout {
        // Three stops: Display buttons, named buttons (default expansion), then all buttons.
        static let primaryDiameter: CGFloat = 80
        static let grabberHeight: CGFloat = 32
    }

    private enum PanelGesture {
        // Points of movement required to distinguish a pull from a tap.
        static let minimumDistance: CGFloat = 6
        // Points per second; a fast flick may skip the intermediate stop.
        static let fastSwipeVelocity: CGFloat = 900
        // Fraction of the remaining height needed for a direct, slow collapse.
        static let directCollapseFraction: CGFloat = 0.55
    }

    private enum PanelDetent: Int {
        case collapsed, named, all

        var accessibilityName: String {
            switch self {
            case .collapsed: "Display buttons"
            case .named: "Named buttons"
            case .all: "All buttons, including unlabelled buttons"
            }
        }
    }

    private var hasNamedButtons: Bool {
        displayedButtons.contains { readableLabel(for: $0) != nil }
    }

    private var hasUnlabelledButtons: Bool {
        displayedButtons.contains { readableLabel(for: $0) == nil }
    }

    private var defaultExpandedDetent: PanelDetent {
        hasNamedButtons ? .named : .all
    }

    private enum MotionTiming {
        // Shared timing for glass transitions.
        static let animationDurationSeconds: Double = 0.45
    }

    private struct SelectionAnimationKey: Equatable {
        let referenceID: UUID?
        let scanning: Bool
        let working: Bool
        let requestID: UUID
        let reduceMotion: Bool
    }

    private var glassAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: MotionTiming.animationDurationSeconds)
    }

    private var selectionAnimationKey: SelectionAnimationKey {
        SelectionAnimationKey(
            referenceID: didLaunch
                ? (experience.scanning ? displayedReferenceID
                   : pipeline.canGuide && !(experience.map?.buttons.isEmpty ?? true)
                       ? pipeline.panelReference?.photo.id : nil)
                : nil,
            scanning: experience.scanning, working: experience.busy,
            requestID: scanRequestID, reduceMotion: reduceMotion)
    }

    private var canRetryCamera: Bool {
        !restartingCamera && (cameraLaunchUnavailable || camera.status.error != nil
            || (!experience.ready && (didLaunch || experience.error != nil)))
    }

    private var primaryAction: (title: String, symbol: String, hint: String) {
        if experience.hasGuidanceControls {
            return ("Ask Again", "microphone.fill", "Starts a new request.")
        }
        if experience.listening {
            return ("Stop listening", "stop.fill", "Cancels the current microphone request.")
        }
        if experience.busy {
            return ("Stop", "stop.fill", "Cancels the current scan, microphone, or guidance.")
        }
        if canRetryCamera {
            return ("Retry camera", "arrow.clockwise", "Tries to start the camera again.")
        }
        if didLaunch && experience.hasSelectionContent {
            return ("Ask", "microphone.fill", "Listens for a button name for up to eight seconds.")
        }
        return ("Scan panel", "camera.viewfinder", "Photographs and identifies the panel's buttons.")
    }

    /// The main dock button: Stop while anything is running, otherwise the next thing to do.
    private func performPrimaryAction() {
        DebugTrace.log("ui.primary", ["action": primaryAction.title])
        if experience.scanning || (scanWasInFlight && experience.busy) { leaveScan() }
        else if experience.hasGuidanceControls { experience.sayAButton() }
        else if experience.busy { experience.stop(aloud: true) }
        else if canRetryCamera { retryCamera() }
        else if !experience.ready { return }
        else if !experience.hasSelectionContent { scanPanel() }
        else { experience.sayAButton() }
    }

    private var cameraAreaTap: CameraAreaTap {
        CameraAreaTap.action(available: didLaunch && experience.ready && !canRetryCamera,
                             scanning: experience.scanning || (scanWasInFlight && experience.busy),
                             scanned: experience.hasSelectionContent, listening: experience.listening,
                             busy: experience.busy)
    }

    private func tapCameraArea() {
        let action = cameraAreaTap
        DebugTrace.log("ui.areaTap", ["action": action.rawValue])
        switch action {
        case .scan: scanPanel()
        case .listen: performPrimaryAction()
        case .none: break
        }
    }

    /// The open camera area as one invisible button, so the Scan and mic buttons
    /// needn't be found. VoiceOver finds it anywhere in that area too.
    private func cameraArea(height: CGFloat) -> some View {
        let action = cameraAreaTap
        return Button(action: tapCameraArea) {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action == .scan ? "Scan the panel" : primaryAction.title)
        .accessibilityHint(primaryAction.hint)
        .accessibilityHidden(action == .none || height < 1)
    }

    private var orderedButtons: [SurfaceMap.Button] {
        // Stable sorting preserves map order for buttons at the same origin.
        (experience.map?.buttons ?? []).sorted {
            let lhs = $0.bounds.origin
            let rhs = $1.bounds.origin
            return (lhs.y, lhs.x) < (rhs.y, rhs.x)
        }
    }

    private func readableLabel(for button: SurfaceMap.Button) -> String? {
        guard let label = button.label?.trimmingCharacters(in: .whitespacesAndNewlines),
              !label.isEmpty else { return nil }
        return label
    }

    private func positionDescription(for button: SurfaceMap.Button) -> String {
        let center = button.bounds.center
        let vertical = center.y < 1.0 / 3 ? "top" : center.y > 2.0 / 3 ? "bottom" : "middle"
        let horizontal = center.x < 1.0 / 3 ? "left" : center.x > 2.0 / 3 ? "right" : "center"
        return "\(vertical) \(horizontal)"
    }

    private func retryCamera() {
        guard !restartingCamera else { return }
        restartingCamera = true
        Task {
            await experience.setActive(true, restartCamera: true).value
            restartingCamera = false
        }
    }

    private func leaveScan() {
        attemptedScan = false
        scanWasInFlight = false
        experience.returnToScanReady()
    }

    private func scanPanel() {
        guard experience.ready else { return }
        // Track the UI request synchronously, including scans that finish within
        // one render pass and never expose their intermediate scanning state.
        attemptedScan = true
        scanWasInFlight = true
        scanRequestID = UUID()
        experience.scan()
    }

    private var canRescan: Bool {
        // The primary button already handles first scan, empty results and unclear outlines.
        didLaunch && experience.ready && experience.hasSelectionContent && !experience.busy
            && !experience.scanning && !experience.listening && !experience.guiding
    }

    private var recoveryTitle: String? {
        if canRetryCamera { return "Camera unavailable" }
        if attemptedScan && experience.ready && !experience.hasSelectionContent && !experience.busy {
            return "Couldn’t read the panel"
        }
        return nil
    }

    private var statusIndicator: (title: String, icon: String, color: Color) {
        if restartingCamera { return ("Restarting camera…", "arrow.clockwise", .yellow) }
        if let recoveryTitle { return (recoveryTitle, "xmark.circle", .red) }
        if showsVoiceListening { return ("Listening…", "circle.fill", .yellow) }
        if experience.isPaused { return ("Guidance paused", "pause.circle", .yellow) }
        if experience.guiding, let gap = pipeline.guidanceGap {
            return (gap, "exclamationmark.circle", .yellow)
        }
        if let target = experience.guidanceTargetName {
            return ("Found “\(target)”", "checkmark.circle", .green)
        }
        if experience.scanning { return ("Scanning panel…", "viewfinder", .yellow) }
        if experience.busy { return ("Working…", "ellipsis.circle", .yellow) }
        if experience.hasSelectionContent { return ("Panel scanned", "checkmark.circle", .green) }
        return ("Ready to scan", "viewfinder", .white)
    }

    private var cameraHeader: some View {
        let indicator = statusIndicator
        return VStack(spacing: 8) {
            HStack {
                Button { openSidePage(.settings) } label: {
                    headerIcon("gearshape", label: "Feedback settings")
                }
                Spacer()
                Button { openSidePage(.help) } label: {
                    headerIcon("questionmark", label: "Help")
                }
            }
            .buttonStyle(.plain)

            Label {
                Text(indicator.title).multilineTextAlignment(.center)
            } icon: {
                Group {
                    if experience.scanning {
                        ScanProgressRing(reduceMotion: reduceMotion)
                    } else {
                        Image(systemName: indicator.icon).foregroundStyle(indicator.color)
                    }
                }
                .frame(minWidth: 18)
                .accessibilityHidden(true)
            }
            .font(.contour(.callout, weight: .semibold))
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(ContourScreenStyle.background.opacity(0.94), in: Capsule())
            .overlay { Capsule().strokeBorder(.white.opacity(0.24)) }
            .accessibilityFocused($statusFocused)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named("launch-controls-layout"))
        } action: { headerBounds = $0 }
    }

    private func headerIcon(_ symbol: String, label: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 24, weight: .semibold))
            .frame(width: 56, height: 56)
            .background(.black.opacity(0.88), in: Circle())
            .overlay { Circle().strokeBorder(.white.opacity(0.55), lineWidth: 1) }
            .accessibilityLabel(label)
    }

    private var cameraControls: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                cameraHeader
                    .frame(maxWidth: .infinity)
                // Only between the status and the tray, so their gaps keep doing nothing.
                cameraArea(height: max(0, trayTop - headerBounds.maxY))
                    .padding(.top, headerBounds.maxY)
                bottomControls(in: geo)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .coordinateSpace(name: "launch-controls-layout")
        }
    }

    private func bottomControls(in geo: GeometryProxy) -> some View {
        let gap: CGFloat = 12
        let bottom = geo.size.height + geo.safeAreaInsets.bottom
        // Extend the tray beneath the home indicator while keeping controls inside the safe area.
        let bottomPadding = geo.safeAreaInsets.bottom + 8
        let width = geo.size.width
        let hasChoices = !displayedButtons.isEmpty
        let choicesReady = experience.hasSelectionContent && !experience.scanning
            && displayedReferenceID == pipeline.panelReference?.photo.id
        let showGrabber = hasChoices && panelDetent != .collapsed
        let grabberHeight = showGrabber ? PanelLayout.grabberHeight : 0
        let available = max(0, bottom - headerBounds.maxY - dockActionsHeight - bottomPadding - gap - grabberHeight)
        let namedHeight = min(available, namedRowHeight + 16)
        let allHeight = min(available, max(namedHeight, allControlsHeight + 16))
        let canDisplayButtons = choicesReady && allHeight > 0
        let restingHeight = panelDetent == .collapsed ? 0 : panelDetent == .named ? namedHeight : allHeight
        let height = hasChoices ? min(allHeight, max(0, panelDragHeight ?? restingHeight)) : 0
        let expansion = min(1, height / max(1, namedHeight))
        let panelShape = UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28)
        let pinsPlanControls = textSize.isAccessibilitySize
        let dock = dockActions(width: width, restingHeight: restingHeight, allHeight: allHeight,
                               showsDisplayButton: hasChoices && panelDetent == .collapsed,
                               canDisplayButtons: canDisplayButtons, includesPlanControls: !pinsPlanControls)
            .padding(.top, 18)

        return VStack(spacing: 0) {
            if hasChoices {
                if showGrabber {
                    panelGrabber(restingHeight: restingHeight, collapsedHeight: 0, allHeight: allHeight)
                        .opacity(canDisplayButtons ? 1 : 0)
                        .allowsHitTesting(canDisplayButtons)
                        .accessibilityHidden(!canDisplayButtons)
                }

                let named = displayedButtons.filter { readableLabel(for: $0) != nil }
                let unlabelled = displayedButtons.filter { readableLabel(for: $0) == nil }
                let showsUnlabelled = !unlabelled.isEmpty
                    && (panelDetent == .all || named.isEmpty || height > namedHeight)
                ScrollView(.vertical) {
                    selectionControls(namedButtons: named, unlabelledButtons: unlabelled,
                                      showUnlabelled: showsUnlabelled)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                            allControlsHeight = $0
                        }
                        // Keep the full detent measured without scrolling into its hidden row.
                        .frame(height: showsUnlabelled ? nil : namedRowHeight, alignment: .top)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .vertical)
                .padding(.horizontal, 20)
                .frame(width: width, height: height, alignment: .top)
                .clipped()
                .contentShape(.interaction, Rectangle())
                .opacity(expansion)
                .disabled(!choicesReady)
                .allowsHitTesting(height > 0 && choicesReady)
                .accessibilityHidden(height == 0 || !choicesReady)
            }

            Group {
                if pinsPlanControls {
                    let dockLimit = max(100, bottom - headerBounds.maxY - bottomPadding - gap - grabberHeight)
                    VStack(spacing: 14) {
                        ViewThatFits(in: .vertical) {
                            dock.fixedSize(horizontal: false, vertical: true)
                            ScrollView { dock }
                        }
                        // Large text can make the tray scroll. Move on stays below
                        // the scrolling part, so it's never scrolled away or covered.
                        if let progress = experience.planProgress {
                            planControls(progress: progress)
                                .padding(.horizontal, 16)
                                .layoutPriority(1)
                        }
                    }
                    .frame(maxHeight: dockLimit)
                } else {
                    dock
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { dockActionsHeight = $0 }
        }
        .padding(.bottom, bottomPadding)
        .frame(width: width)
        .onGeometryChange(for: CGFloat.self) {
            $0.frame(in: .named("launch-controls-layout")).minY
        } action: { trayTop = $0 }
        .background {
            panelShape
                .fill(ContourScreenStyle.background.opacity(0.94))
                .padding(.bottom, -2)
                .overlay {
                    panelShape.strokeBorder(.white.opacity(0.18))
                        .mask(alignment: .top) {
                            LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: 54)
                        }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .frame(width: geo.size.width, height: geo.size.height, alignment: .bottom)
        .offset(y: geo.safeAreaInsets.bottom)
    }

    private func dockActions(width: CGFloat, restingHeight: CGFloat, allHeight: CGFloat,
                             showsDisplayButton: Bool, canDisplayButtons: Bool,
                             includesPlanControls: Bool) -> some View {
        let primary = primaryAction
        let isPrimary = primary.title == "Ask" || primary.title == "Ask Again" || primary.title == "Scan panel"
        let isStopping = experience.scanning || showsVoiceListening
        let guidance = experience.hasGuidanceControls
        return VStack(spacing: 14) {
            if let recoveryTitle {
                Image(systemName: "exclamationmark.triangle")
                    .font(.largeTitle)
                    .padding(.top, 4)
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
                Text(recoveryTitle).font(.contour(.title2, weight: .bold))
                Text(camera.status.error ?? experience.error ?? experience.displayStatus).font(.contour(.callout))
                Button {
                    DebugTrace.log("ui.tryAgain", ["camera": canRetryCamera])
                    if canRetryCamera { retryCamera() }
                    else { scanPanel() }
                } label: {
                    Text("Try Again").font(.contour(.headline, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.black)
                .background(ContourScreenStyle.yellow, in: RoundedRectangle(cornerRadius: 12))
                if !canRetryCamera {
                    trayButton("Back to Camera", symbol: "chevron.left", action: leaveScan)
                }
            } else {
                if !experience.scanning {
                    dockInstructions
                        .padding(.horizontal, 8)
                        .padding(.bottom, 3)
                }

                HStack(alignment: .center, spacing: 8) {
                    Group {
                        if guidance {
                            dockControl("Repeat", symbol: "repeat") {
                                DebugTrace.log("ui.repeat")
                                experience.repeatGuidance()
                            }
                                .disabled(!experience.canRepeat)
                        } else {
                            dockControl(soundEnabled ? "Sound On" : "Sound Off",
                                        symbol: soundEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill") {
                                soundEnabled.toggle()
                                DebugTrace.log("ui.sound", ["on": soundEnabled])
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)

                    dockControl(showsVoiceListening ? "Stop" : primary.title,
                                symbol: primary.symbol, diameter: PanelLayout.primaryDiameter,
                                fill: isPrimary ? ContourScreenStyle.yellow : isStopping ? .white : nil,
                                ink: isPrimary ? ContourScreenStyle.ink : isStopping ? Color(red: 0.69, green: 0.08, blue: 0.10) : .white,
                                hint: primary.hint, action: performPrimaryAction)
                        .disabled(!experience.ready && !canRetryCamera)

                    Group {
                        if guidance {
                            dockControl("Done", symbol: "checkmark", ink: .green) { experience.stop(aloud: true) }
                        } else {
                            dockControl(panelDetent == .collapsed ? "Buttons" : "Hide Buttons",
                                        symbol: panelDetent == .collapsed ? "square.grid.3x3.square" : "chevron.down",
                                        hint: canDisplayButtons ? "" : "Scan a control panel to list its buttons.") {
                                guard panelDragStartHeight == nil else { return }
                                animateSelection {
                                    panelDetent = showsDisplayButton ? defaultExpandedDetent : .collapsed
                                }
                            }
                            .simultaneousGesture(
                                panelResizeGesture(restingHeight: restingHeight, collapsedHeight: 0, allHeight: allHeight),
                                isEnabled: canDisplayButtons && showsDisplayButton && !experience.busy
                            )
                            .disabled(!canDisplayButtons || experience.busy)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }

                if showsVoiceListening {
                    Text("Stops on its own when you stop speaking").font(.contour(.callout))
                } else if guidance {
                    if experience.isPaused {
                        trayButton("Resume guidance", symbol: "play.fill") {
                            DebugTrace.log("ui.resume")
                            experience.resumeGuidance()
                        }
                    } else if experience.canPause {
                        trayButton("Pause guidance", symbol: "pause.fill") {
                            DebugTrace.log("ui.pause")
                            experience.pauseGuidance()
                        }
                    }
                } else if didLaunch && experience.hasSelectionContent && !experience.busy {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { scannedPanelActions(compact: true) }
                        VStack(spacing: 2) { scannedPanelActions(compact: false) }
                    }
                }

                if includesPlanControls, let progress = experience.planProgress {
                    planControls(progress: progress)
                }
                if let note = experience.planNote {
                    Text(note).font(.contour(.callout))
                }
            }
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .frame(width: width)
    }

    @ViewBuilder
    private func scannedPanelActions(compact: Bool) -> some View {
        panelAction("Type Instead", symbol: "keyboard", compact: compact) {
            DebugTrace.log("ui.typeInstead")
            typedRequest = ""
            showTypedRequest = true
        }
        if canRescan {
            panelAction("Scan Again", symbol: "arrow.clockwise", compact: compact, action: scanPanel)
        }
    }

    private func panelAction(_ title: String, symbol: String, compact: Bool,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label {
                Text(title).underline()
            } icon: {
                Image(systemName: symbol)
                    .fontWeight(.semibold)
                    .foregroundStyle(ContourScreenStyle.yellow)
            }
            .font(.contour(.callout))
            .fixedSize(horizontal: compact, vertical: true)
            .padding(.horizontal, 8)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var dockInstructions: some View {
        if restartingCamera {
            Text("Restarting the camera…").font(.contour(.body))
        } else if showsVoiceListening {
            ListeningWaveform(experience: experience)
            if !experience.voiceTranscript.isEmpty {
                Text("You’re saying").font(.contour(.callout))
                transcriptText.lineLimit(3)
            }
        } else if experience.hasGuidanceControls {
            if !experience.voiceTranscript.isEmpty {
                Text("You asked: “\(experience.voiceTranscript)”").font(.contour(.callout)).lineLimit(2)
            }
            Text(experience.guidanceInstruction).font(.contour(.headline, weight: .semibold))
                .lineLimit(textSize.isAccessibilitySize ? nil : 3)
        } else if let error = experience.error {
            Text(error).font(.contour(.callout)).lineLimit(3)
        } else if experience.hasSelectionContent && !experience.busy {
            Text("Say a button name, like \(Text("“Find Start”").foregroundStyle(ContourScreenStyle.yellow))")
                .font(.contour(.headline, weight: .semibold))
                .foregroundStyle(.white.opacity(0.90))
                .frame(maxWidth: 270)
        } else {
            Text(experience.displayStatus).font(.contour(.body)).lineLimit(textSize.isAccessibilitySize ? nil : 3)
        }
    }

    private func dockControl(_ title: String, symbol: String, diameter: CGFloat = 48,
                             fill: Color? = nil, ink: Color = .white, hint: String = "",
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ContourCameraActionIcon(symbol: symbol, diameter: diameter, fill: fill, ink: ink)
                Text(title)
                    .font(.contour(.callout, weight: .semibold))
                    .foregroundStyle(fill == ContourScreenStyle.yellow ? ContourScreenStyle.yellow : .white)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(minWidth: 48, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(SelectionButtonAvailability())
        .accessibilityLabel(title)
        .accessibilityHint(hint)
    }

    private func trayButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.contour(.subheadline, weight: .semibold))
                .frame(minHeight: 44)
                .padding(.horizontal, 8)
        }
        .buttonStyle(.plain)
    }

    private func submitTypedRequest() {
        guard !typedRequest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        showTypedRequest = false
        DebugTrace.log("ui.typed", ["text": typedRequest])
        experience.submitTypedRequest(typedRequest)
    }

    var body: some View {
        ZStack {
            cameraScreen
                .allowsHitTesting(sidePage == nil)
                .accessibilityHidden(sidePage != nil)

            if let sidePage {
                GeometryReader { geometry in
                    sidePageContent(sidePage, width: geometry.size.width)
                }
                .zIndex(1)
                .transition(.move(edge: transitionEdge(for: sidePage)))
            }
        }
        .preferredColorScheme(.dark)
    }

    private func transitionEdge(for page: SidePage) -> Edge {
        page.comesFromLeft == (layoutDirection == .leftToRight) ? .leading : .trailing
    }

    private func openSidePage(_ page: SidePage) {
        helpPages = []
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.28)) {
            sidePage = page
        }
    }

    private func closeSidePage() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.28)) {
            sidePage = nil
        }
        statusFocused = true
    }

    @ViewBuilder
    private func sidePageContent(_ page: SidePage, width: CGFloat) -> some View {
        switch page {
        case .settings:
            FeedbackSettingsView(goBack: closeSidePage)
                .simultaneousGesture(edgeSwipe(for: page, width: width))
                .accessibilityAction(.escape, closeSidePage)
        case .help:
            NavigationStack(path: $helpPages) {
                ContourHelpView(camera: camera, preparePractice: {
                    DebugTrace.log("ui.tutorial")
                    if experience.busy || experience.hasGuidanceControls {
                        experience.stop()
                        await experience.waitForWork()
                    }
                }, goBack: closeSidePage, readStatus: { helpPages.append(.status) },
                                developerTools: openDeveloperToolsFromHelp)
                    .simultaneousGesture(edgeSwipe(for: page, width: width))
                    .accessibilityAction(.escape, closeSidePage)
                    .navigationDestination(for: HelpPage.self) { destination in
                        switch destination {
                        case .status: messageDetails
                        case .developerTools:
                            #if DEBUG
                            DebugMenu(camera: camera, pipeline: pipeline)
                            #endif
                        }
                    }
            }
        }
    }

    private func edgeSwipe(for page: SidePage, width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 14)
            .onEnded { drag in
                let edgeWidth: CGFloat = 32
                let start = drag.startLocation.x
                let horizontal = page.comesFromLeft ? -drag.translation.width : drag.translation.width
                let startedAtEdge = page.comesFromLeft ? start >= width - edgeWidth : start <= edgeWidth
                guard startedAtEdge, horizontal > 56, horizontal > abs(drag.translation.height) * 1.4 else { return }
                closeSidePage()
            }
    }

    private var cameraScreen: some View {
        cameraControls
            .background { cameraBackground }
            .preferredColorScheme(.dark)
            // VoiceOver's two-finger double-tap, with focus anywhere on this screen, so
            // moving on needs no hunting for a button. During a plan it's Move on, and
            // only that: before a key is guided it does nothing rather than stop the plan.
            // During one-button guidance it's Stop, not the tray's Ask Again; otherwise
            // it's the main button. Handling it also keeps the system from playing or
            // pausing other audio instead.
            .accessibilityAction(.magicTap) {
                DebugTrace.log("ui.magicTap", ["inPlan": experience.plan != nil])
                if experience.plan != nil { experience.next() }
                else if experience.hasGuidanceControls { experience.stop(aloud: true) }
                else if didLaunch || canRetryCamera { performPrimaryAction() }
            }
            .sheet(isPresented: $showTypedRequest) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        TextField("What do you want to do?", text: $typedRequest)
                            .font(.contour(.body))
                            .focused($typedRequestFocused)
                            .submitLabel(.go)
                            .onSubmit(submitTypedRequest)
                            .contourCard()
                        Button("Ask", action: submitTypedRequest)
                            .buttonStyle(ContourActionStyle())
                            .disabled(typedRequest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(ContourScreenStyle.padding)
                }
                .background(ContourScreenStyle.background.ignoresSafeArea())
                .safeAreaInset(edge: .top, spacing: 0) { ContourPageHeader(title: "Type Instead") }
                .onAppear { typedRequestFocused = true }
            }
            .onAppear { statusFocused = true }
            .task { await pipeline.guidanceStatus.run() }
            .task(id: experience.ready) { updateCameraLaunch() }
            .task(id: selectionAnimationKey) { updateButtonPanel() }
            #if DEBUG
            .onChange(of: experience.displayStatus, initial: true) { _, line in
                // While guiding, the line follows the cue and the gap, which can flip
                // every frame. guide.gap and guidance.second log those, capped.
                if !experience.guiding { DebugTrace.log("status", ["line": line]) }
            }
            #endif
            .onChange(of: experience.status) { _, message in
                // State transitions only; tracking's per-frame output stays in the feedback engine.
                // VoiceRequest announces listening before it opens the microphone.
                // Guidance says "Target reached" itself, so only the arrival line is
                // left out: arrival stays set until the next guidance, past a Stop.
                if !experience.listening && !experience.speaksOwnStatus && !(message.hasPrefix("Reached ")
                    && (pipeline.feedback as? LiveFeedbackEngine)?.voiceEnabled == true) {
                    DebugTrace.log("vo.announce", ["text": message, "voiceOver": UIAccessibility.isVoiceOverRunning])
                    UIAccessibility.post(notification: .announcement, argument: message)
                }
            }
            .onChange(of: experience.error) { _, error in
                if let error {
                    DebugTrace.log("ui.error", ["error": error, "voiceOver": UIAccessibility.isVoiceOverRunning])
                    UIAccessibility.post(notification: .announcement, argument: error)
                }
            }
            .onChange(of: pipeline.panelReference?.photo.id) {
                experience.referenceChanged()
            }
    }

    private func updateCameraLaunch() {
        cameraLaunchUnavailable = false
        guard experience.ready, !didLaunch else { return }
        // ready follows permission/configuration/start. Live camera mode must
        // also have a running session before showing the bottom controls.
        guard !experience.usesCamera || (camera.status.error == nil && !camera.status.isInterrupted) else {
            cameraLaunchUnavailable = true
            return
        }
        didLaunch = true
    }

    private func updateButtonPanel() {
        if experience.scanning {
            scanWasInFlight = true
            return
        }
        if scanWasInFlight && experience.busy { return }
        scanWasInFlight = false
        withAnimation(glassAnimation) {
            if didLaunch, experience.hasSelectionContent, let referenceID = pipeline.panelReference?.photo.id {
                displayedButtons = orderedButtons
                displayedReferenceID = referenceID
                if panelDetent == .named && !hasNamedButtons { panelDetent = defaultExpandedDetent }
            } else {
                displayedButtons = []
                displayedReferenceID = nil
                panelDetent = .collapsed
                panelDragHeight = nil
                panelDragStartHeight = nil
            }
        }
    }

    /// The way past a key when arrival doesn't trigger, and where the plan is.
    /// It sits in the bottom tray, pinned below the tray's scrolling part at
    /// accessibility text sizes.
    private func planControls(progress: String) -> some View {
        VStack(spacing: 8) {
            Button {
                DebugTrace.log("ui.moveOn", ["enabled": experience.canMoveOn])
                experience.next()
            } label: {
                // Not "Next": VoiceOver reads the name out loud, and the
                // microphone may be open.
                Text("Move on")
                    .font(.contour(.headline, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.black)
            .background(ContourScreenStyle.yellow, in: RoundedRectangle(cornerRadius: 12))
            .modifier(SelectionButtonAvailability())
            // Off whenever a tap would be ignored, like before a key is guided.
            .disabled(!experience.canMoveOn)
            // Nor does the hint say the word it listens for.
            .accessibilityHint("Goes on once you've pressed this key. A two-finger double-tap does the same.")
            Text(progress)
                .font(.contour(.headline, weight: .semibold))
                .glassForeground()
        }
        .padding(.horizontal, 24)
    }

    private func animateSelection(_ updates: () -> Void) {
        withAnimation(glassAnimation, updates)
    }

    private func movePanel(up: Bool) {
        animateSelection {
            switch (panelDetent, up) {
            case (.collapsed, true): panelDetent = defaultExpandedDetent
            case (.named, true): if hasUnlabelledButtons { panelDetent = .all }
            case (.all, false): panelDetent = hasNamedButtons ? .named : .collapsed
            case (.named, false): panelDetent = .collapsed
            default: break
            }
        }
    }

    private func panelResizeGesture(restingHeight: CGFloat, collapsedHeight: CGFloat,
                                    allHeight: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: PanelGesture.minimumDistance, coordinateSpace: .named("launch-controls-layout"))
            .onChanged { value in
                // A vertical drag expands/resizes; sideways movement stays a native button interaction.
                guard panelDragStartHeight != nil
                        || abs(value.translation.height) > abs(value.translation.width) else { return }
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    if panelDragStartHeight == nil {
                        panelDragStartHeight = restingHeight
                    }
                    panelDragHeight = min(allHeight, max(collapsedHeight,
                        (panelDragStartHeight ?? restingHeight) - value.translation.height))
                }
            }
            .onEnded { value in
                guard let startHeight = panelDragStartHeight else { return }
                let distance = value.translation.height
                let velocity = value.velocity.height
                let downward = distance > 0
                let target: PanelDetent
                if downward {
                    let longPull = distance >= max(PanelGesture.minimumDistance,
                        (startHeight - collapsedHeight) * PanelGesture.directCollapseFraction)
                    if velocity >= PanelGesture.fastSwipeVelocity || longPull {
                        target = .collapsed
                    } else {
                        // Even a short, slow downward pull advances exactly one stop.
                        target = panelDetent == .all && hasNamedButtons ? .named : .collapsed
                    }
                } else if -velocity >= PanelGesture.fastSwipeVelocity
                            || -distance >= max(PanelGesture.minimumDistance,
                                (allHeight - startHeight) * PanelGesture.directCollapseFraction) {
                    target = hasUnlabelledButtons ? .all : .named
                } else {
                    target = panelDetent == .collapsed ? defaultExpandedDetent
                        : hasUnlabelledButtons ? .all : .named
                }
                // Clear the manual height and choose the detent atomically.
                // Animation starts at the last dragged frame, never the old detent.
                animateSelection {
                    panelDetent = target
                    panelDragHeight = nil
                    panelDragStartHeight = nil
                }
            }
    }

    private func panelGrabber(restingHeight: CGFloat, collapsedHeight: CGFloat,
                              allHeight: CGFloat) -> some View {
        Capsule()
            .fill(.white.opacity(0.5))
            .frame(width: 40, height: 5)
            .frame(maxWidth: .infinity)
            .frame(height: PanelLayout.grabberHeight)
            .contentShape(Rectangle())
            .gesture(panelResizeGesture(restingHeight: restingHeight, collapsedHeight: collapsedHeight,
                                        allHeight: allHeight))
            .onTapGesture(count: 2) {
                animateSelection { panelDetent = defaultExpandedDetent }
            }
            .accessibilityLabel("Button panel size")
            .accessibilityValue(panelDetent.accessibilityName)
            .accessibilityHint(panelDetent == .collapsed
                               ? "Swipe up to show the detected buttons."
                               : "Swipe up for more buttons or down to collapse.")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: movePanel(up: true)
                case .decrement: movePanel(up: false)
                @unknown default: break
                }
            }
            .accessibilityAction(named: "Collapse to Display buttons") {
                animateSelection { panelDetent = .collapsed }
            }
    }

    /// Keep selection behavior shared while each row supplies its own label layout.
    private func selectionButton<Label: View>(
        _ button: SurfaceMap.Button,
        hint: String = "Starts finger guidance to this button.",
        @ViewBuilder label: () -> Label
    ) -> some View {
        Button { experience.choose(button) } label: { label() }
            .buttonStyle(.bordered)
            .tint(.white)
            .modifier(SelectionButtonAvailability())
            .accessibilityHint(hint)
            .disabled(experience.busy || !experience.ready)
    }

    private func buttonRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 12, content: content)
                .padding(.vertical, 4)
        }
        .scrollClipDisabled()
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .scrollIndicators(.visible)
    }

    private func selectionControls(namedButtons: [SurfaceMap.Button],
                                   unlabelledButtons: [SurfaceMap.Button], showUnlabelled: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !namedButtons.isEmpty {
                buttonRow {
                    ForEach(namedButtons) { button in
                        selectionButton(button) {
                            Text(readableLabel(for: button) ?? "")
                                .glassForeground()
                                .fixedSize(horizontal: true, vertical: false)
                                .frame(minHeight: 32)
                        }
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { namedRowHeight = $0 }
            }

            if !unlabelledButtons.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Unlabelled buttons")
                        .font(.contour(.subheadline, weight: .semibold))
                        .glassForeground()
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityHint("Ordered top to bottom, then left to right.")
                    buttonRow {
                        ForEach(Array(unlabelledButtons.enumerated()), id: \.element.id) { index, button in
                            selectionButton(button, hint: "Starts finger guidance to this button. The number identifies its place in this list.") {
                                Text("\(index + 1)")
                                    .font(.contour(.headline, weight: .semibold).monospacedDigit())
                                    .glassForeground()
                                    .frame(minWidth: 32, minHeight: 32)
                            }
                            .accessibilityLabel("Unlabelled button \(index + 1), \(positionDescription(for: button))")
                        }
                    }
                }
                .opacity(showUnlabelled ? 1 : 0)
                .allowsHitTesting(showUnlabelled)
                .accessibilityHidden(!showUnlabelled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Listening for a button name. Waiting for "next" in a plan also listens, but
    /// the status then says which key to press, so it stays on screen.
    private var showsVoiceListening: Bool {
        experience.listening && experience.plan == nil
    }

    private var transcriptText: Text {
        Text(verbatim: "“\(experience.voiceTranscript)”")
            .font(.contour(.callout))
    }

    private var messageDetails: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(experience.displayStatus).font(.contour(.title3))
                if !experience.voiceTranscript.isEmpty { transcriptText }
                if experience.guiding {
                    GuidanceStatusRow(snapshot: pipeline.guidanceStatus.current)
                }
                if let error = experience.error { Text(error).foregroundStyle(.red) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(ContourScreenStyle.padding)
        }
        .background(ContourScreenStyle.background.ignoresSafeArea())
        .safeAreaInset(edge: .top, spacing: 0) { ContourPageHeader(title: "Current Status") }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var cameraBackground: some View {
        GeometryReader { background in
            ZStack {
                Color.black
                #if DEBUG
                let imageOffset: CGFloat = -300
                Image("Apple-Park")
                    .resizable()
                    .scaledToFill()
                    // Leave enough image on both sides for the chosen offset.
                    .frame(width: background.size.width + abs(imageOffset) * 2,
                           height: background.size.height)
                    .offset(x: imageOffset)
                #endif

                if experience.usesCamera {
                    LaunchCameraBackground(camera: camera, revision: camera.status.revision,
                                           pipeline: pipeline, isGuiding: experience.guiding)
                        .frame(width: background.size.width, height: background.size.height)
                    if recoveryTitle != nil { Color.black.opacity(0.40) }
                }
            }
            .frame(width: background.size.width, height: background.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

}

private struct ScanProgressRing: View {
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
            ZStack {
                Circle().strokeBorder(.white.opacity(0.42), lineWidth: 3)
                Circle()
                    .inset(by: 1.5)
                    .trim(from: 0, to: 0.68)
                    .stroke(ContourScreenStyle.yellow, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(reduceMotion ? 0 : turn * 360))
            }
            .frame(width: 20, height: 20)
        }
    }
}

private struct ListeningWaveform: View {
    private static let barSensitivity = [
        0.24, 0.31, 0.43, 0.38, 0.56, 0.49, 0.72, 0.60, 0.81,
        0.67, 0.99, 0.83, 1.16, 0.92, 1.08, 0.76, 0.88, 0.66,
        0.79, 0.53, 0.64, 0.45, 0.53, 0.34, 0.41, 0.29, 0.23,
    ]

    let experience: CameraLaunchModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let level = experience.voiceLevel
        GeometryReader { geometry in
            let waveformWidth = geometry.size.width / 3
            let barWidth = min(2.5, waveformWidth / CGFloat(Self.barSensitivity.count) * 0.7)

            HStack(spacing: 0) {
                ForEach(Self.barSensitivity.indices, id: \.self) { index in
                    Capsule()
                        .fill(.yellow)
                        .frame(width: barWidth, height: 3 + 25 * min(1, level * Self.barSensitivity[index]))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(width: waveformWidth, height: geometry.size.height)
            .frame(maxWidth: .infinity)
        }
        .frame(height: 28)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.06), value: level)
        .accessibilityHidden(true)
    }
}

/// Read the effective enabled state, including the panel's inherited scan/reference
/// restrictions. Keep the native glass style and disabled accessibility semantics.
private struct SelectionButtonAvailability: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content.opacity(isEnabled ? 1 : 0.5)
    }
}

private extension View {
    /// Style each foreground label separately to preserve the existing glass layering.
    func glassForeground() -> some View {
        foregroundStyle(.white)
            .shadow(color: .black.opacity(0.8), radius: 3)
    }
}

/// Fill the camera screen with the upright preview. Project overlays through
/// the same image rectangle so they follow the visible crop.
private struct LaunchCameraBackground: View {
    let camera: CameraService
    let revision: Int
    let pipeline: ContourPipeline
    let isGuiding: Bool
    @State private var model = CameraFeedModel()

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                if let preview = model.preview {
                    let image = preview.image
                    let scale = max(geometry.size.width / CGFloat(image.width),
                                    geometry.size.height / CGFloat(image.height))
                    let width = CGFloat(image.width) * scale
                    let height = CGFloat(image.height) * scale
                    let imageRect = CGRect(x: (geometry.size.width - width) / 2,
                                           y: (geometry.size.height - height) / 2,
                                           width: width, height: height)

                    Image(decorative: image, scale: 1)
                        .resizable()
                        .frame(width: width, height: height)
                        .position(x: imageRect.midX, y: imageRect.midY)

                    if isGuiding, let marker = preview.marker, marker.sessionID == pipeline.guidancePreviewID {
                        GuidanceTargetOverlay(marker: marker, imageRect: imageRect)
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .task(id: revision) {
            await model.run(camera: camera, framesPerSecond: 15) { pipeline.guidanceTargetFrame }
        }
    }
}

private struct GuidanceTargetOverlay: View {
    let marker: GuidanceTargetFrame.Marker
    let imageRect: CGRect

    var body: some View {
        Canvas { context, size in
            let corners = marker.corners.map {
                CGPoint(x: imageRect.minX + $0.x * imageRect.width,
                        y: imageRect.minY + $0.y * imageRect.height)
            }
            if let fingertip = marker.fingertip {
                let point = CGPoint(x: imageRect.minX + fingertip.x * imageRect.width,
                                    y: imageRect.minY + fingertip.y * imageRect.height)
                if CGRect(origin: .zero, size: size).contains(point) {
                    let ring = Path(ellipseIn: CGRect(x: point.x - 11, y: point.y - 11, width: 22, height: 22))
                    context.stroke(ring, with: .color(.black), lineWidth: 7)
                    context.stroke(ring, with: .color(.cyan), lineWidth: 3)
                    let center = Path(ellipseIn: CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4))
                    context.fill(center, with: .color(.white))
                }
            }
            let outline = roundedOutline(corners)
            let bounds = outline.boundingRect
            guard bounds.intersects(CGRect(origin: .zero, size: size)) else { return }

            context.stroke(outline, with: .color(.black.opacity(0.8)),
                           style: StrokeStyle(lineWidth: 6, lineJoin: .round))
            context.stroke(outline, with: .color(ContourScreenStyle.yellow),
                           style: StrokeStyle(lineWidth: 4, lineJoin: .round))

            let caption = context.resolve(
                Text(verbatim: marker.title)
                    .font(.contour(.caption, weight: .semibold))
                    .foregroundColor(.black)
            )
            let edgeInset: CGFloat = 8
            let horizontalPadding: CGFloat = 7
            let verticalPadding: CGFloat = 3
            let maximumWidth = min(240, size.width - 2 * (edgeInset + horizontalPadding))
            guard maximumWidth > 0 else { return }
            let textSize = caption.measure(in: CGSize(width: maximumWidth, height: 44))
            let width = min(maximumWidth, textSize.width) + 2 * horizontalPadding
            let height = textSize.height + 2 * verticalPadding
            let x = min(max(edgeInset, bounds.midX - width / 2), size.width - edgeInset - width)
            let captionRect = CGRect(x: x, y: max(edgeInset, bounds.minY - height - 6), width: width, height: height)
            context.fill(Path(roundedRect: captionRect, cornerRadius: 6), with: .color(ContourScreenStyle.yellow))
            context.draw(caption, in: captionRect.insetBy(dx: horizontalPadding, dy: verticalPadding))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func roundedOutline(_ corners: [CGPoint]) -> Path {
        // Round the projected corners on screen so the outline still follows perspective.
        func cutback(_ corner: CGPoint, toward neighbor: CGPoint) -> CGPoint {
            let dx = neighbor.x - corner.x
            let dy = neighbor.y - corner.y
            let length = hypot(dx, dy)
            guard length > 0 else { return corner }
            let fraction = min(0.25, 7 / length)
            return CGPoint(x: corner.x + dx * fraction, y: corner.y + dy * fraction)
        }

        return Path { path in
            for (index, corner) in corners.enumerated() {
                let previous = corners[(index + corners.count - 1) % corners.count]
                let next = corners[(index + 1) % corners.count]
                let start = cutback(corner, toward: previous)
                let end = cutback(corner, toward: next)
                if index == 0 { path.move(to: start) }
                else { path.addLine(to: start) }
                path.addQuadCurve(to: end, control: corner)
            }
            path.closeSubpath()
        }
    }
}

#Preview {
    let camera = CameraService()
    let pipeline = ContourPipeline.mock()
    LiveCameraView(camera: camera, pipeline: pipeline,
                   experience: CameraLaunchModel(camera: camera, pipeline: pipeline))
}
