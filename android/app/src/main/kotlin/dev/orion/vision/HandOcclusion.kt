package dev.orion.vision

import android.opengl.GLES11Ext
import android.opengl.GLES30
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * The newest hands for the native compositor's hand mask, straight from the hand model's result thread (HandsModule),
 * not through Dart: the landmarks are mapped from the model's input to the
 * passthrough's normalised frame here, the same mapping as Dart's
 * `modelToView` (camera_geometry.dart; checked by HandFeedTest on cases Dart
 * writes). `hands:fake` posts its synthetic hands through the compositor's
 * channel into the same feed.
 */
object HandFeed {
    /** [captureNs] the camera frame's capture (ArCamera.captureTime, the passthrough image's stamp too), [arrivalNs] when it was posted. */
    class Frame(val captureNs: Long, val hands: List<FloatArray>, val seq: Long, val arrivalNs: Long,
        val lens: ViewportHandMap? = null, val owner: CameraFrameOwner? = null) {
        fun inViewport(epoch: Long, revision: Long): Frame? {
            if (owner != null && !owner.isActive()) return null
            if (epoch == 0L) return this
            val map = lens?.takeIf { it.epoch == epoch && it.revision == revision } ?: return null
            return Frame(captureNs, map.convert(hands), seq, arrivalNs, map, owner)
        }
    }

    @Volatile private var storedLatest: Frame? = null
    val latest: Frame? get() = storedLatest?.takeIf { it.owner == null || it.owner.isActive() }
    private var seq = 0L

    @Synchronized
    fun post(captureNs: Long, hands: List<FloatArray>, arrivalNs: Long = android.os.SystemClock.elapsedRealtimeNanos(),
        frameLens: Map<*, *>? = null, calibrated: CalibratedHandFeed<Frame>? = null, owner: CameraFrameOwner? = null) {
        if (calibrated?.isClosed() == true || (owner != null && !owner.isActive())) return
        seq++
        val lens = ViewportHandMap.fromLens(frameLens, captureNs)
        val sample = Frame(captureNs, hands, seq, arrivalNs, lens, owner)
        storedLatest = sample
        if (lens != null) calibrated?.publish(lens.epoch, lens.revision, captureNs, sample)
    }

    /**
     * Model-input landmarks ([pts]: x, y, z per point, normalised to the
     * input) to the passthrough's normalised frame: [geo] is the input
     * (modelW, modelH, padL, padT, scale), [intrinsics] the analysis image's
     * lens with the passthrough's under "view" (HandsModule.intrinsics). As
     * Dart's frameToView: without a view the picture is only un-padded.
     */
    fun toView(pts: DoubleArray, geo: DoubleArray, intrinsics: Map<*, *>?): FloatArray {
        val n = pts.size / 3
        val out = FloatArray(n * 2)
        val modelW = geo[0]
        val modelH = geo[1]
        val padL = geo[2]
        val padT = geo[3]
        val scale = if (geo[4] > 0) geo[4] else 1.0
        fun num(m: Map<*, *>?, k: String): Double? = (m?.get(k) as? Number)?.toDouble()
        val view = intrinsics?.get("view") as? Map<*, *>
        val vfx = num(view, "fx")
        val vfy = num(view, "fy")
        val vcx = num(view, "cx")
        val vcy = num(view, "cy")
        val vw = num(view, "width")
        val vh = num(view, "height")
        val ifx = num(intrinsics, "fx")
        val ify = num(intrinsics, "fy")
        val icx = num(intrinsics, "cx")
        val icy = num(intrinsics, "cy")
        val haveView = vfx != null && vfy != null && vcx != null && vcy != null && vw != null && vh != null && vfx > 0 && vfy > 0
        val haveImage = ifx != null && ify != null && icx != null && icy != null && ifx > 0 && ify > 0
        val identity = padL == 0.0 && padT == 0.0 && scale == 1.0
        for (i in 0 until n) {
            val x = pts[i * 3]
            val y = pts[i * 3 + 1]
            if (!haveView && identity) {
                out[i * 2] = x.toFloat()
                out[i * 2 + 1] = y.toFloat()
                continue
            }
            // Model input to camera-image px.
            val px = (x * modelW - padL) / scale
            val py = (y * modelH - padT) / scale
            if (haveView && haveImage) {
                val rx = (px - icx!!) / ifx!!
                val ry = (py - icy!!) / ify!!
                out[i * 2] = ((vcx!! + rx * vfx!!) / vw!!).toFloat()
                out[i * 2 + 1] = ((vcy!! + ry * vfy!!) / vh!!).toFloat()
            } else {
                // The input's own picture is the view.
                val iw = modelW / scale - 2 * padL / scale
                val ih = modelH / scale - 2 * padT / scale
                out[i * 2] = (px / iw).toFloat()
                out[i * 2 + 1] = (py / ih).toFloat()
            }
        }
        return out
    }
}

