<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/readme/logo-star-white.svg">
    <img src="docs/images/readme/logo-star-black.svg" width="96" alt="The Orion star">
  </picture>
</p>

<h1 align="center">Orion Vision OS</h1>

<p align="center">
  Turn the Android phone you already have into a mixed reality headset.<br>
  Windows that stay in your room, your hands to move them, and Orion to talk to.
</p>

<p align="center">
  <a href="https://github.com/MultiX0/orion-vision-os/releases"><img src="https://img.shields.io/github/v/release/MultiX0/orion-vision-os?include_prereleases&style=flat-square&color=a8ccd8&labelColor=16161c&label=release" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/platform-Android%2010%2B-a8ccd8?style=flat-square&labelColor=16161c" alt="Android 10 or newer">
  <img src="https://img.shields.io/badge/flutter-3.44.1-a8ccd8?style=flat-square&labelColor=16161c" alt="Flutter 3.44.1">
  <img src="https://img.shields.io/badge/status-early%20alpha-a8ccd8?style=flat-square&labelColor=16161c" alt="Early alpha">
</p>

<p align="center">
  <a href="https://github.com/MultiX0/orion-vision-os/releases"><b>Download the APK</b></a>
  &nbsp;&middot;&nbsp;
  <a href="docs/HOW_IT_WORKS.md">How it works</a>
  &nbsp;&middot;&nbsp;
  <a href="docs/MODELS.md">The models</a>
  &nbsp;&middot;&nbsp;
  <a href="SUPPORTED_DEVICES.md">Supported phones</a>
</p>

<p align="center">
  <img src="docs/images/view_apps_in_the_room.jpg" alt="The app grid floating in my room, seen from inside the viewer">
</p>

The phone goes into a cheap phone VR viewer, its back camera shows you the room, and windows float in that room: a
browser, YouTube, notes, settings and more. You move them with your hands and you talk to Orion, the voice assistant,
to open, close and search.

This is the project from my video. It is an early alpha: it works on my phone, it gets hot, and a lot is still
changing.

## Get it running

