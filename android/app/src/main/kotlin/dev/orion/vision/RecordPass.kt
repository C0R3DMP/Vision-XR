package dev.orion.vision

/**
 * The screen recording drawn by the native compositor: what the compositor
 * needs from the recording, and the small pure parts of the record pass
 * (geometry, pacing, the rate step), kept here so the JVM tests reach them.
 */
interface RecordTarget {
    /** The recording's zero (System.nanoTime, the clock of Choreographer's frame times and of the sound). */
    val t0Ns: Long

    /** The frame rate asked for (60). */
    val targetFps: Int

    /** Frames handed to the encoder and not yet out of it. */
    fun backlog(): Int

    /** False once the recording stops (frames after the stop are not drawn). */
    fun accepts(frameNs: Long): Boolean

    /** A frame went into the encoder's Surface with this presentation time. */
    fun submitted(ptsUs: Long, submitNs: Long)

    /** A frame was left out: [why] "backlog" (the encoder is behind) or "late" (times not increasing). */
    fun dropped(why: String)

    /** The compositor let go of the encoder's Surface for good (it left or failed); called on its GL thread after the EGL surface is gone. */
    fun lost(reason: String)
}

/**
 * The centre view's geometry from Dart (CentreEyeScene, logical px): the
 * 16:9 frame cut from the camera at its true field of view, its axis, the
 * camera's rectangle in it, and what the eyes' layers need to be read from
 * the centre: the lens distance and the head-locked layer's shift toward the
 * nose (left eye; the right one is its mirror).
 */
