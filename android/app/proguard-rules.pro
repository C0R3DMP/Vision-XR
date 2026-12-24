# ONNX Runtime looks its Java classes up by name from JNI; R8 must keep them
# Hand model classes are loaded through the native runtime.
-keep class ai.onnxruntime.** { *; }
# MediaPipe Tasks and its protos reach Java through JNI as well.
-keep class com.google.mediapipe.** { *; }
# The Shizuku binder interface.
-keep class dev.orion.vision.IOrionShell { *; }
-keep class dev.orion.vision.IOrionShell$* { *; }
-keep class dev.orion.vision.OrionShellService { *; }
-keep class rikka.shizuku.** { *; }
-dontwarn ai.onnxruntime.**
-dontwarn com.google.mediapipe.**
