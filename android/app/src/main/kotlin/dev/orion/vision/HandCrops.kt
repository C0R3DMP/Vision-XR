package dev.orion.vision

/**
 * Pre- and post-processing of the hand models: the Kotlin port of the release's
 * `codecs/landmarks.py`, `codecs/prior.py` and `codecs/detector.py`. Pure Kotlin on ARGB int pixels so the JVM tests
 * check it against the Python reference (HandCropsParityTest).
 *
 * Pictures: [Picture] is the hand model's input bitmap's pixels and how the camera picture lies in it (the input
 * is the picture scaled by `scale` and padded by `padL`, `padT`; HandsModule's geometry). Every region and point here
 * is in camera picture px.
 */
object HandCrops {
    class Picture(val px: IntArray, val width: Int, val height: Int, val scale: Double = 1.0, val padL: Double = 0.0, val padT: Double = 0.0) {
        /** The camera picture's size in its own px. */
        val picW: Double get() = (width - 2 * padL) / scale
        val picH: Double get() = (height - 2 * padT) / scale
    }

    /** The upright square region of 21 points (42 values, px) times [scale]: centre x, y and side. */
    fun region(pts: DoubleArray, scale: Double): DoubleArray {
        var x0 = Double.MAX_VALUE; var y0 = Double.MAX_VALUE; var x1 = -Double.MAX_VALUE; var y1 = -Double.MAX_VALUE
        for (j in 0 until pts.size / 2) {
            x0 = minOf(x0, pts[j * 2]); x1 = maxOf(x1, pts[j * 2])
            y0 = minOf(y0, pts[j * 2 + 1]); y1 = maxOf(y1, pts[j * 2 + 1])
        }
        return doubleArrayOf((x0 + x1) / 2, (y0 + y1) / 2, maxOf(x1 - x0, y1 - y0) * scale)
    }

    /** The affine picture px -> crop px of a square region ([cx], [cy], [side]) at [out] px: (k, tx, ty). */
    fun affine(cx: Double, cy: Double, side: Double, out: Int): DoubleArray {
        val k = out / side
        return doubleArrayOf(k, out / 2.0 - k * cx, out / 2.0 - k * cy)
    }

    /**
     * cv2.warpAffine (bilinear, black past the picture) of the region's crop, rounded to 8 bits as the reference
     * does, as R, G, B planes (out x out each).
     */
    fun crop(pic: Picture, m: DoubleArray, out: Int, rgb: Array<FloatArray>) {
        val k = m[0]
        for (v in 0 until out) {
            for (u in 0 until out) {
                // Crop px -> picture px -> input px.
                val px = (u - m[1]) / k
                val py = (v - m[2]) / k
                val ix = px * pic.scale + pic.padL
                val iy = py * pic.scale + pic.padT
                sample(pic, ix, iy, rgb, v * out + u)
            }
        }
    }

    private fun sample(pic: Picture, x: Double, y: Double, rgb: Array<FloatArray>, at: Int) {
        val x0 = Math.floor(x).toInt()
        val y0 = Math.floor(y).toInt()
        val fx = x - x0
        val fy = y - y0
        var r = 0.0; var g = 0.0; var b = 0.0
        for (dy in 0..1) {
            val yy = y0 + dy
            val wy = if (dy == 0) 1 - fy else fy
            if (yy < 0 || yy >= pic.height || wy == 0.0) continue
            for (dx in 0..1) {
                val xx = x0 + dx
                val wx = if (dx == 0) 1 - fx else fx
                if (xx < 0 || xx >= pic.width || wx == 0.0) continue
                val c = pic.px[yy * pic.width + xx]
                val w = wx * wy
                r += ((c shr 16) and 255) * w
                g += ((c shr 8) and 255) * w
                b += (c and 255) * w
            }
        }
        rgb[0][at] = Math.round(r).toFloat()
        rgb[1][at] = Math.round(g).toFloat()
        rgb[2][at] = Math.round(b).toFloat()
    }

    /** lm-mp2's input: 224 x 224 RGB 0..1, NCHW. */
    fun mp2Input(pic: Picture, m: DoubleArray): FloatArray {
        val n = 224 * 224
        val rgb = Array(3) { FloatArray(n) }
        crop(pic, m, 224, rgb)
        val x = FloatArray(3 * n)
        for (c in 0 until 3) for (i in 0 until n) x[c * n + i] = rgb[c][i] / 255f
        return x
    }

