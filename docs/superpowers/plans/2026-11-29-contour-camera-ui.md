# Contour Camera UI Implementation Plan

**Goal** — Connect the approved Figma camera controls to the combined Evan and Neel demo at `8980ca9`.

**Architecture** — Keep `ContentView` as the composition root, `CameraLaunchModel` as the request and guidance coordinator, and `ContourPipeline` as the tracking and feedback owner. Render a small set of camera control states from the coordinator in the shipped `LiveCameraView`. Keep frame and target projection in the current preview pipeline.

**Tech stack** — SwiftUI, Swift Observation and concurrency, AVFoundation, ContourFeedback, Xcode 27. The agreed scope is the live camera flow and existing feedback settings.

## 1. Share request routing

- [ ] In `CameraLaunchModel.swift`, extract the request handling after transcription into a shared method for finalized speech and typed text. Compute typed matches with the existing `ButtonLookup`. Preserve cook-time checks, local matches, stopping-intent rules, and the App Check cloud fallback in their current order.
- [ ] Add a model entry point for typed input that checks scan readiness, trims text, and captures the current panel reference before starting work. Reuse request cancellation and reference checks when new input or a rescan replaces pending work.
- [ ] Extend `CameraLaunchTests.swift` to cover blank input, matching voice and typed routing, and replacement of a pending request.

## 2. Pause and resume guidance

- [ ] In `CameraLaunchModel.swift`, distinguish initial listening, planning, active guidance, paused guidance, and waiting for Next. Both microphone flows currently share `listening`. Capture the active panel reference, target, and plan step on pause. Cancel pending step advance and silence speech, audio cues and haptics while keeping the camera session alive.
- [ ] Reuse the pipeline's tracking and feedback lifecycle to resume the same step. Start feedback only from current reliable tracking. Clear the paused target on Done, rescan, or panel replacement. Keep Next unavailable while paused and prevent duplicate advance from a late voice result.
- [ ] Extend `PlanWalkTests.swift` to cover pause while guiding and while waiting for spoken Next, same-step resume, panel replacement, and interruption cleanup.

## 3. Wire the Figma camera controls

- [ ] Use the existing `LiveCameraView.swift` entry point. Build the bottom tray around the designers' central Ask/Stop control and the agreed side actions. Add Type Instead, Repeat, Pause/Resume, Next step and Done where their actions apply. Reuse the existing transcript, microphone level, feedback settings, button picker, and plan progress.
- [ ] Use the current frame-aligned marker from `CameraFeedModel.swift`. Suppress stale markers when tracking is invalid or the reference changes. Only show directional tilt or blur guidance when the relevant signal is reliable. Offer retry for camera or scan failures with copy specific to the known cause.
- [ ] Retain Dynamic Type, minimum 44-point touch targets, VoiceOver labels and deliberate focus transitions, reduced-motion support, and text labels for color-coded states.

## 4. Verify the combined flow

- [ ] Run the ContourApp simulator build and the existing camera, plan-walk, and tracking tests. Use the ignored local App Check plist for an authenticated device test.
- [ ] On iPhone, scan a panel and exercise direct button selection, typed and spoken requests, cloud planning, Repeat, Pause/Resume, Next step, and Done. Check tracking loss during pause, invalidation after rescan, VoiceOver focus, and the tray at accessibility text sizes.
- [ ] Keep account changes, tutorial implementation, and unverified tilt/blur diagnostics outside this pass.
