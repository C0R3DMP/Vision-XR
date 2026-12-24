plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// The commit the APK is built from, with "-dirty" when the tree has changes.
val gitCommit: String = try {
    val head = providers.exec { commandLine("git", "rev-parse", "--short=12", "HEAD"); isIgnoreExitValue = true }
        .standardOutput.asText.get().trim()
    val dirty = providers.exec { commandLine("git", "status", "--porcelain", "--untracked-files=no"); isIgnoreExitValue = true }
        .standardOutput.asText.get().isNotBlank()
    if (head.isEmpty()) "unknown" else if (dirty) "$head-dirty" else head
} catch (e: Exception) {
    "unknown"
}

// The NPU build (docs/HANDS.md section 20): `-Porion.qnn=true` (or ORION_QNN=1) builds ONNX Runtime with the QNN
// execution provider and Qualcomm's HTP libraries (arm64 only) and adds lm-r2 and pinch-v4. Off: the CPU build as before.
val orionQnn: Boolean = (project.findProperty("orion.qnn") as String?) == "true" || System.getenv("ORION_QNN") == "1"

android {
    namespace = "dev.orion.vision"
    compileSdk = 36
    ndkVersion = "28.2.13676358"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        aidl = true
        buildConfig = true
    }

    // The hand model and the wake word models are mapped straight from the APK.
    androidResources {
        noCompress += listOf("task", "tflite", "onnx")
    }

    defaultConfig {
        // A test copy beside the installed app (ORION_PROBE=1): its own id, name and data.
        applicationId = "dev.roselab.orion.integration"
        minSdk = 29
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        buildConfigField("String", "GIT_COMMIT", "\"$gitCommit\"")
        buildConfigField("long", "BUILD_TIME_MS", "${System.currentTimeMillis()}L")
        buildConfigField("boolean", "ORION_QNN", "$orionQnn")
        externalNativeBuild {
            cmake {
                arguments += listOf("-DANDROID_STL=c++_static")
            }
        }
    }

    // The wake word's micro frontend, C from TFLite Micro, built with the NDK.
    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = "3.22.1"
        }
    }

    // Android calls in the JVM tests return defaults instead of throwing (HandModelsFallbackTest runs HandModels,
    // whose clock and logging are Android's).
    testOptions {
        unitTests.isReturnDefaultValues = true
    }

    sourceSets {
        // The hand models' parity fixtures (tools/hand_models/export_fixtures.py): JVM tests and the emulator's.
        getByName("test").resources.srcDir("src/test/fixtures")
        getByName("androidTest").assets.srcDir("src/test/fixtures")
        if (orionQnn) getByName("main").assets.srcDir("src/qnn/assets")
    }

    if (orionQnn) {
        packaging {
            jniLibs {
                // The S22 Ultra's Snapdragon 8 Gen 1 has a v69 HTP: the other DSP generations and backends stay out.
                excludes += listOf(
                    "**/libQnnHtpV68*", "**/libQnnHtpV73*", "**/libQnnHtpV75*", "**/libQnnHtpV79*",
                    "**/libQnnDsp*", "**/libQnnGpu.so", "**/libQnnSaver.so", "**/libQnnCpu.so",
                )
                // The DSP loads the skeleton library from a file: the libraries are extracted on install.
                useLegacyPackaging = true
            }
        }
    }

    // ABIs are chosen per build with --split-per-abi: arm64 for the phone, x86_64 for the emulator.
    buildTypes {
        release {
            // Signed with the debug keys until a release keystore exists.
            signingConfig = signingConfigs.getByName("debug")
            // The demo ships without R8: the JNI libraries (ONNX Runtime, MediaPipe,
            // the speech plugins, Shizuku) have not been tried under it on the phone.
            // The keep rules in proguard-rules.pro are for the day it is turned on.
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }
}

// The unit tests take ONNX Runtime's desktop build instead of the Android one (same classes, Windows/Linux natives).
configurations.matching { it.name.endsWith("UnitTestRuntimeClasspath") }.configureEach {
    exclude(group = "com.microsoft.onnxruntime", module = "onnxruntime-android")
    exclude(group = "com.microsoft.onnxruntime", module = "onnxruntime-android-qnn")
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    val camerax = "1.4.2"
    implementation("androidx.camera:camera-core:$camerax")
    implementation("androidx.camera:camera-camera2:$camerax")
    implementation("androidx.camera:camera-lifecycle:$camerax")
    // 6DoF motion tracking, the passthrough texture and the hands' image (docs/SPATIAL.md).
    implementation("com.google.ar:core:1.54.0")
    implementation("androidx.webkit:webkit:1.13.0")
    implementation("androidx.core:core-ktx:1.16.0")
    // Hands: MediaPipe Tasks HandLandmarker (Apache-2.0).
    implementation("com.google.mediapipe:tasks-vision:0.10.26")
    // Wake word: the trained model runs on the CPU through ONNX Runtime.
    // The hand models (docs/HANDS.md section 20) run on it too; the NPU build takes its QNN build instead.
    if (orionQnn) {
        implementation("com.microsoft.onnxruntime:onnxruntime-android-qnn:1.22.0")
    } else {
        implementation("com.microsoft.onnxruntime:onnxruntime-android:1.22.0")
    }

    // Native app windows through the shell UID (M3b), Apache-2.0.
    implementation("dev.rikka.shizuku:api:13.1.5")
    implementation("dev.rikka.shizuku:provider:13.1.5")

    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
    // The hand models run in the JVM tests on the laptop's CPU (HandModelsJvmParityTest): ONNX Runtime's desktop
    // build, the same version and Java API as the APK's.
    testImplementation("com.microsoft.onnxruntime:onnxruntime:1.22.0")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("junit:junit:4.13.2")
}
