# AGENTS.md

This file is for anyone who works on the code, people and AI coding agents alike. It explains what Orion Vision OS
is, how every part works, where things are, how to build and test, what is worth improving, and the rules for code,
comments, docs, tests and commits. Read it before you change anything.

The user-facing description is in [README.md](README.md). The layers with pictures are in
[docs/HOW_IT_WORKS.md](docs/HOW_IT_WORKS.md), and the models with their data and numbers in
[docs/MODELS.md](docs/MODELS.md).

## 1. What the project is

Orion Vision OS turns an Android phone into a mixed reality headset. The phone sits in a cheap phone VR viewer with
its back camera uncovered. The app shows the camera picture to each eye (passthrough), tracks the phone in the room
with ARCore, draws windows that stay where they were put, reads the wearer's hands from the same camera, and listens
for the wake word "Orion" to start a voice assistant that can act on the windows.

Everything runs on the phone. Two cloud services are optional and need the wearer's own keys: Fish Audio (speech to
text and Orion's voice) and a language model provider (the assistant's reasoning). With no keys at all, the headset,
the windows, the hands and the on-device fast commands still work.

## 2. Goals

In order of importance:

1. **Comfort.** 60 frames per second in both eyes, no lag behind the head, windows that do not drift. A dropped
   frame or a swimming window is a bug, not a detail.
2. **Heat and battery.** Today the phone reaches its heat limit after a few minutes. Making the system lighter
   without losing comfort is the biggest open job.
3. **Hands that just work.** A pinch is caught every time and never fires by itself. Targets for the pinch model:
   98 % of pinches caught and at most 0.1 false presses per minute with an open hand.
4. **Works without keys.** Every feature that can run on the phone keeps running when the wearer skips both keys.
   Cloud features fail politely, with a short line in the voice capsule, never with a crash or a stuck state.
