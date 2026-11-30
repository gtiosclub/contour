# Live Guidance Practice Implementation Plan

**Goal** — Replace the sample-panel walkthrough with one live fingertip exercise that uses Contour's camera controls and feedback without an appliance.

**Architecture** — Help pushes a full-screen practice view using the camera already owned by ContentView. A dedicated main-actor practice model subscribes to that camera, detects the fingertip with Tracking's production detector, and sends image-space movement cues through a separate LiveFeedbackEngine. The exercise has no appliance reference, capture, archive, or planner.

## 1. Practice state and geometry

- Define a single target at the image center. Render the same frame used by the detector. Aspect-fill the preview and place the target and fingertip with that same transform.
- Use the visible direction from fingertip to target to emit normalized GuidanceVector values. Require a continuous hold for arrival. Clear the hold on missing frames, pause, stream interruption, or a gap between observations.
- Emit a quiet state when the fingertip is missing. Stop practice feedback immediately on pause, navigation away, interruption, or backgrounding.
- Cover direction, arrival dwell, and interrupted dwell with deterministic tests.

## 2. Request and control flow

- Use the same camera control appearance, relative control placement, and terms as the live screen. Introduce practice explicitly and explain that the hand goes in front of the rear camera.
- Ask runs the existing on-device recognizer against a one-item practice list. Type Instead and Buttons select that same target without requiring microphone access. No request goes to the cloud.
- Repeat reads the current direction. Pause retains the exercise without emitting cues. Resume waits for fresh tracking. Done returns to Help. Keep feedback preferences and VoiceOver in mind when reading practice instructions.
- Show a recovery message when camera frames or hand detection are unavailable. Back always exits. A completed exercise explains how to start a real panel scan.

## 3. Verification

- Run the deterministic practice and camera-flow tests and build the iPhone target.
- Install and launch the build on iPhone when available. Physical hand tracking, directional cues, VoiceOver, and Dynamic Type interactions need device observation.