1. **Download** the newest `OrionVisionOS-*.apk` from the [releases](https://github.com/MultiX0/orion-vision-os/releases)
   on your phone, open it, and allow installing apps from your browser or file manager when Android asks.
2. **Open Orion Vision OS** and allow the camera and the microphone.
3. **The two keys are optional.** The first screen asks for a Fish Audio key, then for a language model key. Press
   **Skip** on either one and the system still runs. You can add them later in Settings > Assistant.
4. **Put the phone in the viewer** in landscape. The home view appears in front of you. Say "Orion" or press a volume
   key to talk.

Needs Android 10 or newer. Windows that stay in the room need ARCore; on a phone without it the windows follow your
head instead.

## What you need

1. **A phone.** It runs the whole system: the cameras, the motion sensors, the screen, the processor and the AI models
   are already in it. See [supported phones](#supported-phones).
2. **A phone VR viewer.** Any one works if its front leaves the back cameras of the phone uncovered, because the system
   has to see the room. They start at about 15 USD. Mine is a VR Shinecon that cost about 25 USD. I am designing our
   own 3D-printed viewer; until it is done, use any viewer you have.
3. **API keys, if you want them.** Both are optional:

   | Key | What it adds | Without it |
   |---|---|---|
   | [Fish Audio](https://fish.audio/?fpr=ipdev) | Speech to text and Orion's own voice | The phone's own speech recognition and voice are used |
   | A language model: Claude, ChatGPT, Gemini, Groq, DeepSeek, Mistral, xAI, OpenRouter, or any server that speaks the OpenAI API | The assistant understands what you ask and acts on the windows | The headset, the windows and the hands all work. Simple commands (open, close, move, scroll, volume) still run on the phone, and anything else waits for a key |

## AR, VR, MR

- **AR, augmented reality:** you see the real world as it is, with digital things added on top. Camera filters and
  Pokemon GO are AR.
- **VR, virtual reality:** you see no real world at all. Everything in front of you is made.
- **MR, mixed reality:** the two together. From VR we take the viewer that covers your eyes and gives each eye its own
  picture. From AR we take the real world staying in view. And the digital things behave like real objects: open a
  window, put it somewhere, turn your head or walk, and it stays exactly where you left it. You can grab it, move it
  and resize it.
- **XR, extended reality:** one name for all three.

## How it works

The system is a stack of layers.

| Layer | What it does |
|---|---|
| Camera | The phone sits in the viewer with its back camera uncovered. The camera picture goes straight to the screen, so you wear the viewer and still see the room. This is called passthrough. |
| One picture per eye | The screen is split in two, one half per eye, and each half is bent on purpose so the lenses of the viewer bend it back into a normal picture. |
| Tracking | ARCore, Google's AR library for Android, looks at the camera picture and the motion sensors and works out where the phone is in the room and where it points. Not only turning your head: walking forward and back too. |
| Windows | The windows are drawn over the camera picture. Each one has a saved place in the room, and the system keeps working out where to draw it from where your head is. |
| Smoothness | The last picture is turned with your head from the motion sensor, even if the rest of the system is a little late, so the view does not lag behind your head. |
| Hands | The same camera sees your hands. The system finds your fingers, and a pinch is a click: scroll, open apps, grab windows. |
| Voice | Say "Orion" and ask: open an app, close everything on the screen, search for something. |

<table>
  <tr>
    <td><img src="docs/images/view_pinch.jpg" alt="Pinching to click"></td>
    <td><img src="docs/images/view_grab_a_window.jpg" alt="Grabbing a window with one hand"></td>
  </tr>
</table>

Every layer in more detail, with pictures: [docs/HOW_IT_WORKS.md](docs/HOW_IT_WORKS.md).

## Supported phones

Windows that stay in place need ARCore, and ARCore does not run on every Android phone. Google keeps an official list
of certified devices, with phones from Samsung (the S and Note lines and part of the A line), Google Pixel, Xiaomi,
OnePlus and many others. The phone also needs Google services, because ARCore is installed from Google Play as
"Google Play Services for AR".

- The full list, by brand and model: [SUPPORTED_DEVICES.md](SUPPORTED_DEVICES.md)
- Tested by me so far: **Samsung Galaxy S22 Ultra (Snapdragon)**.
- **No ARCore on your phone?** The system still runs, but the windows follow your head instead of staying in the
  room.

## The models

| Job | Model | Notes |
|---|---|---|
| Wake word "Orion" | my own model | small, always on, runs on the phone; catches 83.1 % of wake words from voices it never heard at 0.22 false wakes per hour |
| Hands | MediaPipe hand landmarks (Google) | 21 points per hand; from them the system knows when you pinch |
| Hands, next version | my own models | in the app behind Settings > Developer, still in training |
| Speech to text and voice | Fish Audio, or the phone's own | optional key |
| Assistant | the language model you choose | optional key |

The data, the numbers and the graphs for each model: [docs/MODELS.md](docs/MODELS.md). The wake word model is also
attached to the [releases](https://github.com/MultiX0/orion-vision-os/releases).

## Build it

You need Flutter 3.44.1, the Android SDK 36, NDK 28.2 and CMake 3.22 (for the wake word audio frontend), and Java 17
or newer.

```
flutter pub get
flutter build apk --release --split-per-abi
```

The phone's APK is `build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`. `install.ps1` installs it on the
connected phone with adb and starts it. The release build is signed with your machine's debug key until you set up
your own keystore in `android/app/build.gradle.kts`.

The checks every change has to pass:

```
flutter analyze
flutter test
cd packages/orion_assistant && flutter test
cd packages/orion_glass && flutter test
```

## Code

| Path | What |
|---|---|
| `lib/` | The app: the shell, the windows, the hands, the head tracking, the voice session, the setup screen |
| `packages/orion_assistant/` | The voice assistant: provider clients, the tool loop, the on-device fast commands, Fish Audio voice |
| `packages/orion_glass/` | The glass UI kit: windows, buttons, keyboard, home view |
| `android/app/src/main/kotlin/` | Camera, ARCore, the native compositor, hand models, wake word, audio |
| `android/app/src/main/cpp/` | The wake word audio frontend (TFLite Micro) |
| `assets/wake/` | The wake word model and its codec file |
| `test/` | Tests, including replays of recorded hand and head sessions |
| `tools/` | Scripts that made the test fixtures for the hand models and the hand mask |

How the code is organised, and the rules for changing it: [AGENTS.md](AGENTS.md).

## Working on it with an AI assistant

The repository is written down for AI coding assistants as well as people. [AGENTS.md](AGENTS.md) has the map of the
code, how each part works, the commands, the goals, and the rules for code, comments, tests and commits. Give your
assistant the repository and a message like:

> I'm working on Orion Vision OS (https://github.com/MultiX0/orion-vision-os), a Flutter and Kotlin app that turns an
> Android phone into a mixed reality headset. Read AGENTS.md first, then help me: *what you want to do*.

## Privacy

Orion keeps no logs and collects nothing: no analytics, no crash reports, no device identifiers, no recordings. Your
keys stay in the phone's Keystore and go only to their own service.

What leaves the phone, and only when you use it:

- Fish Audio (with its key): your command after the wake word, for speech to text, and Orion's replies, for its voice.
- The language model you chose, and only that one: your command, the list of open windows, your notes, and a
  screenshot of the focused window or a camera picture when the command needs one. OpenAI is asked not to store the
  conversation.
- The pages you open in the browser windows, as in any browser.
- Google Play Services for AR, and Android's own WebView and text to speech.

While a password field is focused, screenshots of that window return nothing. The assistant never types passwords and
asks before sending messages or payments.

## Status

- Early alpha, not a stable release.
- The phone gets hot. Several AI models and the camera run at the same time, and my phone (the Snapdragon S22 Ultra)
  is known for heat. Making the system lighter is most of the work that is left.

## What is coming

- My own hand models, once they pass their targets.
- Our own 3D-printed viewer. This is the design:

  ![The Orion MR viewer design](docs/images/orion_mr_viewer_design.jpg)

- More tested phones.

## Contributing

Bug reports, ideas and pull requests are welcome. Open an issue first for anything large, so we can agree on the shape
before you spend time on it. Read [CONTRIBUTING.md](CONTRIBUTING.md) before you send code.

## Credits

Orion Vision OS is made by **MultiX0**: [github.com/MultiX0](https://github.com/MultiX0).

- Tracking: [ARCore](https://developers.google.com/ar) by Google
- Hands: [MediaPipe](https://developers.google.com/mediapipe) by Google (Apache-2.0)
- Voice: [Fish Audio](https://fish.audio/?fpr=ipdev)
- Wake word frontend: TFLite Micro (Apache-2.0) and kissfft (BSD-3-Clause), in `android/app/src/main/cpp/microfrontend`
- Fonts: Inter, Playfair Display, DM Mono and Noto Sans Arabic (SIL OFL 1.1)
- Icons: Framework7 Icons (MIT) and Simple Icons (CC0)