    /** lm-r2's input: 256 x 256 RGB, (x - mean) / std, NCHW. */
    fun r2Input(pic: Picture, m: DoubleArray): FloatArray {
        val n = 256 * 256
        val rgb = Array(3) { FloatArray(n) }
        crop(pic, m, 256, rgb)
        val mean = floatArrayOf(123.675f, 116.28f, 103.53f)
        val std = floatArrayOf(58.395f, 57.12f, 57.375f)
        val x = FloatArray(3 * n)
        for (c in 0 until 3) for (i in 0 until n) x[c * n + i] = (rgb[c][i] - mean[c]) / std[c]
        return x
    }

    /** Crop px back to picture px for 21 points (x, y, ... stride [stride]): 42 values. */
    fun back(pts: FloatArray, stride: Int, m: DoubleArray): DoubleArray =
        DoubleArray(42) { i -> (pts[(i / 2) * stride + (i % 2)] - m[1 + i % 2]) / m[0] }

    /** lm-r2's SimCC outputs (21 x 512 each) to crop px (argmax / 2) and the per-joint confidence. */
    fun simcc(sx: FloatArray, sy: FloatArray, bins: Int = 512): Pair<FloatArray, FloatArray> {
        val pts = FloatArray(42)
        val conf = FloatArray(21)
        for (j in 0 until 21) {
            var bx = 0; var by = 0
            for (i in 1 until bins) {
                if (sx[j * bins + i] > sx[j * bins + bx]) bx = i
                if (sy[j * bins + i] > sy[j * bins + by]) by = i
            }
            pts[j * 2] = bx / 2f
            pts[j * 2 + 1] = by / 2f
            conf[j] = minOf(sx[j * bins + bx], sy[j * bins + by])
        }
        return Pair(pts, conf)
    }

    /**
     * `hand_3d`: camera-frame joints (metres) from the image points [pts] (42 px), the root-relative depth [depthM]
     * (21) and the picture's lens; the hand's distance from its image palm length (wrist to middle knuckle = [palmM]).
     */
    fun hand3d(pts: DoubleArray, depthM: FloatArray, fx: Double, fy: Double, cx: Double, cy: Double, palmM: Double = 0.095): DoubleArray {
        val palmPx = Math.hypot(pts[0] - pts[18], pts[1] - pts[19]) + 1e-6
        val z0 = fx * palmM / palmPx
        val out = DoubleArray(63)
        for (j in 0 until 21) {
            val z = z0 + depthM[j]
            out[j * 3] = (pts[j * 2] - cx) / fx * z
            out[j * 3 + 1] = (pts[j * 2 + 1] - cy) / fy * z
            out[j * 3 + 2] = z
        }
        return out
    }

    // ------------------------------------------------------------------ the mask's crop and prior

    val BONES = arrayOf(
        intArrayOf(0, 1), intArrayOf(1, 2), intArrayOf(2, 3), intArrayOf(3, 4), intArrayOf(0, 5), intArrayOf(5, 6), intArrayOf(6, 7),
        intArrayOf(7, 8), intArrayOf(5, 9), intArrayOf(9, 10), intArrayOf(10, 11), intArrayOf(11, 12), intArrayOf(9, 13), intArrayOf(13, 14),
        intArrayOf(14, 15), intArrayOf(15, 16), intArrayOf(13, 17), intArrayOf(0, 17), intArrayOf(17, 18), intArrayOf(18, 19), intArrayOf(19, 20),
        intArrayOf(0, 9), intArrayOf(0, 13),
    )
    private val PALM = intArrayOf(0, 1, 5, 9, 13, 17)

