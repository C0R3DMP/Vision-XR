package dev.orion.vision

/** Immutable source pose owned by the successfully decoded Flutter texture. GL-thread only. */
internal class UiSourcePose {
    private val sensor = DoubleArray(9)
    private val sourceHead = DoubleArray(9)
    private var epoch: Long? = null
    private var rotation = 0
    private var roll = 0.0

    fun clear() { epoch = null }

    fun capture(timestampNs: Long, displayRotation: Int, rollSign: Double): Boolean {
        clear()
        if (!rollSign.isFinite()) return false
        val e = GyroHistory.matrixAtSource(timestampNs, sensor) ?: return false
        PoseMath.headFromSensor(sensor, displayRotation, rollSign, sourceHead)
        if (!sourceHead.all { it.isFinite() }) return false
        rotation = displayRotation
        roll = rollSign
        epoch = e
        return true
    }

    /** Invalid world rays must not sample the texture at a fabricated orientation. */
    fun warp(nowHead: DoubleArray, displayRotation: Int, rollSign: Double, out: DoubleArray): Boolean {
        val e = epoch
        if (e != null && e == GyroHistory.epoch() && rotation == displayRotation && roll == rollSign) {
            PoseMath.source(sourceHead, nowHead, out)
            if (e == GyroHistory.epoch() && out.all { it.isFinite() }) return true
        }
        clear()
        out.fill(0.0)
        return false
    }
}

/** Do not leave unsupported sensors or persistent invalid strips in a black native view. */
internal class UiPoseWatchdog {
    private var unavailableSince: Long? = null

    fun reset() { unavailableSince = null }

    fun expired(nowMs: Long, available: Boolean): Boolean {
        if (available) {
            reset()
            return false
        }
        val since = unavailableSince
        if (since == null || nowMs < since) {
            unavailableSince = nowMs
            return false
        }
        return nowMs - since >= 3_000L
    }
}
