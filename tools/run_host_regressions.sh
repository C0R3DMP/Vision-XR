#!/usr/bin/env bash
# Pure host-side regressions. Android APIs and real devices are not exercised.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cache="${XR_HOST_TEST_CACHE:-$work/deps}"
mkdir -p "$cache"
base=https://repo.maven.apache.org/maven2
fetch() {
  local path="$1" sha="$2" file="$cache/${1##*/}"
  if [[ ! -f "$file" ]]; then
    # Both endpoints serve Maven Central. Only accept the same pinned bytes.
    local tmp
    tmp="$(mktemp "$cache/.download.XXXXXX")"
    if ! curl -fsSL --retry 2 --max-time 120 "$base/$path" -o "$tmp"; then
      if ! curl -fsSL --retry 2 --max-time 120 "https://repo1.maven.org/maven2/$path" -o "$tmp"; then
        rm -f "$tmp"
        return 1
      fi
    fi
    if ! printf '%s  %s\n' "$sha" "$tmp" | sha256sum -c -; then
      rm -f "$tmp"
      return 1
    fi
    mv -f "$tmp" "$file"
  fi
  printf '%s  %s\n' "$sha" "$file" | sha256sum -c -
}
fetch org/jetbrains/kotlin/kotlin-compiler-embeddable/2.3.20/kotlin-compiler-embeddable-2.3.20.jar 976f989d0b5f5d80e8e8a8ad4b73da0bfc27fdd965b9fa38362b2be79ecc1337
fetch org/jetbrains/kotlin/kotlin-stdlib/2.3.20/kotlin-stdlib-2.3.20.jar 0ae12504a5040ebaf37703908483420d1a5624dd1d93f357665f8c77c848a01e
fetch org/jetbrains/kotlin/kotlin-script-runtime/2.3.20/kotlin-script-runtime-2.3.20.jar 6fcdb7da6e65cf8cc43e5aabab94bdcc48825e7933686f8a1bf694eb88f8e00e
fetch org/jetbrains/kotlin/kotlin-daemon-embeddable/2.3.20/kotlin-daemon-embeddable-2.3.20.jar 8870bab840b8087c96c4ddc06088b4aedf5131c408af3674306304f1f96af3f4
fetch org/jetbrains/kotlin/kotlin-reflect/1.6.10/kotlin-reflect-1.6.10.jar 3277ac102ae17aad10a55abec75ff5696c8d109790396434b496e75087854203
fetch org/jetbrains/kotlinx/kotlinx-coroutines-core-jvm/1.8.0/kotlinx-coroutines-core-jvm-1.8.0.jar 9860906a1937490bf5f3b06d2f0e10ef451e65b95b269f22daf68a3d1f5065c5
fetch org/jetbrains/annotations/13.0/annotations-13.0.jar ace2a10dc8e2d5fd34925ecac03e4988b2c0f851650c94b8cef49ba1bd111478
fetch junit/junit/4.13.2/junit-4.13.2.jar 8e495b634469d64fb8acfa3495a065cbacc8a0fff55ce1e31007be4c16dc57d3
fetch org/hamcrest/hamcrest-core/1.3/hamcrest-core-1.3.jar 66fdef91e9739348df7a096aa384a5685f4e875584cce89386a7a47251c4d8e9
# Only the verified dependency artifacts below enter the classpath.
compiler_cp="$(printf '%s:' "$cache"/{kotlin-compiler-embeddable-2.3.20,kotlin-stdlib-2.3.20,kotlin-script-runtime-2.3.20,kotlin-daemon-embeddable-2.3.20,kotlin-reflect-1.6.10,kotlinx-coroutines-core-jvm-1.8.0,annotations-13.0}.jar)"
junit_cp="$cache/junit-4.13.2.jar:$cache/hamcrest-core-1.3.jar"
main=android/app/src/main
test=android/app/src/test
javac_cmd=(java --module jdk.compiler/com.sun.tools.javac.Main)
mkdir "$work/java"
"${javac_cmd[@]}" -cp "$junit_cp" -d "$work/java" \
  "$main/java/dev/orion/vision"/{ProjectionFreshness,CompositorForeground,HeadSensorGate,SustainedFrameCadence,HiddenCameraCadence,ArUpdateRetry,GeometryPresentationGate,GeometryStrip,RenderSurfaceSessions,NativeCameraProjection,ViewportHandMap,CalibratedHandFeed,NativeSpatialInputGate,TaggedNaturalPresentation}.java \
  "$test/java/dev/orion/vision"/{ProjectionFreshnessTest,CompositorForegroundTest,HeadSensorGateTest,SustainedFrameCadenceTest,ArUpdateRetryTest,GeometryPresentationGateTest,GeometryStripTest,RenderSurfaceSessionsTest,NativeCameraProjectionStampTest,CalibratedHandRevisionTest,NativeSpatialInputGateTest,TaggedNaturalPresentationTest}.java
java -cp "$work/java:$junit_cp" org.junit.runner.JUnitCore \
  dev.orion.vision.ProjectionFreshnessTest dev.orion.vision.CompositorForegroundTest \
  dev.orion.vision.HeadSensorGateTest dev.orion.vision.SustainedFrameCadenceTest dev.orion.vision.ArUpdateRetryTest dev.orion.vision.GeometryPresentationGateTest dev.orion.vision.GeometryStripTest dev.orion.vision.RenderSurfaceSessionsTest dev.orion.vision.NativeCameraProjectionStampTest dev.orion.vision.CalibratedHandRevisionTest dev.orion.vision.NativeSpatialInputGateTest dev.orion.vision.TaggedNaturalPresentationTest
java -cp "$compiler_cp" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect \
  -classpath "$cache/kotlin-stdlib-2.3.20.jar:$junit_cp:$cache/annotations-13.0.jar" \
  -d "$work/pose-tests.jar" "$main/kotlin/dev/orion/vision"/{GyroHistory,PoseMath,UiSourcePose,WebMicrophoneGate}.kt \
  "$test/kotlin/dev/orion/vision"/{UiSourcePoseTest,GyroRegistrationTest,WebMicrophoneGateTest}.kt
java -cp "$work/pose-tests.jar:$cache/kotlin-stdlib-2.3.20.jar:$junit_cp" \
  org.junit.runner.JUnitCore dev.orion.vision.UiSourcePoseTest dev.orion.vision.GyroRegistrationTest dev.orion.vision.WebMicrophoneGateTest