class RecordGeometry(
    val frameW: Float,
    val frameH: Float,
    val axisX: Float,
    val axisY: Float,
    val camRect: FloatArray,
    val interLensM: Float,
    val noseTan: Float,
) {
    /**
     * The horizontal shift, eye px, between where the centre eye and eye
     * [left] see a point [distanceM] ahead: the eye sits half the lens
     * distance to the side, so a point straight ahead lands right of the
     * left eye's axis and left of the right one's.
     */
    fun worldShiftPx(focal: Float, distanceM: Float, left: Boolean): Float {
        val d = if (distanceM > 0.1f) distanceM else 1.2f
        val s = focal * interLensM / 2f / d
        return if (left) s else -s
    }

    /** The head-locked layer's shift (its nose shift, eye px) of eye [left]. */
    fun hudShiftPx(focal: Float, left: Boolean): Float = if (left) focal * noseTan else -focal * noseTan

    /**
     * A head-locked box of the left eye (l, t, r, b, its head-locked layer's
     * px) in the centre frame's px: the same directions, without the nose
     * shift.
     */
    fun hudBoxToFrame(box: FloatArray, at: Int, eyeAxisX: Float, eyeAxisY: Float, focal: Float): FloatArray {
        val s = hudShiftPx(focal, true)
        return floatArrayOf(
            fromEye(box[at], eyeAxisX, axisX, s), axisY + (box[at + 1] - eyeAxisY),
            fromEye(box[at + 2], eyeAxisX, axisX, s), axisY + (box[at + 3] - eyeAxisY),
        )
    }

    companion object {
        /**
         * The HUD's magnification in the video (the shader's magnify(),
         * REC_MAIN, mirrored for the tests): each box (l, t, r, b, frame px)
         * is shown [k] times bigger about its centre. Every layer is read
         * through this one map (camera, hands, windows, bars, pointer), so a
         * fingertip on a button stays on it. Inside the box grown by k the
         * picture is a plain zoom; around it the zoom falls off smoothly to
         * none over [fall] px (smoothstep, per axis), and the map never
         * folds: along each axis its slope stays at least 1/k.
         */
        fun magnify(x: Float, y: Float, boxes: FloatArray, n: Int, k: Float, fall: Float, out: FloatArray) {
            var dx = 0f
            var dy = 0f
            if (k > 1.001f) {
                val c = 1f - 1f / k
                for (i in 0 until n) {
                    val o = i * 4
                    val cx = (boxes[o] + boxes[o + 2]) / 2
                    val cy = (boxes[o + 1] + boxes[o + 3]) / 2
                    val px = (boxes[o + 2] - boxes[o]) / 2 * k
                    val py = (boxes[o + 3] - boxes[o + 1]) / 2 * k
                    val wx = 1f - smooth(px, px + fall, Math.abs(x - cx))
                    val wy = 1f - smooth(py, py + fall, Math.abs(y - cy))
                    val w = wx * wy
                    dx += (x - cx) * c * w
                    dy += (y - cy) * c * w
                }
            }
            out[0] = x - dx
            out[1] = y - dy
        }

        private fun smooth(e0: Float, e1: Float, v: Float): Float {
            val t = ((v - e0) / (e1 - e0)).coerceIn(0f, 1f)
            return t * t * (3 - 2 * t)
        }

        /** The video's margin above the top group and below the bottom one (a share of the frame's height). */
        const val FRAME_MARGIN = 0.035f

        /**
         * Where a head-locked group (l, t, r, b at [at] of [src], frame px)
         * goes in the framed video (2026-11-18): [k] times its size, its
         * centre kept across (inside the frame), its top [FRAME_MARGIN] of
         * the height under the frame's top edge when it is in the upper half,
         * else its bottom as far above the bottom edge. So the top bar and
         * the toolbar with the capsule sit in clean
         * margins whatever the wearer's field of view puts behind them.
         */
        fun framedBox(src: FloatArray, at: Int, k: Float, frameW: Float, frameH: Float, out: FloatArray, outAt: Int) {
            val w = (src[at + 2] - src[at]) * k
            val h = (src[at + 3] - src[at + 1]) * k
            val m = frameH * FRAME_MARGIN
            val cx0 = (src[at] + src[at + 2]) / 2
            val cx = if (w + 2 * m >= frameW) frameW / 2 else cx0.coerceIn(w / 2 + m, frameW - w / 2 - m)
            val upper = (src[at + 1] + src[at + 3]) / 2 < frameH / 2
            val t = if (upper) m else frameH - m - h
            out[outAt] = cx - w / 2
            out[outAt + 1] = t
            out[outAt + 2] = cx + w / 2
            out[outAt + 3] = t + h
        }

        /**
         * The sharp HUD (2026-11-19): the group at [at] of [sharp] (l, t, r, b
         * in Flutter's surface px, the record HUD strip) checked against the
         * group's box [mag] at [o] (centre-frame px) shown [k] times bigger at
         * [vid] video px a frame px: its (x0, y0, width, height), the size in
         * whole px, or null when there is none or its size is not the one the
         * margin expects (within a quarter, so "Phone hot" in the headset's
         * pill, which the strip leaves out, does not throw the group back to
         * the filtered read; the box then takes the strip's own size).
         */
        fun sharpBox(sharp: FloatArray?, at: Int, mag: FloatArray, o: Int, k: Float, vid: Float): FloatArray? {
            if (sharp == null || at + 4 > sharp.size) return null
            val x0 = sharp[at]
            val y0 = sharp[at + 1]
            if (x0 < 0f || y0 < 0f) return null
            val w = Math.floor((sharp[at + 2] - x0 + 0.5f).toDouble()).toFloat()
            val h = Math.floor((sharp[at + 3] - y0 + 0.5f).toDouble()).toFloat()
            if (w < 4f || h < 4f) return null
            val w0 = (mag[o + 2] - mag[o]) * k * vid
            val h0 = (mag[o + 3] - mag[o + 1]) * k * vid
            if (Math.abs(w - w0) > 0.25f * w0 + 3f || Math.abs(h - h0) > 0.25f * h0 + 3f) return null
            return floatArrayOf(x0, y0, w, h)
        }

        /**
         * The margin box at [o] of [dst] (frame px) given the strip's size
         * [w] x [h] (video px) and put on whole video px: an upper group keeps
         * its top edge, a lower one its bottom edge, both their centre across.
         * Writes the box's video px origin to [out] at [outAt] + 2.
         */
        fun snapDst(dst: FloatArray, o: Int, w: Float, h: Float, vid: Float, videoH: Float, out: FloatArray, outAt: Int) {
            val cx = (dst[o] + dst[o + 2]) / 2 * vid
            val upper = (dst[o + 1] + dst[o + 3]) / 2 * vid < videoH / 2
            val x0 = Math.round(cx - w / 2).toFloat()
            val y0 = if (upper) Math.round(dst[o + 1] * vid).toFloat() else Math.round(dst[o + 3] * vid - h).toFloat()
            // Just under the last px, so the box's right and bottom edges
            // never take one px more than the strip holds.
            dst[o] = x0 / vid
            dst[o + 1] = y0 / vid
            dst[o + 2] = (x0 + w - 0.01f) / vid
            dst[o + 3] = (y0 + h - 0.01f) / vid
            out[outAt + 2] = x0
            out[outAt + 3] = y0
        }

        /** How much bigger the group at [b] is drawn than its head-locked box, along [axis] (0 x, 1 y). */
        fun groupScale(mag: FloatArray, dst: FloatArray, b: Int, axis: Int, fallback: Float): Float {
            val mw = mag[b + 2 + axis] - mag[b + axis]
            return if (mw > 0f) (dst[b + 2 + axis] - dst[b + axis]) / mw else fallback
        }

        /** A centre-frame px from an eye px of the same direction ([shift] the eye's shift for that depth). */
        fun fromEye(eyePx: Float, eyeAxis: Float, centreAxis: Float, shift: Float): Float = centreAxis + (eyePx - eyeAxis - shift)

        /** The eye px (x) the centre-frame px [x] reads in an eye with [eyeAxis] and [shift]. */
        fun toEye(x: Float, centreAxis: Float, eyeAxis: Float, shift: Float): Float = eyeAxis + (x - centreAxis) + shift
    }
}