    /**
     * `prior()`: the capsule hand from 21 points in crop px (42), 0 or 1 per px of a [size] square: each bone a line
     * 0.22 palm lengths thick with round ends (cv2.line), the palm polygon filled.
     */
    fun prior(kp: DoubleArray, size: Int = 128): FloatArray {
        val m = FloatArray(size * size)
        val hs = Math.hypot(kp[0] - kp[18], kp[1] - kp[19]) + 1e-3
        val th = maxOf(2, (0.22 * hs).toInt())
        // cv2's thick line (a filled polygon of half-width th / 2, half a px more for an odd th, and round ends)
        // as a capsule: this radius gives IoU 0.98 with cv2.line over 60 random hands (0.96 at worst).
        val r = if (th % 2 == 1) (th + 1) / 2.0 + 0.5 else th / 2.0 + 0.5
        val ip = IntArray(42) { Math.round(kp[it]).toInt() }
        for (bone in BONES) {
            val ax = ip[bone[0] * 2].toDouble(); val ay = ip[bone[0] * 2 + 1].toDouble()
            val bx = ip[bone[1] * 2].toDouble(); val by = ip[bone[1] * 2 + 1].toDouble()
            val x0 = maxOf(0, Math.floor(minOf(ax, bx) - r - 1).toInt()); val x1 = minOf(size - 1, Math.ceil(maxOf(ax, bx) + r + 1).toInt())
            val y0 = maxOf(0, Math.floor(minOf(ay, by) - r - 1).toInt()); val y1 = minOf(size - 1, Math.ceil(maxOf(ay, by) + r + 1).toInt())
            for (y in y0..y1) for (x in x0..x1) {
                if (segDist(x.toDouble(), y.toDouble(), ax, ay, bx, by) <= r) m[y * size + x] = 1f
            }
        }
        // The palm polygon: inside by crossings, its own edge included.
        val vx = DoubleArray(6) { ip[PALM[it] * 2].toDouble() }
        val vy = DoubleArray(6) { ip[PALM[it] * 2 + 1].toDouble() }
        val px0 = maxOf(0, vx.minOrNull()!!.toInt()); val px1 = minOf(size - 1, vx.maxOrNull()!!.toInt())
        val py0 = maxOf(0, vy.minOrNull()!!.toInt()); val py1 = minOf(size - 1, vy.maxOrNull()!!.toInt())
        for (y in py0..py1) for (x in px0..px1) {
            if (m[y * size + x] > 0f) continue
            var inside = false
            var onEdge = false
            var j = 5
            for (i in 0 until 6) {
                if (segDist(x.toDouble(), y.toDouble(), vx[i], vy[i], vx[j], vy[j]) <= 0.5) onEdge = true
                if ((vy[i] > y) != (vy[j] > y) && x < (vx[j] - vx[i]) * (y - vy[i]) / (vy[j] - vy[i]) + vx[i]) inside = !inside
                j = i
            }
            if (inside || onEdge) m[y * size + x] = 1f
        }
        return m
    }

    private fun segDist(px: Double, py: Double, ax: Double, ay: Double, bx: Double, by: Double): Double {
        val ex = bx - ax; val ey = by - ay
        val l2 = ex * ex + ey * ey
        val t = if (l2 <= 1e-12) 0.0 else (((px - ax) * ex + (py - ay) * ey) / l2).coerceIn(0.0, 1.0)
        return Math.hypot(px - ax - ex * t, py - ay - ey * t)
    }

    /**
     * The mask models' input (1 x 4 x 128 x 128): the crop of the landmark box x [scale] (1.6 for both mask models),
     * RGB (x / 255 - 0.45) / 0.25, and the prior from [pts] (42 px). Returns the input and the affine (k, tx, ty).
     */
    fun maskInput(pic: Picture, pts: DoubleArray, scale: Double = 1.6): Pair<FloatArray, DoubleArray> {
        val s = 128
        val reg = region(pts, scale)
        val m = affine(reg[0], reg[1], reg[2], s)
        val n = s * s
        val rgb = Array(3) { FloatArray(n) }
        crop(pic, m, s, rgb)
        val x = FloatArray(4 * n)
        for (c in 0 until 3) for (i in 0 until n) x[c * n + i] = (rgb[c][i] / 255f - 0.45f) / 0.25f
        val kp = DoubleArray(42) { i -> pts[i] * m[0] + m[1 + i % 2] }
        System.arraycopy(prior(kp, s), 0, x, 3 * n, n)
        return Pair(x, m)
    }

    // ------------------------------------------------------------------ the detector

    const val DET = 320

