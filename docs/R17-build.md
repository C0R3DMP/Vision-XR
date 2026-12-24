# Reproducing R17

Restore withheld assets from a local authorized exact R17 copy:

    python3 tools/restore_r17_assets.py /path/to/authorized/r17 --check-only
    python3 tools/restore_r17_assets.py /path/to/authorized/r17

The script verifies size and SHA-256 before copying; it never downloads or overwrites differing files. Paths are ignored by Git. The verified server used Flutter 3.44.1 / Dart 3.12.1, Temurin JDK 21.0.13+2, Gradle 9.1.0, Android API 36, build-tools 36.0.0, NDK 28.2.13676358 and CMake 3.22.1. Full Flutter/Android tests, lint, ARM64 APK build and signature verification require the restored assets and authorized signing configuration. Never commit keys. The public CI runs source checks and native frame-scheduling regressions only; it does not build an APK or verify physical headsets.