/**
 * Which display frames go into the video: every one whose vsync time is at
 * least one slot of the recording's rate after the last one kept (a 1 ms
 * tolerance for vsync jitter), so the video has the frames' real times and
 * never more than [fps] a second whatever the display's rate.
 */
class RecordPacer {
    var fps = 60
    private var lastNs = Long.MIN_VALUE

    fun offer(frameNs: Long): Boolean {
        val slot = 1_000_000_000L / fps.coerceIn(1, 240)
        if (lastNs != Long.MIN_VALUE && frameNs - lastNs < slot - 1_500_000L) return false
        lastNs = frameNs
        return true
    }

    fun reset() {
        lastNs = Long.MIN_VALUE
    }
}

/**
 * When each frame of the file is written (2026-11-19, "the recording that
 * holds"). The file's frames sit on a constant grid of [fps] chosen at the
 * start and never changed (slot k at k / fps s after the recording's zero,
 * every slot once, in order). Each display frame the compositor asks
 * [plan]: which slots to write now and whether the last of them is a new
 * picture.
 *
 * - A display frame whose slot is written already writes nothing (at 30 fps
 *   on a 60 Hz display every second frame; the record pass is not drawn).
 * - The next slot gets a new picture.
 * - Slots the display skipped (a long frame, a stall) are owed: they are
 *   written with the picture before, oldest first, at most [maxPerFrame]
 *   writes in one display frame, so a stall is caught up over the next
 *   frames instead of in one burst. The last write of a frame is a new
 *   picture when its slot is at most [shiftSlots] before the frame's own
 *   (50 ms or less, under what lip sync shows), so a file that runs a little
 *   behind still gets new pictures instead of a frozen one.
 * - Nothing more is written once [maxInFlight] frames are inside the encoder (its
 *   input Surface would make the next write wait, and the compositor's
 *   thread is the wearer's frame): the slot stays owed and is written on a
 *   later frame. The phone's file of 2026-11-18 showed why: up to seven
 *   writes in one display frame and a rule that left frames out at a depth
 *   the encoder's own 55 ms latency reaches at 60 fps; the compositor's
 *   thread waited 20 to 90 ms in the encoder Surface's buffer queue, and
 *   9560 of the 13878 frames were repeats.
 * - Only when the file falls more than [giveUpMs] behind real time (the
 *   encoder cannot keep the rate at all) are owed slots given up, counted as
 *   [leftOut]; the file's times stay on the grid either way.
 */