/**
 * The colour model of the wearer's own skin, the
 * Kotlin port of tools/hand_mask/maskmodel.py `colour_model` (HandColourTest
 * checks it on the cases that file writes): robust chroma statistics of the
 * pixels sampled inside the hand, and the room's samples around it for the
 * confidence (no colour when the room looks like the skin).
 */
object HandColour {
    /** (landmark a, landmark b, t): the skin samples, inside the hand away from its edges. */
    val SKIN = arrayOf(
        intArrayOf(0, 9, 30), intArrayOf(0, 9, 55), intArrayOf(0, 9, 80), intArrayOf(0, 5, 45), intArrayOf(0, 5, 70), intArrayOf(0, 13, 45),
        intArrayOf(0, 13, 70), intArrayOf(0, 17, 50), intArrayOf(5, 17, 50), intArrayOf(5, 13, 50), intArrayOf(1, 5, 50), intArrayOf(2, 5, 50),
        intArrayOf(5, 6, 50), intArrayOf(9, 10, 50), intArrayOf(13, 14, 50), intArrayOf(17, 18, 50),
        intArrayOf(6, 7, 50), intArrayOf(10, 11, 50), intArrayOf(14, 15, 50), intArrayOf(18, 19, 50),
        intArrayOf(2, 3, 50), intArrayOf(1, 2, 60), intArrayOf(7, 8, 35), intArrayOf(11, 12, 35),
    )
    const val RING = 16
    const val PER_HAND = 24 + RING

    /** Sample points in q space (u * aspect, v) for one hand's 21 points [q] (42 floats). */
    fun samples(q: FloatArray, width: Float, out: FloatArray, at: Int) {
        var k = at
        for (s in SKIN) {
            val t = s[2] / 100f
            out[k++] = q[s[0] * 2] + (q[s[1] * 2] - q[s[0] * 2]) * t
            out[k++] = q[s[0] * 2 + 1] + (q[s[1] * 2 + 1] - q[s[0] * 2 + 1]) * t
        }
        var cx = 0f
        var cy = 0f
        for (i in intArrayOf(0, 5, 9, 13, 17)) {
            cx += q[i * 2] / 5
            cy += q[i * 2 + 1] / 5
        }
        var reach = 0f
        for (i in 0 until 21) reach = maxOf(reach, Math.hypot((q[i * 2] - cx).toDouble(), (q[i * 2 + 1] - cy).toDouble()).toFloat())
        val L = palmLength(q)
        for (i in 0 until RING) {
            val ang = 2 * Math.PI * (i + 0.5) / RING
            val r = reach + 0.45f * L * width
            out[k++] = (cx + Math.cos(ang) * r).toFloat()
            out[k++] = (cy + Math.sin(ang) * r).toFloat()
        }
    }

    /** A sample point (camera uv) inside the picture, 1 percent in from its edges. */
    fun inPicture(u: Float, v: Float): Boolean = u >= 0.01f && u <= 0.99f && v >= 0.01f && v <= 0.99f

    fun palmLength(q: FloatArray): Float = Math.hypot((q[0] - q[18]).toDouble(), (q[1] - q[19]).toDouble()).toFloat()

    /** Luminance and the chroma over the luminance (the shader's hmYC). */
    fun yc(r: Double, g: Double, b: Double, out: DoubleArray) {
        val y = r * 0.299 + g * 0.587 + b * 0.114
        val n = 1.0 / (y + 0.06)
        out[0] = y
        out[1] = (b - y) * 0.564 * n
        out[2] = (r - y) * 0.713 * n
    }

