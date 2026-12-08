# Contour

**GT iOS Club — Fall 2026**

Contour helps people who can't see a flat control panel press the right button
on it. Point the phone at a microwave, a lift panel, a washing machine; the app
reads the panel, you say which control you want, and it guides your finger there
with haptics, audio, and speech until you're on it.

The hard part isn't any one of those things. It's that three student teams have
to build them at the same time, on different schedules, without blocking each
other. That's what this repo's shape is for.

---

## Where it stands

Demo Day was **Wednesday, December 2, 2026**. The demo task is a cook time on a
real microwave: the user says *"Cook for a minute and a half"*, the phone reads
the plan back (*"Minute and a half: 1, 3, 0, Start."*), then guides a finger to
each of the four keys in turn.

What's on `main`:

- **Scan.** One tap on the camera view takes up to three photos and maps the
  panel's keys and labels, on the phone.
- **Ask.** Say a key ("Start") or a cook time, or pick a key from the on-screen
  list.
- **Guide.** The camera follows the fingertip. Spoken directions, a beat that
  speeds up near the key and haptics lead it there, and "Stop" says it has
  arrived.
- **Cook times.** Any one clear time from 1 second to 99:59 becomes a list of
  keys the app walks through one at a time.
- **Optional planner.** Free-form requests can go to an OpenAI planner on our
  server, if the build includes its config.

What it doesn't do yet:

- It can't tell that a key was pressed. After each key the user says "next", or
  taps **Move on**.
- It has only been tuned on two microwaves: a Magic Chef and the Demo Day
  microwave.
- It hasn't been tried with blind users.

---

## How it works

**Scan** ([`SurfaceUnderstanding`](Packages/SurfaceUnderstanding/README.md)).
Each photo goes through three stages:

1. `PanelDetector` finds the panel with Vision rectangle detection. Of the
   candidates holding (nearly) the most keys, it picks the tightest one, not
   the biggest.
2. `ButtonDetector` finds the keys.
3. `LabelReader` reads each key with Vision text recognition. It leaves a label
   empty rather than guess.

Then `KeypadReader` re-reads the panel in tiles and fits a phone-style
1-2-3 grid to the digits it found, so digits Vision missed (the 0 above all)
still get a place. It needs at least five digits that line up, in all three
rows; otherwise it leaves the map alone. `TargetMatcher` turns what the user
said into a key, and tells "not on this panel" apart from a low-confidence
match.

**Track** ([`Tracking`](Packages/Tracking/README.md)). On a phone with ARKit
world tracking, the app uses the `magsacHybrid` method (otherwise feature
matching alone):

- OpenCV ORB features in the live frame are matched back to the scan photo, and
  MAGSAC throws out bad matches.
- ARKit tells it how the phone moved, so it knows where to look next and can
  carry the panel through short gaps.
- The fingertip is the index-finger tip from Vision hand-pose detection.

The fingertip is placed on the panel's flat map, in normalized panel
coordinates.

**Guide** ([`ContourFeedback`](Packages/ContourFeedback/README.md)).
`LiveFeedbackEngine` runs one beat clock for sound and haptics, from about once
a second far away to six times a second at the key.

- Directions use 17 prerecorded clips ("Move left", "A little upward", "Stop",
  and others). Longer lines, like the read-back, use the iPhone's speech.
- A key counts only after the fingertip stays in an oval inside it for
  1.25 seconds, and never while another key is nearer the finger.
- If the panel is lost for more than a moment, guidance goes quiet and says so.
  It doesn't steer from a stale position.

**Cook times** (`ContourApp/ContourApp/Voice/CookTimePlan.swift`). The phone
parses the time itself and refuses rather than guesses: "2 or 3 minutes" or
"cook for 5" gets no plan. The key order depends on the panel:

- **Time Cook, digits, Start** on a panel that has Time Cook.
- **Digits, then Start** on a panel like the Demo Day one, where tapping a digit
  doesn't start cooking.

The plan is read back before guidance starts. Cook times never go to the
server.

**Optional planner** (`ContourApp/ContourApp/OpenAI/`, and `TaskPlanner.swift`
in `SurfaceUnderstanding`).

