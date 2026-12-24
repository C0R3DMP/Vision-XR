package dev.orion.vision

/** Calibration and padding belong to the submitted frame, not the callback time. */
internal class HandSubmission(
    val geometry: DoubleArray,
    val lens: Map<String, Any?>?,
    val owner: CameraFrameOwner? = null,
) {
    companion object {
        fun take(gate: HandGraphGate, frames: MutableMap<Long, HandSubmission>, timestamp: Long): HandSubmission? {
            if (!gate.beginResult(timestamp)) return null
            return frames.remove(timestamp).also { if (it == null) gate.finish(timestamp) }
        }
    }
}
