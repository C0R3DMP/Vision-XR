package dev.orion.vision

/**
 * Every rotation sensor sample of the last second or so (the game rotation
 * vector at up to 200 Hz, before HeadSensors' channel throttle), for the
 * native compositor: the device's rotation at any recent time,
 * interpolated, on the sensor's clock (elapsedRealtimeNanos).
 */
object GyroHistory {
    private const val N = 256
    private val t = LongArray(N)
    private val q = DoubleArray(N * 4)
    private var head = 0
    private var count = 0
    private var historyEpoch = 0L

    @Synchronized
    fun add(timestampNs: Long, values: FloatArray) {
        val x = values[0].toDouble()
        val y = values[1].toDouble()
        val z = values[2].toDouble()
        val w = if (values.size >= 4) values[3].toDouble() else {
            val s = 1 - x * x - y * y - z * z
            if (s > 0) Math.sqrt(s) else 0.0
        }
        t[head] = timestampNs
        q[head * 4] = x
        q[head * 4 + 1] = y
        q[head * 4 + 2] = z
        q[head * 4 + 3] = w
        head = (head + 1) % N
        if (count < N) count++
    }

    /** The newest sample's time, or 0. */
    @Synchronized
    fun newestNs(): Long = if (count == 0) 0L else t[(head - 1 + N) % N]

    @Synchronized
    fun size(): Int = count

    /**
     * The rotation matrix (row major, device to world, as
     * SensorManager.getRotationMatrixFromVector gives it) at [tNs], the
     * quaternion interpolated between the two samples around it (nlerp);
     * clamped to the oldest and newest. False when there are no samples.
     * With [extrapolateNs] > 0 the newest rotation is carried forward at the
     * newest two samples' angular rate (prediction to the display time).
     */
    @Synchronized
    fun matrixAt(tNs: Long, out: DoubleArray, extrapolateNs: Long = 0): Boolean {
        if (count == 0) return false
        val newest = (head - 1 + N) % N
        val oldest = (head - count + N) % N
        var qa = newest
        var qb = newest
        var f = 0.0
        if (tNs >= t[newest]) {
            if (extrapolateNs > 0 && count >= 2) {
                val prev = (newest - 1 + N) % N
                val span = (t[newest] - t[prev]).toDouble()
                if (span > 0) {
                    qa = prev
                    qb = newest
                    f = 1.0 + extrapolateNs / span
                }
            }
        } else if (tNs <= t[oldest]) {
            qa = oldest
            qb = oldest
        } else {
            var i = newest
            for (k in 0 until count - 1) {
                val j = (i - 1 + N) % N
                if (t[j] <= tNs) {
                    qa = j
                    qb = i
                    val span = (t[i] - t[j]).toDouble()
                    f = if (span > 0) (tNs - t[j]) / span else 0.0
                    break
                }
                i = j
            }
        }
        var x = q[qa * 4]
        var y = q[qa * 4 + 1]
        var z = q[qa * 4 + 2]
        var w = q[qa * 4 + 3]
        if (qb != qa) {
            var bx = q[qb * 4]
            var by = q[qb * 4 + 1]
            var bz = q[qb * 4 + 2]
            var bw = q[qb * 4 + 3]
            if (x * bx + y * by + z * bz + w * bw < 0) {
                bx = -bx; by = -by; bz = -bz; bw = -bw
            }
            x += (bx - x) * f
            y += (by - y) * f
            z += (bz - z) * f
            w += (bw - w) * f
            val n = Math.sqrt(x * x + y * y + z * z + w * w)
            if (n > 0) {
                x /= n; y /= n; z /= n; w /= n
            }
        }
        PoseMath.quatToMatrix(x, y, z, w, out)
        return true
    }

    /**
     * Resolve a source pose only while its timestamp is represented in this
     * history. The Flutter strip stores microseconds, so permit only its
     * rounding error (±500 ns) at either boundary, never a lost source.
     * Sampling and returning the generation happen under the same lock.
     */
    @Synchronized
    fun matrixAtSource(tNs: Long, out: DoubleArray): Long? {
        if (count == 0 || tNs <= 0L) return null
        val newest = t[(head - 1 + N) % N]
        val oldest = t[(head - count + N) % N]
        if ((tNs > newest && tNs - newest > 500L) ||
            (tNs < oldest && oldest - tNs > 500L)) return null
        if (!matrixAt(tNs, out) || !out.all { it.isFinite() }) return null
        return historyEpoch
    }

    @Synchronized
    fun epoch(): Long = historyEpoch

    @Synchronized
    fun clear() {
        historyEpoch++
        head = 0
        count = 0
    }
}