    /**
     * The model from [skin] and [room] RGB samples (0..1, 3 per sample):
     * (mean b, mean r, inverse covariance bb, br, rr, threshold, confidence).
     */
    fun model(skin: DoubleArray, room: DoubleArray, lumLo: Double, lumHi: Double, thr0: Double, minSd: Double = 0.02): DoubleArray {
        val t = DoubleArray(3)
        val bs = ArrayList<Double>()
        val rs = ArrayList<Double>()
        for (i in 0 until skin.size / 3) {
            yc(skin[i * 3], skin[i * 3 + 1], skin[i * 3 + 2], t)
            if (t[0] < lumLo || t[0] > lumHi) continue
            bs.add(t[1])
            rs.add(t[2])
        }
        var thr = thr0
        if (bs.size < 8) return doubleArrayOf(0.0, 0.0, 0.0, 0.0, 0.0, thr, 0.0)
        val mb = median(bs)
        val mr = median(rs)
        val madB = median(bs.map { Math.abs(it - mb) }) * 1.4826
        val madR = median(rs.map { Math.abs(it - mr) }) * 1.4826
        val limB = maxOf(3 * madB, 0.02)
        val limR = maxOf(3 * madR, 0.02)
        var n = 0
        var sb = 0.0
        var sr = 0.0
        val kb = ArrayList<Double>()
        val kr = ArrayList<Double>()
        for (i in bs.indices) {
            if (Math.abs(bs[i] - mb) <= limB && Math.abs(rs[i] - mr) <= limR) {
                kb.add(bs[i]); kr.add(rs[i]); sb += bs[i]; sr += rs[i]; n++
            }
        }
        if (n < 8) return doubleArrayOf(0.0, 0.0, 0.0, 0.0, 0.0, thr, 0.0)
        val m0 = sb / n
        val m1 = sr / n
        var cbb = 0.0
        var cbr = 0.0
        var crr = 0.0
        for (i in 0 until n) {
            val d0 = kb[i] - m0
            val d1 = kr[i] - m1
            cbb += d0 * d0; cbr += d0 * d1; crr += d1 * d1
        }
        cbb = cbb / n + minSd * minSd
        crr = crr / n + minSd * minSd
        cbr /= n
        val det = cbb * crr - cbr * cbr
        val ibb = crr / det
        val ibr = -cbr / det
        val irr = cbb / det
        var conf = n.toDouble() / (skin.size / 3)
        val m2s = ArrayList<Double>()
        for (i in 0 until room.size / 3) {
            yc(room[i * 3], room[i * 3 + 1], room[i * 3 + 2], t)
            if (t[0] < lumLo || t[0] > lumHi) continue
            val d0 = t[1] - m0
            val d1 = t[2] - m1
            m2s.add(d0 * d0 * ibb + 2 * d0 * d1 * ibr + d1 * d1 * irr)
        }
        if (m2s.size >= 4) {
            val sep = median(m2s)
            conf *= ((sep - 0.5 * thr) / (1.5 * thr)).coerceIn(0.0, 1.0)
            if (sep > 2.0) thr = minOf(thr, 0.5 * sep)
        }
        return doubleArrayOf(m0, m1, ibb, ibr, irr, thr, conf)
    }

    /** numpy's median (the mean of the two middle values for an even count). */
    fun median(v: List<Double>): Double {
        val s = v.sorted()
        val n = s.size
        return if (n % 2 == 1) s[n / 2] else (s[n / 2 - 1] + s[n / 2]) / 2
    }
}

/**
 * The hands in front of the windows in native mode: on the compositor's thread, every display frame, the newest hands
 * moved to the shown camera frame's capture time (their own velocity in the
 * world, then the head's rotation from the hand frame's capture to the
 * camera frame's, the same gyro warp the camera gets), faded out over
 * [Tun.fadeMs] when lost; the colour model refitted from the shown camera
 * frame itself (a small draw of the sample points and an asynchronous
 * read-back, used one frame later); the uniforms the eye shader's hand mask
 * takes (assets/shaders/hand_mask.glsl).
 */
class HandOcclusion {
    /** The tunables Dart sends (`hands:set ncOcc...`); the defaults are the ones tuned on real hand photographs. */
    class Tun(
        val enabled: Boolean = true,
        val width: Float = 1.15f,
        val dilation: Float = 0.30f,
        val slope: Float = 12f,
        val bias: Float = 0f,
        val gain: Float = 0.3f,
        val clampLogit: Float = 6f,
        val stepPx: Float = 3f,
        val lumLo: Float = 0.04f,
        val lumHi: Float = 0.97f,
        val core: Float = 0f,
        val sigma: Float = 0.04f,
        val forearm: Boolean = true,
        val thr: Float = 9f,
        val colour: Boolean = true,
        val fadeMs: Float = 150f,
        val maxLeadMs: Float = 120f,
        val budgetMs: Float = 8f,
        val quality: Int = -1,
        /** The mask pass's resolution: 1/scale of the camera picture's. */
        val scale: Int = 4,
        /** The eye's upsample of the mask: edge-aware (true) or plain bilinear. */
        val edge: Boolean = true,
    )

    @Volatile var tun = Tun()

    private class Track(var id: Int) {
        val dirs = FloatArray(63) // world directions of the 21 points at the hand frame's capture
        var captureNs = 0L
        var seq = 0L
        val vel = FloatArray(3) // world direction change per second (the palm's)
        var hasVel = false
        var alpha = 0f
        var lost = false
        var world = 1f
        var cu = 0f
        var cv = 0f
        val q = FloatArray(42) // this frame's points in q space
        var leadMs = 0f
        var extra = 0f
        // Colour model: b, r, ibb, ibr, irr, thr, conf.
        var model: DoubleArray? = null
    }

    private val tracks = ArrayList<Track>()
    private var nextId = 1
    private var lastSeq = 0L
    private var lastFrameNs = 0L

    // Uniform arrays.
    val uP = FloatArray(84)
    val uBox = FloatArray(8)
    val uK = FloatArray(8)
    val uS = FloatArray(8)
    val uT = FloatArray(8)
    var active = 0
        private set