    /**
     * The detector's letterbox: the camera picture resized (area average, cv2.INTER_AREA) so its long side is 320,
     * at the top left of a 320 square of 114; BGR planes, not yet normalised. Returns the planes and the scale k.
     */
    fun letterbox(pic: Picture): Pair<Array<FloatArray>, Double> {
        val pw = pic.picW
        val ph = pic.picH
        val k = DET / maxOf(pw, ph)
        val rw = Math.round(pw * k).toInt()
        val rh = Math.round(ph * k).toInt()
        val planes = Array(3) { FloatArray(DET * DET) { 114f } }
        // Input px per output px: the picture's px per output px times the input's scale.
        val step = 1.0 / k * pic.scale
        for (oy in 0 until rh) {
            val sy0 = oy * step + pic.padT
            val sy1 = (oy + 1) * step + pic.padT
            for (ox in 0 until rw) {
                val sx0 = ox * step + pic.padL
                val sx1 = (ox + 1) * step + pic.padL
                var r = 0.0; var g = 0.0; var b = 0.0; var wsum = 0.0
                var y = Math.floor(sy0).toInt()
                while (y < sy1 && y < pic.height) {
                    val wy = minOf(sy1, y + 1.0) - maxOf(sy0, y.toDouble())
                    if (y >= 0 && wy > 0) {
                        var x = Math.floor(sx0).toInt()
                        while (x < sx1 && x < pic.width) {
                            val wx = minOf(sx1, x + 1.0) - maxOf(sx0, x.toDouble())
                            if (x >= 0 && wx > 0) {
                                val c = pic.px[y * pic.width + x]
                                val w = wx * wy
                                r += ((c shr 16) and 255) * w; g += ((c shr 8) and 255) * w; b += (c and 255) * w
                                wsum += w
                            }
                            x++
                        }
                    }
                    y++
                }
                if (wsum > 0) {
                    val at = oy * DET + ox
                    planes[0][at] = Math.round(b / wsum).toFloat()
                    planes[1][at] = Math.round(g / wsum).toFloat()
                    planes[2][at] = Math.round(r / wsum).toFloat()
                }
            }
        }
        return Pair(planes, k)
    }

    /** The detector's input (1 x 3 x 320 x 320, BGR, (x - mean) / std) from the letterbox planes. */
    fun detInput(planes: Array<FloatArray>): FloatArray {
        val mean = floatArrayOf(103.53f, 116.28f, 123.675f)
        val std = floatArrayOf(57.375f, 57.12f, 58.395f)
        val n = DET * DET
        val x = FloatArray(3 * n)
        for (c in 0 until 3) for (i in 0 until n) x[c * n + i] = (planes[c][i] - mean[c]) / std[c]
        return x
    }

    private val POINTS: FloatArray by lazy {
        val p = ArrayList<Float>()
        for (s in intArrayOf(8, 16, 32)) {
            val n = DET / s
            for (y in 0 until n) for (x in 0 until n) { p.add((x * s).toFloat()); p.add((y * s).toFloat()) }
        }
        p.toFloatArray()
    }

    /** `decode`: boxes (x0, y0, x1, y1 picture px) and scores over [threshold], after NMS 0.5, best first. */
    fun detDecode(cls: FloatArray, reg: FloatArray, k: Double, threshold: Double): List<DoubleArray> {
        val cand = ArrayList<DoubleArray>()
        val n = cls.size
        for (i in 0 until n) {
            val s = 1.0 / (1.0 + Math.exp(-cls[i].toDouble()))
            if (s <= threshold) continue
            val px = POINTS[i * 2].toDouble(); val py = POINTS[i * 2 + 1].toDouble()
            cand.add(doubleArrayOf((px - reg[i * 4]) / k, (py - reg[i * 4 + 1]) / k, (px + reg[i * 4 + 2]) / k, (py + reg[i * 4 + 3]) / k, s))
        }
        cand.sortByDescending { it[4] }
        val keep = ArrayList<DoubleArray>()
        var rest: List<DoubleArray> = cand
        while (rest.isNotEmpty()) {
            val b = rest[0]
            keep.add(b)
            val a = (b[2] - b[0]) * (b[3] - b[1])
            rest = rest.drop(1).filter { o ->
                val iw = (minOf(b[2], o[2]) - maxOf(b[0], o[0])).coerceAtLeast(0.0)
                val ih = (minOf(b[3], o[3]) - maxOf(b[1], o[1])).coerceAtLeast(0.0)
                val inter = iw * ih
                val ao = (o[2] - o[0]) * (o[3] - o[1])
                inter / (a + ao - inter + 1e-6) < 0.5
            }
        }
        return keep
    }
}
