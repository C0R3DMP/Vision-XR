package dev.orion.vision

/** Background selection only; camera acquisition for tracking is independent. */
enum class EnvironmentMode(val asset: String?) {
    CAMERA(null),
    HOME("environments/home.jpg"),
    BEACH("environments/beach.jpg");

    val showsCamera: Boolean get() = this == CAMERA

    // PoseStrip's existing 24-bit sequence: the high bit marks a Flutter
    // frame whose world layer excludes passthrough pixels. Older or invalid
    // frames are not composited in VR (including during a source switch).
    fun allowsUi(sequence: Long): Boolean =
        showsCamera || (sequence in 0L..0xffffffL && (sequence and 0x800000L) != 0L)

    companion object {
        /** Older Dart clients without this field keep the camera background. */
        fun parse(value: Any?): EnvironmentMode = when (value) {
            "home" -> HOME
            "beach" -> BEACH
            else -> CAMERA
        }
    }
}