    /** Changes whenever the mask's inputs other than the camera frame do: a new hand frame, other hands drawn. */
    var version = 0L
        private set
    private val drawnIds = IntArray(2)
    private var sampledSeq = -1L

    // Figures for ov_metrics.
    var coverage = 0f
        private set
    var confidence = 0f
        private set
    var ageMs = 0f
        private set
    var leadMs = 0f
        private set

    private val hT = DoubleArray(9)
    private val hC = DoubleArray(9)
    private val m9 = DoubleArray(9)

    /** The camera's mapping for eye 0: direction tangent to uv and back. */
    class Map(val axisX: Float, val axisY: Float, val focal: Float, val rx: Float, val ry: Float, val rw: Float, val rh: Float, val textureAspect: Float = rw / rh)

    private fun headAt(ns: Long, displayRotation: Int, rollSign: Double, out: DoubleArray): Boolean {
        val newest = GyroHistory.newestNs()
        if (newest == 0L || ns <= 0 || newest - ns > 1_000_000_000L || ns - newest > 200_000_000L) return false
        if (!GyroHistory.matrixAt(ns, m9)) return false
        PoseMath.headFromSensor(m9, displayRotation, rollSign, out)
        return true
    }

    /**
     * Every display frame: takes a new hand frame from the feed, moves every
     * hand to [camNs] (the shown camera frame's capture) and fills the
     * uniforms. [nowNs] is elapsedRealtimeNanos.
     */
    private var lastViewportEpoch = 0L
    private var lastViewportRevision = 0L
    fun prepare(camNs: Long, map: Map, displayRotation: Int, rollSign: Double, nowNs: Long,
        viewportEpoch: Long = 0L, viewportRevision: Long = 0L, frameSnapshot: HandFeed.Frame? = null, worldHints: FloatArray = FloatArray(0)) {
        val t = tun
        val dt = if (lastFrameNs == 0L) 0f else ((nowNs - lastFrameNs) / 1e6f).coerceIn(0f, 100f)
        lastFrameNs = nowNs
        if (viewportEpoch != lastViewportEpoch || viewportRevision != lastViewportRevision) {
            lastViewportEpoch = viewportEpoch
            lastViewportRevision = viewportRevision
            tracks.clear()
            lastSeq = -1L
            version++
        }
        val f = (if (viewportEpoch > 0L) frameSnapshot else HandFeed.latest)?.takeIf { it.owner == null || it.owner.isActive() }
        if (!t.enabled) {
            tracks.clear()
            active = 0
            return
        }
        if (viewportEpoch > 0L && f == null) {
            if (tracks.isNotEmpty() || active > 0 || lastSeq != -1L) {
                tracks.clear()
                active = 0
                lastSeq = -1L
                drawnIds.fill(0)
                version++
            }
            return
        }
        if (f != null && f.seq != lastSeq) {
            lastSeq = f.seq
            f.inViewport(viewportEpoch, viewportRevision)?.let { ingest(it, map, displayRotation, rollSign) }
            version++
        }
        // A feed gone quiet loses its hands too.
        if (f != null && nowNs - f.arrivalNs > 400_000_000L) for (tr in tracks) tr.lost = true
        val it = tracks.iterator()
        while (it.hasNext()) {
            val tr = it.next()
            if (tr.lost) {
                tr.alpha -= dt / t.fadeMs
                if (tr.alpha <= 0f) it.remove()
            } else {
                tr.alpha = 1f
            }
        }
        // Where each hand is at the camera frame's capture.
        val haveC = headAt(camNs, displayRotation, rollSign, hC)
        val aspect = map.textureAspect
        // Per hand from the same accepted Dart overlay: palm (u,v) and world coverage.
        val hints = worldHints
        active = 0
        coverage = 0f
        confidence = 0f
        ageMs = 0f
        leadMs = 0f
        for (tr in tracks.sortedByDescending { it.alpha }.take(2)) {
            // The hand frame and the camera frame carry the same clock
            // (ArCamera.captureTime); a hand time not within a second before
            // the camera's is not trusted and nothing is carried.
            val gap = camNs - tr.captureNs
            val lead = if (gap < -50_000_000L || gap > 1_000_000_000L) 0f else (gap / 1e6f).coerceIn(0f, t.maxLeadMs)
            tr.leadMs = lead
            val s = lead / 1000f
            var minX = 9f
            var minY = 9f
            var maxX = -9f
            var maxY = -9f
            for (i in 0 until 21) {
                var wx = tr.dirs[i * 3] + tr.vel[0] * s
                var wy = tr.dirs[i * 3 + 1] + tr.vel[1] * s
                var wz = tr.dirs[i * 3 + 2] + tr.vel[2] * s
                if (haveC) {
                    // Head frame now = H^T world.
                    val x = hC[0] * wx + hC[3] * wy + hC[6] * wz
                    val y = hC[1] * wx + hC[4] * wy + hC[7] * wz
                    val z = hC[2] * wx + hC[5] * wy + hC[8] * wz
                    wx = x.toFloat(); wy = y.toFloat(); wz = z.toFloat()
                }
                if (wz < 0.05f) wz = 0.05f
                val u = (map.axisX + map.focal * wx / wz - map.rx) / map.rw
                val v = (map.axisY - map.focal * wy / wz - map.ry) / map.rh
                val qx = u * aspect
                tr.q[i * 2] = qx
                tr.q[i * 2 + 1] = v
                minX = minOf(minX, qx); maxX = maxOf(maxX, qx); minY = minOf(minY, v); maxY = maxOf(maxY, v)
            }
            val L = HandColour.palmLength(tr.q)
            // The forearm's end (hand_mask.glsl's hmDist) bounds the box too.
            if (t.forearm) {
                val dx = tr.q[0] - tr.q[18]
                val dy = tr.q[1] - tr.q[19]
                val len = Math.hypot(dx.toDouble(), dy.toDouble()).toFloat()
                if (len > 1e-6f) {
                    val fx = tr.q[0] + dx / len * L * 1.2f
                    val fy = tr.q[1] + dy / len * L * 1.2f
                    minX = minOf(minX, fx); maxX = maxOf(maxX, fx); minY = minOf(minY, fy); maxY = maxOf(maxY, fy)
                }
            }
            // The palm's travel over the lead widens the band the colour decides in.
            val travel = Math.sqrt((tr.vel[0] * tr.vel[0] + tr.vel[1] * tr.vel[1] + tr.vel[2] * tr.vel[2]).toDouble()).toFloat() * s * map.focal / map.rh
            tr.extra = if (L > 1e-5f) (0.5f * travel / L).coerceIn(0f, 0.3f) else 0f
            tr.cu = (tr.q[0] + tr.q[18] + tr.q[10] + tr.q[34]) / 4 / aspect
            tr.cv = (tr.q[1] + tr.q[19] + tr.q[11] + tr.q[35]) / 4
            // Dart's depth hint: the nearest palm centre within 0.25.
            var target = 1f
            var best = 0.25f * 0.25f
            for (k in 0 until hints.size / 3) {
                val du = hints[k * 3] - tr.cu
                val dv = hints[k * 3 + 1] - tr.cv
                if (du * du + dv * dv < best) {
                    best = du * du + dv * dv
                    target = hints[k * 3 + 2]
                }
            }
            tr.world += (target - tr.world) * minOf(1f, dt / 100f)
            // The widest radius (the forearm's end, 0.36 palm lengths times the
            // width) plus the band the colour may add: nothing past it is hand.
            val grow = (0.36f * t.width + t.dilation + tr.extra) * L
            val h = active
            if (drawnIds[h] != tr.id) {
                drawnIds[h] = tr.id
                version++
            }
            System.arraycopy(tr.q, 0, uP, h * 42, 42)
            uBox[h * 4] = minX - grow; uBox[h * 4 + 1] = minY - grow; uBox[h * 4 + 2] = maxX + grow; uBox[h * 4 + 3] = maxY + grow
            val m = tr.model
            val conf = if (t.colour && m != null) m[6].toFloat() else 0f
            uK[h * 4] = L; uK[h * 4 + 1] = smooth(tr.alpha); uK[h * 4 + 2] = tr.world; uK[h * 4 + 3] = conf
            if (m != null) {
                uS[h * 4] = m[0].toFloat(); uS[h * 4 + 1] = m[1].toFloat(); uS[h * 4 + 2] = m[2].toFloat(); uS[h * 4 + 3] = m[3].toFloat()
                uT[h * 4] = m[4].toFloat(); uT[h * 4 + 1] = m[5].toFloat()
            }
            uT[h * 4 + 2] = tr.extra
            coverage += ((maxX - minX) * (maxY - minY) / aspect).coerceIn(0f, 1f)
            confidence = maxOf(confidence, conf)
            ageMs = maxOf(ageMs, ((nowNs - tr.captureNs) / 1e6f))
            leadMs = maxOf(leadMs, tr.leadMs)
            active++
        }
        for (h in active until 2) {
            uK[h * 4 + 1] = 0f
            if (drawnIds[h] != 0) {
                drawnIds[h] = 0
                version++
            }
        }
    }