- **What it gets.** A request the phone can't handle itself (not a key name, no
  time) can be sent to a Firebase function that asks OpenAI for a list of keys.
  It sends only the request text and the keys' ids and labels, never images or
  audio.
- **How plans are checked.** Every plan is held to the phone's rules: each step
  must be one clear key, and the sentence spoken is rebuilt from the key names.
- **Failure.** Any failure falls back to the phone's own match.
- **Where the server lives.** Its code is not in this repo.

---

## The one rule

> **Every package's shipping code depends on `ContourCore` and nothing else.**
> **Test targets may also use `ContourMocks`.**
> **One agreed exception: Tracking's C++ matcher uses OpenCV.**

`ContourCore` holds the shared types and the three protocols, and depends on
nothing. Every other package depends only on it, so no team can import another
team's code. `ContourApp` and `Harness` are the only places the packages meet.

That holds *within* a team too. Experience owns `ContourFeedback`, `ContourUI`
and `ContourMocks`, and they still can't import each other.

**The OpenCV exception.** `Tracking` has a second source target,
`ContourFeatureMatcher` (C++), which links OpenCV through
[`opencv-spm`](https://github.com/yeatse/opencv-spm), pinned to an exact version
(agreed in #81). OpenCV stays behind a C interface: no Swift file imports it,
and it never reaches `ContourCore`.

```
                                    ┌──────────────────┐
                                    │   ContourCore    │   types + protocols. depends on nothing.
                                    └─────────▲────────┘
          ┌─────────────────┬─────────────────┴─────────────────┬─────────────────┐
  ┌───────────────┐ ┌───────────────┐ ┌───────────────┐ ┌───────────────┐ ┌───────────────┐
  │    Surface    │ │    Tracking   │ │    Contour    │ │    Contour    │ │    Contour    │
  │ Understanding │ │  (+ OpenCV in │ │    Feedback   │ │       UI      │ │     Mocks     │
  │               │ │  C++ matcher) │ │               │ │               │ │               │
  ├───────────────┤ ├───────────────┤ ├───────────────┤ ├───────────────┤ ├───────────────┤
  │    Surface    │ │    Tracking   │ │   Experience  │ │   Experience  │ │   Experience  │
  └───────┬───────┘ └───────┬───────┘ └───────┬───────┘ └───────┬───────┘ └───────┬───────┘
          └─────────────────┴─────────────────┼─────────────────┴─────────────────┘
                                   ┌──────────┴─────────┐
                                   │ ContourApp (iOS)   │   the wiring. may depend on everything.
                                   │ Harness   (macOS)  │   (Harness uses Core, Feedback, Mocks)
                                   └────────────────────┘
```

`Scripts/check-dependencies.sh` enforces this, and CI runs it on every PR. It
checks:

- each package's local dependencies against an allow-list;
- remote packages: Tracking's exact-pinned `opencv-spm` is the agreed one. Any
  other remote package fails the check in `ContourCore` and gets a warning
  anywhere else;
- `ContourMocks` stays out of shipping targets;
- no team imports another team's package, in `Sources/` or `Tests/`;
- OpenCV headers appear only in `ContourFeatureMatcher`'s `.cpp` files;
- `ContourCore` imports no other Contour package.

If it fails on your branch, the fix is almost never "add the dependency". The
type belongs in `ContourCore`, or the wiring belongs in `ContourApp`.

---

## ContourCore is frozen

`Packages/ContourCore` is the contract every team builds against. It froze at
the end of Week 2 (Fri Sep 25). Since then its types haven't changed. The only
commit (7b98036) moved it to iOS/macOS 27 and `swift-tools-version: 6.4`.

**Any change to `ContourCore` needs sign-off from the leads of all three
teams.** A change there breaks everyone at once. If you open one:

1. Tag the leads of all three teams.
2. Say in the PR description exactly what breaks and who has to change code.
3. Update `ContourMocks` in the same PR so the fakes still match.
4. Update `COORDINATES.md` if the coordinate convention is affected.

The PR template has a checklist for this. `CODEOWNERS` names the reviewers,
but its GitHub teams don't exist yet, so it routes nothing: tag the leads
yourself.

---

## Teams

| Team | Leads | Packages | Owns |
|------|-------|----------|------|
| **Surface Understanding** | Neel, Aadarsh | [`SurfaceUnderstanding`](Packages/SurfaceUnderstanding/README.md) | Reading a panel from a photo: detection, labels, the keypad grid, matching a request to a key |
| **Tracking / Spatial** | Remy, Zaynah | [`Tracking`](Packages/Tracking/README.md) | Finding the panel and the fingertip in live frames |
| **Experience** | Ashwanth, Nancy, Anushka | [`ContourFeedback`](Packages/ContourFeedback/README.md), [`ContourUI`](Packages/ContourUI/README.md), [`ContourMocks`](Packages/ContourMocks/README.md) | Everything the user perceives: voice, sound, haptics, the camera screen, accessibility |

Shared, owned by the leads:

| | |
|---|---|
| [`Packages/ContourCore`](Packages/ContourCore/README.md) | The contract. Types + three protocols. **Frozen.** |
| `ContourApp/` | The iOS app: wiring, the camera screen, cook times, the optional planner, debug tools. |

`Packages/ContourMocks` and `Harness/` sit with Experience but serve everyone;
a change to either is reviewed by the leads as well.

**Design** (Kaylee) is a fourth track with no Swift package. It owns the app's
visual system and the feel of the guidance.

### Lanes

A lane is a named slice of a package with one owner. These match the Lanes
table in each package's README, which also lists the files.

| Team | Lane | Owner |
|---|---|---|
| Surface Understanding | Panel Detector | Aarav |
| Surface Understanding | Button Detector | Sanvi |
| Surface Understanding | Labels | Srinivas |
| Surface Understanding | Target Matching | Asav |
| Surface Understanding | Eval & Test Set | Vrishin |
| Surface Understanding | Wiring the stages (officers) | Neel, Aadarsh |
| Tracking / Spatial | Panel Registration & Lost Tracking | Miguel |
| Tracking / Spatial | Fingertip & Frame Math | Babitha |
| Tracking / Spatial | TrackingFrame emitter & latency (officers) | Remy, Zaynah |
| Experience | Haptics | Karan |
| Experience | Audio & Speech | Rishika |
| Experience | App Flow | Asav |
| Experience | Outcome Signals & Harness (officers) | Ashwanth, Nancy, Anushka |
| Experience | Accessibility & Launch (officers) | Ashwanth, Nancy, Anushka |
| Experience | Mocks & Integration (officers) | Ashwanth, Nancy, Anushka |

Many source files name their lane in the header, and the PR template asks
which lane a change sits in.
[`docs/TIMELINE.md`](docs/TIMELINE.md) is the original 11-week plan. It still
shows Week 11 (Nov 23–27) for Demo Day, which moved to Dec 2.

### Mocks and the Harness

Every protocol has a deterministic mock in `ContourMocks`: seeded, no
randomness, fixed timestamps. That way each package can be tested on its own.
`MockSurfaceMaps.microwave` is a hardcoded six-button panel.

- **Using the mocks.** Import `ContourMocks` in your package's **test target**.
  Your package's *source* target cannot see it, and CI fails the PR if it does;
  that keeps fake microwaves off a user's phone.
- **What the app uses.** The app may import anything. It uses `ContourMocks` for
  the simulator pipeline, and its guidance geometry comes from `MockGuidance`.

---

## Coordinates: read this before you write a position

Button and guidance positions are in **normalized panel space**:

```
    x = 0                        x = 1
y=0  +---------------------------+
     |  (0,0) top-left           |
     |                           |    y increases DOWNWARD
     |                    (1,1)  |             |
y=1  +---------------------------+             v
```

- Origin is **top-left**, `(1, 1)` is bottom-right.
- **`y` increases downward** — like UIKit, not like SceneKit.
- Values outside `0...1` are legal and mean "off the panel". Don't clamp them.
- **No pixel coordinates cross a package boundary.** Convert at your edge.

Full convention, with the reasoning: **[`Packages/ContourCore/COORDINATES.md`](Packages/ContourCore/COORDINATES.md)**.
Getting `y` backwards sends every user's finger the wrong way. A test in
`ContourCoreTests` pins it.

---

## Getting started

### What you need

- **macOS 27** or later — the Harness targets macOS 27
- **Xcode 27** (Swift 6.4, iOS 27 SDK) — the packages use `swift-tools-version: 6.4`
  and will not load in Xcode 26
- An **iPhone running iOS 27** for anything involving the camera. The simulator
  runs the app on the mock pipeline.

### Clone and open

```bash
git clone git@github.com:gtiosclub/contour.git
cd contour
open Contour.xcworkspace     # the workspace, NOT ContourApp.xcodeproj
```

Always open **`Contour.xcworkspace`**. It contains both app targets and all six
packages.

### Run on device

1. Plug in an iPhone running iOS 27 and trust the Mac.
2. Select the **`ContourApp`** scheme and your device.
3. **Set up local signing once.** Sign into Xcode's Apple Accounts settings.
   Copy the template from the repo root (edit instead if the local file exists):

   ```bash
   cp ContourApp/Config/Signing.example.xcconfig ContourApp/Config/Signing.xcconfig.local
   ```

   Set `CONTOUR_DEVELOPMENT_TEAM` to your 10-character team ID and
   `CONTOUR_BUNDLE_ID` to a unique ID such as `edu.gatech.contour.yourname`.
   Edit this Git-ignored file instead of changing the team in the project's
   Signing tab. Debug and Release use it; the test bundle gets a `.tests` suffix.
   Automatic signing is enabled. Without the local file, simulator builds work;
   device builds require your valid team and provisioning. Your team ID is in
   Apple Developer membership details or the DEVELOPMENT_TEAM setting from a
   project where you have already selected the team.
4. Run. First launch on a free account needs
   *Settings → General → VPN & Device Management → Trust*. A free account's
   install expires after 7 days.

On a phone the app opens straight into the live camera screen:

1. Tap **Scan panel** (or the camera view) with the panel in frame.
2. Tap again and say a key or a cook time, or open the button list.
3. With VoiceOver on, a two-finger double-tap does the main action.

Settings and Help are side pages.

### Turn on the optional planner

Without it the app does everything except free-form requests. To turn it on,
get `AppCheck.local.plist` from a lead and put it in `ContourApp/ContourApp/`.
Files in that folder are bundled automatically. It is Git-ignored. Never commit
it or paste its contents anywhere.

### Run the Harness

The Harness is a **macOS app**: no iPhone, no camera, no tracking. It builds
synthetic `TrackingFrame`s from sliders and pushes them into whatever
`FeedbackEngine` you inject.

1. Open `Contour.xcworkspace`.
2. Select the **`Harness`** scheme and **My Mac**.
3. Run (`⌘R`).

You get:

- fingertip x/y sliders that go past `0…1`;
- a tracking-quality picker;
- a target picker over the six-button mock microwave;
- outcome buttons;
- **Walk to target**, which replays a whole mock approach.

To feel the real engine instead of the printing mock, add the import and change
one line in `Harness/Harness/HarnessApp.swift`:

```swift
import ContourFeedback
@State private var model = HarnessModel(engine: LiveFeedbackEngine())
```

Then put on a blindfold and have someone else drive the sliders. That is the
actual test.

### Run the tests

```bash
# The way CI does it. Run these one at a time.
./Scripts/check-dependencies.sh
for p in Packages/*/; do (cd "$p" && swift test); done

# App tests (CI runs a listed set of suites; see .github/workflows/ci.yml)
xcodebuild test -workspace Contour.xcworkspace -scheme ContourApp \
  -destination "platform=iOS Simulator,name=iPhone 17,OS=27.0" \
  -skipMacroValidation CODE_SIGNING_ALLOWED=NO

# Just your package — seconds, no simulator, no signing
cd Packages/ContourFeedback && swift test
```

Package tests run natively on macOS, so put package logic's tests in the
package. App-level behaviour lives in `ContourApp/ContourTests`: the wiring,
cook times, the planner flow and lifecycle.

---

## Debugging on a phone

Debug builds keep a record of every run. Release builds keep none of this.

- **Traces.** `DebugTrace` writes one JSON-lines file per launch to the app's
  `Documents/Traces`. Each file records scans, what was heard, plans, each key's
  guidance and why it ended, everything said, and a once-a-second summary while
  guiding.
- **Scans.** `ScanArchive` saves every scan's photo and result to
  `Documents/Scans`.
- **Copying them to the Mac.** `Scripts/pull-traces.sh` and
  `Scripts/pull-scans.sh` copy traces and scans to the Mac. The scans folder
  works as input to the `KeypadReaderTests` real-frames scoreboard.
- **Developer Tools.** Debug builds only, reached from Help:
  - live tracking views with a tracking-method picker;
  - Review Last Scan and a guidance feedback test;
  - cook-time switches: **Use numbers first despite other labels** is on by
    default in debug builds;
  - **Straighter route**, off by default.

---

## Conventions

- **Swift 6 language mode**, strict concurrency. Everything crossing a boundary
  is `Sendable`.
- **`async`/`await` only.** No completion handlers, no delegate protocols in the
  contract.
- **Accessibility is the product, not a pass at the end.** Contour exists for
  people who can't see the panel. Every control gets a label and a trait the day
  it's added, and VoiceOver is how you test UI work.
- **One PR, one lane.** If you're touching two teams' packages, something is in
  the wrong place.

---

## Repo layout

```
contour/
├── Contour.xcworkspace          ← open this
├── ContourApp/
│   ├── ContourApp/              iOS app: wiring, camera screen, Voice/ (cook times),
│   │                            OpenAI/ (optional planner), Debug/ (traces, tools)
│   ├── ContourTests/            app tests
│   └── Config/                  signing template
├── Packages/                    every package has its own README
│   ├── ContourCore/             the contract — frozen
│   │   └── COORDINATES.md       the coordinate convention. read it.
│   ├── SurfaceUnderstanding/    Surface Understanding
│   ├── Tracking/                Tracking / Spatial (+ ContourFeatureMatcher, C++/OpenCV)
│   ├── ContourFeedback/         Experience
│   ├── ContourUI/               Experience
│   └── ContourMocks/            deterministic fakes (Experience ships these)
├── Harness/                     macOS rig for feeling guidance without a phone
├── Scripts/
│   ├── check-dependencies.sh    enforces the one rule
│   ├── pull-traces.sh           copy debug traces off a phone
│   ├── pull-scans.sh            copy saved scans off a phone
│   └── generate-*.py            rebuild the earcons and voice clips
├── docs/                        design notes (below) and TIMELINE.md
└── .github/                     CI, PR template, CODEOWNERS
```

### Design notes

- Panel hand-off and tracking: [`PANEL_TRACKING`](docs/PANEL_TRACKING.md),
  [`TRACKING_FOUNDATION`](docs/TRACKING_FOUNDATION.md),
  [`FEATURE_MATCHING_BACKEND`](docs/FEATURE_MATCHING_BACKEND.md),
  [`CAMERA_SCAFFOLD`](docs/CAMERA_SCAFFOLD.md)
- Guidance: [`GUIDANCE_ARRIVAL_HOLD`](docs/GUIDANCE_ARRIVAL_HOLD.md),
  [`GUIDANCE_LOSS_PROGRESS`](docs/GUIDANCE_LOSS_PROGRESS.md),
  [`TARGET_REQUEST_TRACKING`](docs/TARGET_REQUEST_TRACKING.md)
- App wiring: [`LAUNCH_EXPERIENCE_INTEGRATION`](docs/LAUNCH_EXPERIENCE_INTEGRATION.md),
  [`PANEL_INITIALIZATION_RESTART`](docs/PANEL_INITIALIZATION_RESTART.md),
  [`SURFACE_FALLBACK_AND_MANUAL_TEST`](docs/SURFACE_FALLBACK_AND_MANUAL_TEST.md)

---

## CI

The repo is public, so GitHub Actions is free. Every PR, every push to `main`
and any manual run start two jobs:

1. **Package isolation** on Linux: `Scripts/check-dependencies.sh`.
2. **build + test** on the `xcode-27` macOS image, with Xcode pinned to 27.0
   exactly. In order:
   - `swift test` in all six packages;
   - build `ContourApp` for the iOS Simulator;
   - `xcodebuild test` on the app's test suites (iPhone 17, iOS 27.0);
   - build `Harness` for macOS.

A new push to the same branch cancels the run in progress.

`main` requires a pull request with one approval (repo admins can bypass it).
Red CI means no merge: that's a team rule, not a GitHub setting, so check the
run before you merge.