5. **Privacy.** No logs, no analytics, no crash reports, no identifiers. Data leaves the phone only for a service the
   wearer configured, and only what that service needs (see [Privacy](README.md#privacy)).
6. **More phones.** Anything that only works on the Galaxy S22 Ultra is a limitation to remove, not a feature.

## 3. Map of the repository

| Path | What is there |
|---|---|
| `lib/main.dart` | Entry point. Creates the runtime and runs the app |
| `lib/app/` | Wiring: `di.dart` builds `OrionRuntime` (every service, created once), the voice session, the assistant adapter, the performance governor, speech capture |
| `lib/core/` | Pure logic with no widgets: settings, the key vault, head tracking, spatial maths, hand tracking and geometry, the One Euro filter, window manager interface, app registry |
| `lib/core/platform/` | The only Dart code that talks to Kotlin: thin wrappers over the method and event channels |
| `lib/shell/` | What the wearer sees: the scene, one view per eye, the lens shader, windows, home grid, HUD, voice capsule, settings panel, interaction and ray casting |
| `lib/windows/` | The window manager implementation and web window options |
| `lib/browser/` | The browser window, its ornament bar, and the browser tools for the assistant |
| `lib/setup/` | First start: the key setup screen and the gate that shows it |
| `lib/wake/` | The Dart side of the wake word: events, cooldown, settings |
| `packages/orion_assistant/` | The voice assistant as a separate package: provider clients (`api/`), the tool loop (`loop/`), the on-device intent router (`fast/`), tool schemas (`tools/`), the system prompt (`prompt/`), memory (`memory/`), voice (`voice/`), ports the app implements (`ports/`) and fakes for tests (`fake/`) |
| `packages/orion_glass/` | The glass UI kit: theme, glass windows and buttons, keyboard, home view, icons, fonts. No Material or Cupertino widgets |
| `android/app/src/main/kotlin/dev/orion/vision/` | Native modules: camera and ARCore, passthrough renderer and native compositor, head sensors, hand models (MediaPipe and ONNX), wake word, audio, web windows, Shizuku, secure storage |
| `android/app/src/main/cpp/` | Native code: the wake word audio frontend (TFLite Micro and kissfft) and the compositor |
| `shaders/lens.frag` | The lens distortion shader, one pass per eye |
| `assets/wake/` | The wake word model and its codec file |
| `test/` | App tests, grouped like `lib/`: `app`, `browser`, `hands`, `setup`, `shell`, `spatial`, `wake`, with goldens and fixtures next to the tests that use them |
| `tools/` | Python and Java scripts that produced the test fixtures for the hand models and the hand mask. Not part of the app |
| `data/arcore-devices.json` | Google's ARCore device list, the source of `SUPPORTED_DEVICES.md` |
| `docs/` | How it works, the models, and the pictures and graphs they use |

## 4. How it works

### 4.1 Startup

`main.dart` calls `OrionRuntime.create()` in `lib/app/di.dart`. That builds every service once: settings, the key
vault, head tracker, hand tracker, window manager, compositor, wake detector, assistant and voice session. There is no
service locator and no state management package. Services are plain Dart classes, most of them `ChangeNotifier`s, and
widgets get them from the runtime. `SetupGate` shows the key setup screen until `settings.setupDone` is true, then the
shell.

### 4.2 Dart and Kotlin

The heavy work is native. Dart talks to it through named channels, all wrapped in `lib/core/platform/`:

| Channel | Kotlin side | What it carries |
|---|---|---|
| `orion/camera`, `orion/camera/status` | `CameraModule`, `ArCamera` | Camera start and stop, the external texture, ARCore state |
| `orion/head` | `HeadSensors` | Head pose from the gyro, for the late warp |
| `orion/spatial` | `CameraModule`, `ArCamera` | The ARCore pose and anchors |
| `orion/compositor` | `NativeCompositor` | The native layer that draws passthrough and late-warps the last frame |
| `orion/hands`, `orion/hands/control`, `orion/hands/mask`, `orion/hands/models` | `HandsModule`, `HandModels`, `HandSegmenter` | Hand points per frame, model switches, the hand mask |
| `orion/wake`, `orion/wake/events` | `WakeModule`, `MicroFrontend` | Wake word on and off, wake events with their score |
| `orion/audio` | `AudioModule` | Playback of Orion's voice |
| `orion/speech`, `orion/speech/events` | `SpeechModule` | The phone's own speech recognition, without a Fish Audio key |
| `orion/web`, `orion/web/events` | `WebWindowModule` | Off-screen WebViews drawn into windows |
| `orion/secure` | `SecureStore` | Keys encrypted with the Android Keystore |
| `orion/shizuku` | `ShizukuModule` | Real Android apps in windows, through Shizuku |
| `orion/perf`, `orion/system` | `PerfHints`, `SystemStats` | Performance hints, thermal headroom, battery |
| `orion/shell`, `orion/keys` | `MainActivity` | Permissions, keep the screen on, volume keys |

Rule: nothing above `lib/core` calls a channel directly. A new native feature gets a wrapper in
`lib/core/platform/` and a fake for tests.

### 4.3 The picture

1. The camera frame arrives as an external texture. ARCore gives the camera pose for that frame.
2. `lib/shell/scene.dart` places every window from its saved anchor (`WindowAnchor` in `lib/core/window_manager.dart`)
   and the head pose. Anchors have a frame: World windows are fixed in the room, Follow windows move with the
   wearer's position, Screen windows are fixed to the head.
3. `eye_view.dart` and `lens_eye.dart` draw one view per eye, and `shaders/lens.frag` bends each view so the viewer's
   lenses bend it back.
4. Right before the frame is shown, the native compositor turns the last finished picture with the newest gyro
   reading (late warp), so the view keeps up with the head even when a frame is late.
5. `lib/app/perf_governor.dart` watches frame times and thermal headroom and steps down a quality ladder to keep 60
   fps: live blur goes first, then window shadows and mipmapped pages, then the hands drawn over the windows, and the
   display drops to 30 Hz only as the last step. Android's thermal headroom sets a floor before throttling starts.

### 4.4 Hands

1. Kotlin runs the hand model on camera frames: MediaPipe Hand Landmarker today, or my own ONNX models behind
   Settings > Developer. The result is 21 points per hand.
2. `lib/core/hand_tracker.dart` filters the points (One Euro filter, `one_euro.dart`), keeps hand identity, and turns
   the thumb tip to index tip distance into pinch state with hysteresis. Tunables live in `hand_tunables.dart`.
3. `lib/shell/ray_caster.dart` casts a ray from the hand into the scene, `interaction.dart` decides what the pinch
   means (click, drag, scroll, grab a window bar, resize), and `pointer_synth.dart` turns it into pointer events for
   the window under the ray.
4. Recorded and synthetic sessions in `test/hands/fixtures/` replay through the same code in tests, so a change to
   filtering or pinch logic is measured against them, not guessed.

### 4.5 Voice

1. `WakeModule` keeps the microphone open and runs the wake word model (`assets/wake/orion_wake_mo.onnx`) on a
   MicroFrontend feature stream. The detector scores every 8 frames, takes the median of the last 3 scores, and
   fires above the threshold in the codec file. A volume key press starts listening too.
2. `lib/app/capture_speech.dart` gets the command. With a Fish Audio key the wake loop records it and Fish Audio
   turns it into text. Without one, the wake loop pauses and the phone's own recognizer listens
   (`lib/app/phone_speech.dart` and `SpeechModule`), then the wake loop resumes.
3. `OrionAssistant.handleCommand` in `packages/orion_assistant/lib/src/loop/orion_assistant.dart` first tries the
   on-device router (`fast/intent_router.dart`): a grammar for simple commands in English and Arabic that answers in
   under a millisecond and never guesses. A matched command runs on the phone with no network.
4. Anything else goes to the language model the wearer chose, with the tool schemas from `tools/tool_schemas.dart`
   and the system prompt from `prompt/system_prompt.dart`. The loop streams the reply, validates every tool input,
   and runs tools in `reversibleTools` as soon as their input is complete. Tools that cannot be undone with one
   gesture wait for the end of the message, and anything that sends a message or pays asks the wearer first.
5. With no model key, the router still works and other commands end with a short "no API key" line.
6. The reply is spoken with Fish Audio (with its key) or Android's text to speech, and `voice_session.dart` drives
   the capsule: listening, processing, speaking, done or error.

Providers live in `api/`: `anthropic_client.dart`, `openai_client.dart`, `openai_responses_client.dart`,
`gemini_client.dart`, and `provider_catalog.dart` for the list and their models. All of them map to the neutral types
in `llm_types.dart`, so the loop never knows which provider it talks to.

### 4.6 Keys and settings

- Keys are stored only through `KeyVault` (`lib/core/key_vault.dart`), which writes through `orion/secure` to the
  Android Keystore. One key per provider id, plus `fish_audio`. Keys are never written to settings, logs or files.
- Each key is checked with one real call on the setup screen before it is kept. Both steps can be skipped.
- Settings are `ShellSettings` in `lib/core/settings.dart`, saved as `settings.json` in the app's external files
  directory. A new setting needs a default that reads correctly from an older `settings.json` that does not have it.

## 5. Build, run and test

Toolchain: Flutter 3.44.1, Android SDK 36, NDK 28.2.13676358, CMake 3.22, Java 17 or newer. `minSdk` is 29.

```
flutter pub get
flutter analyze
flutter test
cd packages/orion_assistant && flutter test
cd packages/orion_glass && flutter test
flutter build apk --release --split-per-abi
```

- The phone APK is `build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`. `install.ps1` installs it with adb and
  starts it. The x86_64 APK is for the emulator, which has no ARCore and no real camera, so use it for layout only.
- Goldens: the shell, the settings and the setup screen have golden images in `test/**/goldens/`. When you change how
  something looks on purpose, run `flutter test --update-goldens` for that test, open the new image and check it
  before you commit it. A failing golden writes its diff to a `failures/` folder that is ignored by git.
- Replays: hand and head changes must pass the replay tests in `test/hands/` and `test/spatial/`. If you change a
  number in `hand_tunables.dart`, say in the pull request which replay moved and by how much.
- On a phone: anything about comfort, heat, tracking or hands must be tried on a real phone in a viewer. Write in the
  pull request which phone, for how long, and what you saw (frame rate in the HUD, thermal state).

## 6. Rules for code

- **Keep the layers.** `lib/core` has no widgets and no channels outside `platform/`. `lib/shell` draws and handles
  input and holds no business logic that a test cannot reach. The assistant package knows nothing about Flutter
  widgets outside `ui/`, and talks to the app only through its ports.
- **Dart:** follow `analysis_options.yaml` (flutter_lints). `flutter analyze` must report nothing. Keep lines to about
  120 characters and match the style of the file you are in; do not reformat code you are not otherwise changing.
  Prefer `final`, explicit types on public members, and small classes with one job. No new state management package,
  no code generation.
- **Kotlin:** one module per concern, named `SomethingModule` when it owns a channel. Heavy work stays off the main
  thread. Release native resources (camera, sessions, ONNX sessions, audio) in the module's stop or dispose path.
- **Performance:** nothing allocates per frame on the hot paths (scene, hand tracker, compositor). Measure before and
  after with the HUD or `perf_sweep` and put the numbers in the pull request.
- **Dependencies:** pin exact versions in `pubspec.yaml` and Gradle. A new dependency needs a reason in the pull
  request, a licence that allows redistribution, and a size check of the APK.
- **Network:** the app talks only to the services the wearer configured, Google Play Services for AR, and the pages
  opened in browser windows. No analytics, no telemetry, no remote config, no update checks.
- **Secrets:** never commit a key, a token, a keystore or a `.env` file. `secrets/` is ignored for local files.
  Tests use fake keys from the fakes in `packages/orion_assistant/lib/src/fake/`.
- **Generated files:** `packages/orion_glass/lib/src/brand/glyph_data.dart` and
  `packages/orion_glass/lib/src/home/brand_glyph_data.dart` are generated from the icon sets named in their headers.
  Do not edit them by hand.
- **Platform support:** guard every ARCore, Shizuku or vendor-specific call so a phone without it still runs.

## 7. Rules for comments and docs

- Write plain English, short sentences, present tense. Explain why the code does what it does and what it guarantees.
  Do not narrate what the next line obviously does.
- Doc comments (`///`) on every public class and on any member whose behaviour is not obvious from its name. Units go
  in the comment (metres, radians, milliseconds, 0..1).
- A comment describes the code as it is. When a number came from a measurement, say what was measured and what it
  showed, so the next person can measure again. No references to tickets, chats, logs or files that are not in the
  repository, no names of people, and no TODO without an issue link.
- Typography: a plain hyphen, a comma or a colon, never an em dash or an en dash. No emoji anywhere in code,
  comments, docs, commit messages or UI strings.
- User-facing text in the app is short and calm: "No API key yet. The manual controls still work." Not "Oops!" and
  not exclamation marks.
- Docs live in `README.md`, `docs/` and this file. When a change affects how something works, what the wearer sees,
  or a number in `docs/MODELS.md`, update the doc in the same pull request.

## 8. Rules for tests

- Every bug fix comes with a test that fails before the fix.
- Every new feature comes with tests for its logic. UI that matters for comfort or layout gets a golden.
- Tests do not touch the network, real keys or real channels. Use the fakes and the ports.
- Keep tests fast. A test that needs more than a few seconds belongs in a replay with a fixture, not a timer.
- Fixtures are small and synthetic or recorded by the scripts in `tools/`. Never commit a recording with a person's
  voice, face or room in it.

## 9. Rules for commits and pull requests

- One change per commit. The subject is a short imperative sentence in sentence case with no prefix and no full stop:
  `Add pinch hysteresis to the hand tracker`, `Fix the window bar hit area at 2 m`.
- A body when the subject is not enough: what changed and why, wrapped at 72 characters.
- Nothing else in the message: no tags, no ticket numbers, no generated summaries, no trailers.
- Branch from `main`, open a pull request into `main`, and keep it focused. `main` is never pushed to directly.
- The pull request says what changed, why, how it was tested (tests, replays, which phone), and the before and after
  numbers for anything about performance, hands or the wake word.
- Before you open it: `flutter analyze` is clean, all three test suites pass, and the docs match the code.

## 10. How to improve the system

Good places to start, with how to know it worked:

- **Heat:** profile a 10 minute session on a phone and find the biggest steady cost (camera resolution, hand model
  rate, blur, WebView redraws). Success is a longer time to thermal throttling at the same frame rate.
- **Hand models:** make the in-training landmark model smaller and faster than MediaPipe while keeping its fingertip
  accuracy (see [docs/MODELS.md](docs/MODELS.md#hands)). Success is the same or better numbers on the same test sets,
  at a lower time per frame on the phone.
- **Pinch:** reach 98 % of pinches caught and at most 0.1 false presses per minute on the replay fixtures.
- **Fast commands:** add phrasings to the intent router in English and Arabic. Every new rule needs tests for the
  phrases it must match and the ones it must leave for the language model.
- **Phones:** test on another ARCore phone and report what breaks: camera field of view, lens fit, frame rate, heat.
- **Without keys:** look for any feature that stops working when both keys are skipped and could run on the phone.

Before starting something large, open an issue and describe the plan, so the work is not wasted.

## 11. Things not to do

- Do not add a feature that sends data anywhere the wearer did not configure.
- Do not log keys, transcripts, camera frames or audio, even in debug builds.
- Do not break the no-keys path: run the app once with both keys skipped after any change to setup or the assistant.
- Do not lower the frame rate to make something else work. Find another way, or put it behind a setting.
- Do not change a model file in `assets/` without its numbers in `docs/MODELS.md` and its codec file.
- Do not commit build outputs, APKs, recordings, large data or anything from `secrets/`.