    private fun smooth(a: Float): Float {
        val x = a.coerceIn(0f, 1f)
        return x * x * (3 - 2 * x)
    }

    private fun ingest(f: HandFeed.Frame, map: Map, displayRotation: Int, rollSign: Double) {
        val haveT = headAt(f.captureNs, displayRotation, rollSign, hT)
        val seen = HashSet<Track>()
        for (pts in f.hands) {
            if (pts.size < 42) continue
            val dirs = FloatArray(63)
            var cx = 0f
            var cy = 0f
            var cz = 0f
            for (i in 0 until 21) {
                // uv to a direction in the head at the hand frame's capture, then the world.
                val tx = (pts[i * 2] * map.rw + map.rx - map.axisX) / map.focal
                val ty = -(pts[i * 2 + 1] * map.rh + map.ry - map.axisY) / map.focal
                // Unit directions: carried forward on the sphere, the angle
                // they turn through is the hand's, wherever it is in the view.
                val n = 1f / Math.sqrt((tx * tx + ty * ty + 1f).toDouble()).toFloat()
                var x = tx * n
                var y = ty * n
                var z = n
                if (haveT) {
                    val wx = hT[0] * x + hT[1] * y + hT[2] * z
                    val wy = hT[3] * x + hT[4] * y + hT[5] * z
                    val wz = hT[6] * x + hT[7] * y + hT[8] * z
                    x = wx.toFloat(); y = wy.toFloat(); z = wz.toFloat()
                }
                dirs[i * 3] = x; dirs[i * 3 + 1] = y; dirs[i * 3 + 2] = z
                if (i == 0 || i == 5 || i == 9 || i == 13 || i == 17) {
                    cx += x / 5; cy += y / 5; cz += z / 5
                }
            }
            // The track it continues: the nearest palm centre (directions).
            // Wide enough for a fast hand between two slow hand frames (3
            // radians a second over 100 ms), as Dart's tracker matches.
            var tr: Track? = null
            var best = 0f
            var bestTrack: Track? = null
            for (c in tracks) {
                if (c in seen) continue
                val gapS = ((f.captureNs - c.captureNs) / 1e9f).coerceIn(0f, 0.25f)
                val gate = 0.15f + 3f * gapS
                var px = 0f
                var py = 0f
                var pz = 0f
                for (i in intArrayOf(0, 5, 9, 13, 17)) {
                    px += c.dirs[i * 3] / 5; py += c.dirs[i * 3 + 1] / 5; pz += c.dirs[i * 3 + 2] / 5
                }
                val d = Math.sqrt(((px - cx) * (px - cx) + (py - cy) * (py - cy) + (pz - cz) * (pz - cz)).toDouble()).toFloat()
                if (d < gate && (bestTrack == null || d < best)) {
                    best = d
                    bestTrack = c
                }
            }
            tr = bestTrack
            if (tr == null) {
                tr = Track(nextId++)
                tracks.add(tr)
                tr.vel.fill(0f)
            } else {
                val dtS = (f.captureNs - tr.captureNs) / 1e9f
                if (dtS > 0.005f && dtS < 0.25f) {
                    var px = 0f
                    var py = 0f
                    var pz = 0f
                    for (i in intArrayOf(0, 5, 9, 13, 17)) {
                        px += tr.dirs[i * 3] / 5; py += tr.dirs[i * 3 + 1] / 5; pz += tr.dirs[i * 3 + 2] / 5
                    }
                    val vx = (cx - px) / dtS
                    val vy = (cy - py) / dtS
                    val vz = (cz - pz) / dtS
                    // The first estimate as it is, then half new, half old.
                    val k = if (tr.hasVel) 0.5f else 1f
                    tr.vel[0] += k * (vx - tr.vel[0])
                    tr.vel[1] += k * (vy - tr.vel[1])
                    tr.vel[2] += k * (vz - tr.vel[2])
                    tr.hasVel = true
                    // At most 3 radians a second (a fast swipe).
                    val sp = Math.sqrt((tr.vel[0] * tr.vel[0] + tr.vel[1] * tr.vel[1] + tr.vel[2] * tr.vel[2]).toDouble()).toFloat()
                    if (sp > 3f) for (k in 0 until 3) tr.vel[k] *= 3f / sp
                } else {
                    tr.vel.fill(0f)
                    tr.hasVel = false
                }
            }
            System.arraycopy(dirs, 0, tr.dirs, 0, 63)
            tr.captureNs = f.captureNs
            tr.seq = f.seq
            tr.lost = false
            seen.add(tr)
        }
        for (c in tracks) if (c !in seen) c.lost = true
    }

