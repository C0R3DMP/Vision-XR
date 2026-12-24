# Contributing to Orion Vision OS

Thanks for looking. Orion Vision OS turns an Android phone into a mixed reality headset, and it is maintained by one
person, MultiX0 (https://github.com/MultiX0), so small, focused changes get reviewed fastest.

## Before you start

- Read [AGENTS.md](AGENTS.md). It is the full guide to the code: the map, how every part works, the commands, the
  goals, and the rules for code, comments, tests and commits. It is written for people and AI coding assistants alike.
- For anything larger than a bug fix, open an issue first and describe the plan, so we agree on the shape before you
  spend time on it.
- Please do not open a public issue for a security problem. Contact me through GitHub
  (https://github.com/MultiX0) and ask for a private channel, without the details.

## Setting up

You need Flutter 3.44.1, the Android SDK 36, NDK 28.2 and CMake 3.22, and Java 17 or newer.

```
flutter pub get
flutter analyze
flutter test
cd packages/orion_assistant && flutter test
cd packages/orion_glass && flutter test
flutter build apk --release --split-per-abi
```

The phone APK is `build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`; `install.ps1` installs and starts it.

## Sending a change

1. Branch from `main`.
2. Keep the change focused: one fix or one feature.
3. Add tests: a failing test for a bug, tests for the logic of a feature, a golden when the look matters.
4. Update the docs in the same change when it affects how something works or a number in `docs/MODELS.md`.
5. Run `flutter analyze` and the three test suites. All must pass.
6. Open a pull request into `main` and fill in the template: what changed, why, how you tested it, and on which phone.

Commit subjects are short imperative sentences in sentence case, with no prefix and no full stop, for example
`Fix the window bar hit area at 2 m`. A body explains what and why when the subject is not enough.

## Reporting a bug

Say which phone and Android version, which viewer, whether the keys were set or skipped, what you did, what you
expected and what happened. A short screen recording helps a lot. Remove keys and personal details from anything you
attach.
