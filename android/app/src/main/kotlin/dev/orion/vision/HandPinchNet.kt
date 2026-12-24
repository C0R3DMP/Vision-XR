package dev.orion.vision

/**
 * The pinch classifier's input and output:
 * the Kotlin port of the release's `codecs/pinch_features.py` (`features`, `prob_presses`) and of the 10 to 30 Hz
 * interpolation of `pinch_v4.py`. Pure Kotlin (no Android types) so the JVM tests run it against the Python
 * reference (HandPinchParityTest, fixtures from tools/hand_models/export_fixtures.py).
 *
 * The models were trained at 30 Hz; the phone measures hands at 11 to 30 Hz. Each measurement is therefore turned
 * into the 30 Hz grid samples since the last one, the landmarks interpolated linearly between the two measurements
 * (causal: a grid time is emitted only once a measurement at or after it came).
 */
object PinchFeatures {
    const val NF = 90
    private const val TH = 4
    private val SEL = intArrayOf(3, 4, 6, 7, 8, 12, 16, 20)
    private val OTHER = intArrayOf(8, 12, 7, 6)

    /**
     * One row of `features()`: [p2] 21 x 2 image px, [p3] 21 x 3 the hand in 3D (any units, any origin), [w] and
     * [h] the picture's size, [prev] the previous row's (d3 thumb-index, d2 thumb-index) or null at a sequence's
     * start, [pres] the presence. Writes 90 values to [out] and returns this row's (d3, d2) for the next.
     */
    fun row(p2: DoubleArray, p3: DoubleArray, w: Double, h: Double, prev: DoubleArray?, out: FloatArray, pres: Double = 1.0): DoubleArray {
        // 3D: wrist-relative, over the wrist to middle knuckle length.
        val s3 = dist3(p3, 9, p3, 0) + 1e-6
        val q = DoubleArray(63)
        for (j in 0 until 21) for (c in 0 until 3) q[j * 3 + c] = (p3[j * 3 + c] - p3[c]) / s3
        // Palm frame: y to the middle knuckle, n the palm's normal, x = y x n.
        var yx = q[27] - q[0]; var yy = q[28] - q[1]; var yz = q[29] - q[2]
        val yl = Math.sqrt(yx * yx + yy * yy + yz * yz) + 1e-9
        yx /= yl; yy /= yl; yz /= yl
        val ax = q[15] - q[0]; val ay = q[16] - q[1]; val az = q[17] - q[2]
        val bx = q[51] - q[0]; val by = q[52] - q[1]; val bz = q[53] - q[2]
        var nx = ay * bz - az * by; var ny = az * bx - ax * bz; var nz = ax * by - ay * bx
        val nl = Math.sqrt(nx * nx + ny * ny + nz * nz) + 1e-9
        nx /= nl; ny /= nl; nz /= nl
        val xx = yy * nz - yz * ny; val xy = yz * nx - yx * nz; val xz = yx * ny - yy * nx
        for (k in 1 until 21) {
            val vx = q[k * 3]; val vy = q[k * 3 + 1]; val vz = q[k * 3 + 2]
            val o = (k - 1) * 3
            out[o] = clip(xx * vx + xy * vy + xz * vz, -4.0, 4.0)
            out[o + 1] = clip(yx * vx + yy * vy + yz * vz, -4.0, 4.0)
            out[o + 2] = clip(nx * vx + ny * vy + nz * vz, -4.0, 4.0)
        }
        // 2D: wrist-relative over the image palm length.
        val s2 = Math.hypot(p2[18] - p2[0], p2[19] - p2[1]) + 1e-6
        for ((i, j) in SEL.withIndex()) {
            out[60 + i * 2] = clip((p2[j * 2] - p2[0]) / s2, -4.0, 4.0)
            out[60 + i * 2 + 1] = clip((p2[j * 2 + 1] - p2[1]) / s2, -4.0, 4.0)
        }
        var d30 = 0.0
        var d20 = 0.0
        for ((i, j) in OTHER.withIndex()) {
            val d3 = Math.sqrt(sq(q[TH * 3] - q[j * 3]) + sq(q[TH * 3 + 1] - q[j * 3 + 1]) + sq(q[TH * 3 + 2] - q[j * 3 + 2]))
            val d2 = Math.hypot((p2[TH * 2] - p2[j * 2]) / s2, (p2[TH * 2 + 1] - p2[j * 2 + 1]) / s2)
            out[76 + i] = clip(d3, 0.0, 4.0)
            out[80 + i] = clip(d2, 0.0, 4.0)
            if (i == 0) { d30 = d3; d20 = d2 }
        }
        out[84] = nz.toFloat()
        out[85] = Math.log(s2 / h + 1e-3).toFloat()
        var inside = 0
        for (j in 0 until 21) {
            val x = p2[j * 2]; val y = p2[j * 2 + 1]
            if (x >= 0 && x < w && y >= 0 && y < h) inside++
        }
        out[86] = (inside / 21.0).toFloat()
        out[87] = pres.toFloat()
        out[88] = if (prev == null) 0f else clip(d30 - prev[0], -1.0, 1.0)
        out[89] = if (prev == null) 0f else clip(d20 - prev[1], -1.0, 1.0)
        for (v in out) if (!v.isFinite()) { out.fill(0f); break }
        return doubleArrayOf(d30, d20)
    }