    // ---------------------------------------------------------------- the colour samples

    private var sampleProgram = 0
    private var sampleFbo = 0
    private var sampleTex = 0
    private val pbo = IntArray(2)
    private var pboIndex = 0
    private var pending: IntArray? = null // track ids whose samples the pending read holds
    private var pendingPbo = -1
    private var pendingFence = 0L
    private var models = 0L
    private val pendingIn = BooleanArray(2 * HandColour.PER_HAND)
    private var mapFailures = 0L
    private val pts = FloatArray(2 * HandColour.PER_HAND * 2)
    private val sampleUv = FloatArray(2 * HandColour.PER_HAND * 2)
    private val sampleIn = BooleanArray(2 * HandColour.PER_HAND)

    /**
     * Reads the samples drawn earlier (if any) into the hands' colour models,
     * once the GPU has finished them (their fence; never waited on: not
     * ready, it tries again next frame). True when it read.
     */
    fun collectSamples(): Boolean {
        val ids = pending ?: return false
        val which = pendingPbo
        if (pendingFence != 0L) {
            val st = GLES30.glClientWaitSync(pendingFence, 0, 0L)
            if (st == GLES30.GL_TIMEOUT_EXPIRED) return false
            GLES30.glDeleteSync(pendingFence)
            pendingFence = 0L
        }
        pending = null
        if (which < 0) return false
        val n = ids.size * HandColour.PER_HAND
        GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, pbo[which])
        val buf = GLES30.glMapBufferRange(GLES30.GL_PIXEL_PACK_BUFFER, 0, n * 4, GLES30.GL_MAP_READ_BIT) as? ByteBuffer
        if (buf == null) {
            // The first failure also clears the error flag, as before.
            if (mapFailures++ == 0L) GLES30.glGetError()
        } else {
            buf.order(ByteOrder.nativeOrder())
            val t = tun
            for ((h, id) in ids.withIndex()) {
                val skinL = ArrayList<Double>()
                val roomL = ArrayList<Double>()
                for (k in 0 until HandColour.PER_HAND) {
                    if (!pendingIn[h * HandColour.PER_HAND + k]) continue
                    val o = (h * HandColour.PER_HAND + k) * 4
                    val r = (buf.get(o).toInt() and 0xff) / 255.0
                    val g = (buf.get(o + 1).toInt() and 0xff) / 255.0
                    val b = (buf.get(o + 2).toInt() and 0xff) / 255.0
                    val into = if (k < HandColour.SKIN.size) skinL else roomL
                    into.add(r); into.add(g); into.add(b)
                }
                val skin = skinL.toDoubleArray()
                val room = roomL.toDoubleArray()
                val model = HandColour.model(skin, room, t.lumLo.toDouble(), t.lumHi.toDouble(), t.thr.toDouble())
                tracks.firstOrNull { it.id == id }?.model = model
                models++
                if (models == 1L || models % 600 == 0L) {
                }
            }
            GLES30.glUnmapBuffer(GLES30.GL_PIXEL_PACK_BUFFER)
        }
        GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, 0)
        return true
    }

    /**
     * Draws the sample points of the hands now shown (on the camera frame now
     * latched) into a one-row target and starts its read-back into a pixel
     * buffer with a fence; [collectSamples] reads it on a later frame. Only
     * for a hand frame not sampled yet: the model follows the hand rate, not
     * the display's. True when it drew.
     */
    fun drawSamples(camTex: Int, flipCam: Boolean, aspect: Float, drawQuad: (Int) -> Unit): Boolean {
        if (active == 0 || pending != null || !tun.colour || sampledSeq == lastSeq) return false
        if (sampleProgram == 0) init()
        if (sampleProgram == 0) return false
        sampledSeq = lastSeq
        val ids = IntArray(active)
        val live = tracks.sortedByDescending { it.alpha }.take(active)
        for ((h, tr) in live.withIndex()) {
            ids[h] = tr.id
            HandColour.samples(tr.q, tun.width, pts, h * HandColour.PER_HAND * 2)
        }
        val n = active * HandColour.PER_HAND
        for (i in 0 until n) {
            sampleUv[i * 2] = pts[i * 2] / aspect
            sampleUv[i * 2 + 1] = pts[i * 2 + 1]
            // A hand larger than the picture: its samples off the picture
            // would read the edge's pixels; they are left out.
            sampleIn[i] = HandColour.inPicture(sampleUv[i * 2], sampleUv[i * 2 + 1])
        }
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, sampleFbo)
        GLES30.glViewport(0, 0, n, 1)
        GLES30.glUseProgram(sampleProgram)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, camTex)
        GLES30.glUniform1i(GLES30.glGetUniformLocation(sampleProgram, "uCam"), 0)
        GLES30.glUniform1i(GLES30.glGetUniformLocation(sampleProgram, "uFlipCam"), if (flipCam) 1 else 0)
        GLES30.glUniform2fv(GLES30.glGetUniformLocation(sampleProgram, "uPts"), n, sampleUv, 0)
        drawQuad(sampleProgram)
        val which = pboIndex
        pboIndex = 1 - pboIndex
        GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, pbo[which])
        GLES30.glReadPixels(0, 0, n, 1, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, 0)
        GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, 0)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        if (pendingFence != 0L) GLES30.glDeleteSync(pendingFence)
        pendingFence = GLES30.glFenceSync(GLES30.GL_SYNC_GPU_COMMANDS_COMPLETE, 0)
        pending = ids
        pendingPbo = which
        System.arraycopy(sampleIn, 0, pendingIn, 0, n)
        return true
    }

    private fun init() {
        try {
            sampleProgram = NativeCompositor.linkProgram(NativeCompositor.VERTEX, SAMPLE_FRAGMENT)
        } catch (e: Throwable) {
            sampleProgram = 0
            return
        }
        val tex = IntArray(1)
        GLES30.glGenTextures(1, tex, 0)
        sampleTex = tex[0]
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, sampleTex)
        GLES30.glTexImage2D(GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA8, 2 * HandColour.PER_HAND, 1, 0, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, null)
        val fbo = IntArray(1)
        GLES30.glGenFramebuffers(1, fbo, 0)
        sampleFbo = fbo[0]
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, sampleFbo)
        GLES30.glFramebufferTexture2D(GLES30.GL_FRAMEBUFFER, GLES30.GL_COLOR_ATTACHMENT0, GLES30.GL_TEXTURE_2D, sampleTex, 0)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        GLES30.glGenBuffers(2, pbo, 0)
        for (b in pbo) {
            GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, b)
            GLES30.glBufferData(GLES30.GL_PIXEL_PACK_BUFFER, 2 * HandColour.PER_HAND * 4, null, GLES30.GL_STREAM_READ)
        }
        GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, 0)
    }

    /** The palm centres (u, v) of the hands drawn, for matching Dart's per-hand data. */
    fun centres(): FloatArray {
        val live = tracks.sortedByDescending { it.alpha }.take(active)
        val out = FloatArray(live.size * 2)
        for ((i, tr) in live.withIndex()) {
            out[i * 2] = tr.cu
            out[i * 2 + 1] = tr.cv
        }
        return out
    }

    /** The pinch point (midpoint of the thumb and index tips) of hand [h] in camera uv. */
    fun pinchPoint(h: Int, aspect: Float, out: FloatArray) {
        out[0] = (uP[h * 42 + 8] + uP[h * 42 + 16]) / 2 / aspect
        out[1] = (uP[h * 42 + 9] + uP[h * 42 + 17]) / 2
    }

    fun reset() {
        tracks.clear()
        active = 0
        pending = null
        pendingFence = 0L
        sampledSeq = -1L
        drawnIds.fill(0)
        version++
        sampleProgram = 0
        sampleFbo = 0
        sampleTex = 0
        lastFrameNs = 0L
    }

    companion object {
        /**
         * The union of the first [n] hands' q boxes ([box]: x0, y0, x1, y1
         * each) in camera uv, clipped to the picture, into [out]; empty
         * (all -1) when there is none.
         */
        fun unionBoxUv(box: FloatArray, n: Int, aspect: Float, out: FloatArray) {
            var u0 = 2f
            var v0 = 2f
            var u1 = -1f
            var v1 = -1f
            for (h in 0 until minOf(n, box.size / 4)) {
                u0 = minOf(u0, box[h * 4] / aspect); v0 = minOf(v0, box[h * 4 + 1])
                u1 = maxOf(u1, box[h * 4 + 2] / aspect); v1 = maxOf(v1, box[h * 4 + 3])
            }
            u0 = maxOf(0f, u0); v0 = maxOf(0f, v0); u1 = minOf(1f, u1); v1 = minOf(1f, v1)
            if (u1 <= u0 || v1 <= v0) {
                out.fill(-1f)
            } else {
                out[0] = u0; out[1] = v0; out[2] = u1; out[3] = v1
            }
        }

        /** The mask texture's px rectangle (x, y, w, h) covering a uv box, a texel of margin; w = 0 for an empty box. */
        fun scissorPx(uv: FloatArray, w: Int, h: Int): IntArray {
            if (uv[2] <= uv[0] || uv[3] <= uv[1]) return intArrayOf(0, 0, 0, 0)
            val x0 = maxOf(0, Math.floor(uv[0] * w.toDouble()).toInt() - 1)
            val y0 = maxOf(0, Math.floor(uv[1] * h.toDouble()).toInt() - 1)
            val x1 = minOf(w, Math.ceil(uv[2] * w.toDouble()).toInt() + 1)
            val y1 = minOf(h, Math.ceil(uv[3] * h.toDouble()).toInt() + 1)
            return intArrayOf(x0, y0, maxOf(0, x1 - x0), maxOf(0, y1 - y0))
        }

        const val SAMPLE_FRAGMENT = """#version 300 es
#extension GL_OES_EGL_image_external_essl3 : require
precision highp float;
uniform samplerExternalOES uCam;
uniform int uFlipCam;
uniform vec2 uPts[80];
out vec4 o;
void main() {
  vec2 uv = uPts[int(gl_FragCoord.x)];
  o = vec4(texture(uCam, uFlipCam == 1 ? vec2(uv.x, 1.0 - uv.y) : uv).rgb, 1.0);
}
"""
    }
}