class RecordSchedule(val fps: Int, val maxInFlight: Int = 4, val maxPerFrame: Int = 2, val giveUpMs: Int = 1000) {
    /** The last slot written (-1: none yet). */
    var last = -1L
        private set
    /** Slots given up (the file shows the picture before for longer there). */
    var leftOut = 0L
        private set
    // The display frame that fed the last new picture: its time and slot.
    private var refPtsNs = -1L
    private var refSlot = -1L

    /**
     * The slot of a display frame at [ptsNs]: counted from the frame that
     * fed the last new picture, a frame less than three quarters of a slot
     * after it counting as the same slot. Rounding the clock alone let vsync
     * jitter near a slot's edge decide which display frame fed a slot (new
     * pictures 16.7, 33 or 50 ms apart at 30 fps on 60 Hz: judder on a
     * pan). Held to the clock: more than a slot away from it, the clock's
     * slot is taken.
     */
    fun slotFor(ptsNs: Long): Long {
        val abs = slotOf(ptsNs)
        if (refPtsNs < 0) return abs
        val n = Math.floor((ptsNs - refPtsNs).toDouble() * fps / 1e9 + 0.25).toLong()
        val cur = refSlot + n
        return if (Math.abs(cur - abs) > 1) abs else cur
    }

    /** How many slots early a new picture may be written (50 ms at most, at least one slot). */
    val shiftSlots = maxOf(1, fps / 20)
    private var planFresh = false

    /** Display frames that wrote nothing because the encoder was full. */
    var deferred = 0L
        private set
    var fresh = 0L
        private set
    var repeats = 0L
        private set

    fun slotOf(ptsNs: Long): Long = Math.round(ptsNs.toDouble() * fps / 1e9)

    fun ptsUs(slot: Long): Long = slot * 1_000_000L / fps

    /** How far the file is behind the display frame at [ptsNs], ms (0: in step). */
    fun lagMs(ptsNs: Long): Double = if (last < 0) 0.0 else maxOf(0.0, (slotFor(ptsNs) - 1 - last) * 1000.0 / fps)

    /**
     * The writes for a display frame at [ptsNs] (ns after the recording's
     * zero) with [inFlight] frames inside the encoder: the slots, oldest
     * first, into [out]; returns how many. When [freshLast] says so the last
     * one is a new picture, the others repeat the picture before.
     */
    fun plan(ptsNs: Long, inFlight: Int, out: LongArray): Int {
        val cur = slotFor(ptsNs)
        planFresh = false
        if (cur <= last) return 0
        if (last < 0) {
            if (inFlight >= maxInFlight) {
                deferred++
                return 0
            }
            out[0] = cur
            planFresh = true
            refPtsNs = ptsNs
            refSlot = cur
            return 1
        }
        // Behind by more than the give-up time: the owed slots up to the
        // last [giveUpMs] are given up (counted), the rest caught up.
        val keep = giveUpMs.toLong() * fps / 1000
        if (cur - 1 - last > keep) {
            val skip = cur - 1 - last - keep
            leftOut += skip
            last += skip
        }
        val room = minOf(maxPerFrame, maxInFlight - inFlight)
        if (room <= 0) {
            deferred++
            return 0
        }
        var n = 0
        var s = last + 1
        while (n < room && s <= cur) {
            out[n++] = s
            s++
        }
        planFresh = n > 0 && cur - out[n - 1] <= shiftSlots
        if (planFresh) {
            refPtsNs = ptsNs
            refSlot = cur
        }
        return n
    }

    /**
     * Whether the last slot of the last [plan] is a new picture: the display
     * frame's own slot, or one at most [shiftSlots] before it.
     */
    @Suppress("UNUSED_PARAMETER")
    fun freshLast(ptsNs: Long, out: LongArray, n: Int): Boolean = n > 0 && planFresh

    /** The slot was written ([isFresh]: a new picture). */
    fun wrote(slot: Long, isFresh: Boolean) {
        if (slot > last) last = slot
        if (isFresh) fresh++ else repeats++
    }
}