    private fun clip(v: Double, lo: Double, hi: Double): Float = (if (v < lo) lo else if (v > hi) hi else v).toFloat()
    private fun sq(v: Double) = v * v
    private fun dist3(a: DoubleArray, i: Int, b: DoubleArray, j: Int) =
        Math.sqrt(sq(a[i * 3] - b[j * 3]) + sq(a[i * 3 + 1] - b[j * 3 + 1]) + sq(a[i * 3 + 2] - b[j * 3 + 2]))
}

/** Measurements at any rate to the 30 Hz grid, linear in between (pinch_v4.py `up30`, causal). */
class Resampler30(private val gapMs: Double = 250.0) {
    class Sample(val tMs: Double, val p2: DoubleArray, val p3: DoubleArray)

    private var t0 = 0.0
    private var k = -1L
    private var last: Sample? = null

    /** True when the last call started a new sequence (first sample, or after a gap). */
    var restarted = false
        private set

    fun reset() {
        last = null
        k = -1
    }

    /** The grid samples this measurement completes (none, one or several), oldest first. */
    fun push(s: Sample): List<Sample> {
        val prev = last
        restarted = false
        if (prev == null || s.tMs - prev.tMs > gapMs || s.tMs <= prev.tMs) {
            if (prev != null && s.tMs <= prev.tMs) {
                // A repeated time (the same frame twice): nothing new.
                if (s.tMs == prev.tMs) return emptyList()
            }
            last = s
            t0 = s.tMs
            k = 0
            restarted = true
            return listOf(Sample(s.tMs, s.p2.copyOf(), s.p3.copyOf()))
        }
        val out = ArrayList<Sample>()
        while (true) {
            val g = t0 + (k + 1) * DT
            if (g > s.tMs + 1e-9 * DT) break
            k++
            val w = (g - prev.tMs) / (s.tMs - prev.tMs)
            out.add(Sample(g, lerp(prev.p2, s.p2, w), lerp(prev.p3, s.p3, w)))
        }
        last = s
        return out
    }

    private fun lerp(a: DoubleArray, b: DoubleArray, w: Double) = DoubleArray(a.size) { a[it] + (b[it] - a[it]) * w }

    companion object {
        const val DT = 1000.0 / 30.0
    }
}

/** `prob_presses`: a press when p rises over [on] after the fingers were seen open (p under [off]) for [armMs]. */
class PinchHysteresis(var on: Double, var off: Double, var armMs: Double = 90.0) {
    /** The trained press threshold ([on] is it moved by the sensitivity). */
    var baseOn = on

    var pressed = false
        private set
    private var openSince: Double? = null
    private var armed = false

    fun reset() {
        pressed = false
        armed = false
        openSince = null
    }

    /** One grid row; true when it presses. */
    fun step(p: Double, tMs: Double): Boolean {
        if (!pressed) {
            if (p < off) {
                if (openSince == null) openSince = tMs
                if (tMs - openSince!! >= armMs) armed = true
            } else {
                openSince = null
            }
            if (armed && p > on) {
                pressed = true
                armed = false
                return true
            }
        } else if (p < off) {
            pressed = false
            openSince = tMs
        }
        return false
    }
}

/**
 * One hand's pinch classifier: the 30 Hz grid, its features, the TCN over the last frames and the hysteresis.
 * [infer] runs the model on [n] normalised rows (n x 90, oldest first) and returns its contact logits per row
 * (null on failure). The receptive field is 15 frames, so a window of 15 + new rows gives every new row exactly the
 * output the whole sequence would.
 */
class PinchTrack(
    private val mu: FloatArray,
    private val sd: FloatArray,
    val hysteresis: PinchHysteresis,
    private val infer: (rows: FloatArray, n: Int) -> FloatArray?,
) {
    private val resampler = Resampler30()
    private val ring = ArrayDeque<FloatArray>()
    private var prev: DoubleArray? = null
    private val row = FloatArray(PinchFeatures.NF)

    /** The newest probability, and whether this measurement pressed or released. */
    var p = 0.0
        private set
    var peak = 0.0
        private set
    var pressedNow = false
        private set
    var releasedNow = false
        private set
    var lastFailed = false
        private set

    /** Set on the measurement where a rise that did not press fell back under off: its highest probability. */
    var nearMiss: Double? = null
        private set

    fun reset() {
        resampler.reset()
        ring.clear()
        prev = null
        hysteresis.reset()
        p = 0.0
        peak = 0.0
    }

    /** One measurement: [p2] image px (42), [p3] 3D (63), the picture [w] x [h], time ms. */
    fun push(tMs: Double, p2: DoubleArray, p3: DoubleArray, w: Double, h: Double): Boolean {
        pressedNow = false
        releasedNow = false
        lastFailed = false
        nearMiss = null
        val grid = resampler.push(Resampler30.Sample(tMs, p2, p3))
        if (resampler.restarted) {
            ring.clear()
            prev = null
            hysteresis.reset()
        }
        if (grid.isEmpty()) return false
        for (g in grid) {
            prev = PinchFeatures.row(g.p2, g.p3, w, h, prev, row)
            val n = FloatArray(PinchFeatures.NF) { (row[it] - mu[it]) / sd[it] }
            ring.addLast(n)
            while (ring.size > MAX) ring.removeFirst()
        }
        val nNew = minOf(grid.size, ring.size)
        val win = minOf(ring.size, RF + nNew)
        val flat = FloatArray(win * PinchFeatures.NF)
        val start = ring.size - win
        for (i in 0 until win) System.arraycopy(ring.elementAt(start + i), 0, flat, i * PinchFeatures.NF, PinchFeatures.NF)
        val logits = infer(flat, win)
        if (logits == null || logits.size < win) {
            lastFailed = true
            return false
        }
        val wasDown = hysteresis.pressed
        for (i in 0 until nNew) {
            val r = win - nNew + i
            val pi = 1.0 / (1.0 + Math.exp(-logits[r].toDouble()))
            if (hysteresis.step(pi, grid[grid.size - nNew + i].tMs)) pressedNow = true
            p = pi
            if (pi > peak) peak = pi
        }
        if (wasDown && !hysteresis.pressed) releasedNow = true
        if (!hysteresis.pressed && p < hysteresis.off) {
            if (!wasDown && !pressedNow && peak >= maxOf(hysteresis.off + 0.15, hysteresis.on - 0.3) && peak < hysteresis.on) nearMiss = peak
            peak = 0.0
        }
        return true
    }

    companion object {
        const val RF = 15
        const val MAX = 24
    }
}
