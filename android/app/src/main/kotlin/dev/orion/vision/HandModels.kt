package dev.orion.vision

import android.content.Context
import android.graphics.Bitmap
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * The trained hand models beside MediaPipe, each
 * behind a Developer switch that is off by default. With every switch off nothing here runs and HandsModule posts
 * MediaPipe's result as it always did.
 *
 *  - pinch: the pinch classifier (pinch-v2 on MediaPipe's points, pinch-v4 on lm-r2's) on the 30 Hz grid; its
 *    probability, press and release go to Dart with each hand, where hand_tracker.dart fuses them with the rule.
 *  - mask: the hand outline (mask-v2-w8, or mask-v1 int8) on the landmark crop x 1.6; the 128 x 128 alpha goes to
 *    the compositor (HandModelMaskFeed), which draws it in place of the capsule and colour mask.
 *  - detector: det-r1 when no hand has been seen for a few frames, at most 4 times a second; a hand it finds seeds
 *    the ONNX landmark model's region (lm-mp2, or lm-r2 when chosen) until MediaPipe finds the hand itself.
 *  - landmarks: lm-mp2 (CPU) or lm-r2 (the NPU, QNN build only) on the box of the hand's points x 1.25, its 2D
 *    points in place of MediaPipe's; MediaPipe's world points stay (lm-r2: from its depth head).
 *
 * Everything runs on one worker thread of its own. A frame the worker cannot take, a stage that throws or runs over
 * its deadline, and a model that does not load, all fall back to MediaPipe's own result, with the reason logged.
 */
class HandModels(
    private val context: Context?,
    messenger: BinaryMessenger?,
    /** Opens a model (the tests give fakes); the default runs it through ONNX Runtime from the APK's assets. */
    opener: ((asset: String, threads: Int, npu: Boolean, why: StringBuilder) -> Runner?)? = null,
    /** A model's JSON spec (pinch normaliser and thresholds) by name. */
    spec: ((name: String) -> String?)? = null,
    /** The clock, ns (elapsedRealtime on the phone). */
    private val nanos: () -> Long = { SystemClock.elapsedRealtimeNanos() },
) {
    /** One loaded model. */
    interface Runner {
        val provider: String
        fun run(input: FloatArray, shape: LongArray): Map<String, FloatArray>
        fun close()
    }

    private val runtime by lazy { HandModelRuntime(context!!) }
    private val qnnBuild = BuildConfig.ORION_QNN
    private val open: (String, Int, Boolean, StringBuilder) -> Runner? = opener ?: { asset, threads, npu, why ->
        runtime.open(asset, threads, npu, why)?.let { m ->
            object : Runner {
                override val provider = m.provider
                override fun run(input: FloatArray, shape: LongArray) = runtime.run(m, input, shape)
                override fun close() = m.close()
            }
        }
    }
    private val readSpec: (String) -> String? = spec ?: { name ->
        try { context!!.assets.open("handmodels/$name.json").bufferedReader().use { it.readText() } } catch (_: Throwable) { null }
    }

    // ---------------------------------------------------------------- the switches (Dart: HandTunables)
    @Volatile var pinchMode = "rule" // rule | fused | tcn | shadow
        private set
    @Volatile var pinchSens = 0.5
        private set
    @Volatile var maskMode = "capsule" // capsule | unet | unet_v1
        private set
    @Volatile var detMode = "palm" // palm | palm_then_det
        private set
    @Volatile var lmMode = "mediapipe" // mediapipe | mp_ft_cpu | rtm_npu
        private set
    @Volatile var threads = 2
    @Volatile var minPresence = 0.35
    @Volatile var deadlineMs = 70L

    val active: Boolean get() = pinchMode != "rule" || maskMode != "capsule" || detMode != "palm" || lmMode != "mediapipe"
    private val pinchOn get() = pinchMode != "rule"

    private val main = Handler(Looper.getMainLooper())
    private val annotateExec by lazy { Executors.newSingleThreadExecutor { r -> Thread(r, "orion-hand-models-fake").apply { isDaemon = true } } }

    // ---------------------------------------------------------------- the worker
    private val busy = AtomicBoolean(false)
    @Volatile private var worker: Thread? = null
    private val queue = java.util.concurrent.ArrayBlockingQueue<Job>(1)
    private val timer: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "orion-hand-models-deadline").apply { isDaemon = true }
    }

    /** One MediaPipe result on its way to Dart. */
    class Job(
        val hands: List<Map<String, Any>>,
        val geo: DoubleArray,
        val intrinsics: Map<String, Any?>?,
        val captureNs: Long,
        val pic: HandCrops.Picture,
        val payload: HashMap<String, Any?>,
        val post: (HashMap<String, Any?>, List<FloatArray>) -> Unit,
        val rawView: List<FloatArray>,
        val owner: CameraFrameOwner? = null,
    ) {
        fun current() = owner == null || owner.isActive()
        fun publish(action: () -> Unit) {
            if (owner == null) action() else owner.publish(action)
        }
        val posted = AtomicBoolean(false)
        var t0 = 0L
    }

    private var pixels = Array(2) { IntArray(0) }
    private var pixelSlot = 0

    /**
     * From HandsModule's result thread: takes the frame when the worker is free (the input bitmap's pixels are copied
     * now, the pooled bitmap is written again two frames later) and returns true; false = post MediaPipe's own result.
     */
    fun submit(
        hands: List<Map<String, Any>>, geo: DoubleArray, intrinsics: Map<String, Any?>?, captureNs: Long, input: Bitmap,
        payload: HashMap<String, Any?>, rawView: List<FloatArray>, post: (HashMap<String, Any?>, List<FloatArray>) -> Unit,
        owner: CameraFrameOwner? = null,
    ): Boolean = submitPixels(hands, geo, intrinsics, captureNs, input.width, input.height, payload, rawView, post, owner) { px ->
        input.getPixels(px, 0, input.width, 0, 0, input.width, input.height)
    }

    /** [submit] with the pixels written by [fill] (the tests' entry). */
    internal fun submitPixels(
        hands: List<Map<String, Any>>, geo: DoubleArray, intrinsics: Map<String, Any?>?, captureNs: Long, w: Int, h: Int,
        payload: HashMap<String, Any?>, rawView: List<FloatArray>, post: (HashMap<String, Any?>, List<FloatArray>) -> Unit,
        owner: CameraFrameOwner? = null,
        fill: (IntArray) -> Unit,
    ): Boolean {
        if (!active || (owner != null && !owner.isActive())) return false
        ensureWorker()
        if (!busy.compareAndSet(false, true)) {
            skipped++
            return false
        }
        try {
            pixelSlot = 1 - pixelSlot
            if (pixels[pixelSlot].size < w * h) pixels[pixelSlot] = IntArray(w * h)
            val px = pixels[pixelSlot]
            fill(px)
            val pic = HandCrops.Picture(px, w, h, if (geo[4] > 0) geo[4] else 1.0, geo[2], geo[3])
            val job = Job(hands, geo, intrinsics, captureNs, pic, payload, post, rawView, owner).also { it.t0 = nanos() }
            queue.offer(job)
            // The deadline: MediaPipe's own result goes out when the models run late.
            timer.schedule({
                if (job.current() && job.posted.compareAndSet(false, true)) {
                    timeouts++
                    lateInARow++
                    job.post(job.payload, job.rawView)
                    if (lateInARow >= 5) fallback("all", "5 frames over the ${deadlineMs} ms deadline in a row")
                }
            }, deadlineMs, TimeUnit.MILLISECONDS)
            return true
        } catch (e: Throwable) {
            busy.set(false)
            return false
        }
    }

    private fun ensureWorker() {
        if (worker != null) return
        worker = Thread({
            Process.setThreadPriority(Process.THREAD_PRIORITY_DEFAULT)
            while (true) {
                val job = try { queue.take() } catch (_: InterruptedException) { break }
                try {
                    process(job)
                } catch (e: Throwable) {
                    if (job.posted.compareAndSet(false, true)) job.post(job.payload, job.rawView)
                } finally {
                    busy.set(false)
                }
            }
        }, "orion-hand-models").apply { isDaemon = true; start() }
    }

    // ---------------------------------------------------------------- models, opened on the worker when first needed
    private val models = HashMap<String, Runner?>()
    private val failed = HashMap<String, String>()

    /** Stage -> why it fell back to MediaPipe's path (cleared when its switch changes). */
    private val fallbacks = java.util.concurrent.ConcurrentHashMap<String, String>()

    @Synchronized
    private fun model(asset: String, npu: Boolean = false): Runner? {
        if (models.containsKey(asset)) return models[asset]
        val why = StringBuilder()
        val t0 = (nanos() / 1_000_000L)
        var m = open(asset, threads, npu, why)
        if (npu && m != null && m.provider != "qnn-htp") {
            // lm-r2 is for the NPU only: on the CPU it takes 60 to 170 ms on the phone (plan 12.2); lm-mp2 runs instead.
            m.close()
            m = null
            why.append("lm-r2 needs the NPU; lm-mp2 runs instead")
        }
        models[asset] = m
        if (npu) npuState = if (m != null) "on" else "off (${why.toString().trim().take(200)})"
        if (m == null) failed[asset] = why.toString() else {
        }
        return m
    }

    private fun fallback(stage: String, why: String) {
        fallbacks.putIfAbsent(stage, why)
    }

    private fun usable(stage: String) = fallbacks["all"] == null && fallbacks[stage] == null

    // ---------------------------------------------------------------- stats
    private class Ms {
        private val v = DoubleArray(64)
        private var n = 0
        @Synchronized fun add(x: Double) { v[n % v.size] = x; n++ }
        @Synchronized fun count() = n
        @Synchronized fun pct(p: Double): Double? {
            val k = minOf(n, v.size)
            if (k == 0) return null
            val s = v.copyOf(k); s.sort()
            return Math.round(s[((k - 1) * p).toInt()] * 10) / 10.0
        }
        @Synchronized fun clear() { n = 0 }
    }

    private val lmMs = Ms()
    private val pinchMs = Ms()
    private val maskMs = Ms()
    private val detMs = Ms()
    private val totalMs = Ms()
    @Volatile private var skipped = 0L
    @Volatile private var timeouts = 0L
    @Volatile private var lateInARow = 0
    @Volatile private var npuState = "off"
    @Volatile private var lastP = -1.0
    @Volatile private var lastOn = -1.0
    @Volatile private var lmUsed = 0L
    @Volatile private var lmRejected = 0L
    private var acqPalm = 0L
    private var acqDet = 0L
    private var acqLm = 0L
    private var shortTracks = 0L
    private var detRuns = 0L
    private var detHits = 0L
    private var pinchPresses = 0L
    private var pinchNear = 0L
    private var maskFrames = 0L
    private var maskCropPx = 0

    fun stats(): Map<String, Any?> = mapOf(
        "active" to active, "pinch" to pinchMode, "pinchSens" to pinchSens, "mask" to maskMode, "detector" to detMode,
        "landmarks" to lmMode, "pinchModel" to if (!pinchOn) null else if (lmEffective() == "rtm_npu") "pinch-v4" else "pinch-v2",
        "maskModel" to when (maskMode) { "unet" -> "mask-v2-w8"; "unet_v1" -> "mask-v1-int8"; else -> null },
        "lmModel" to when (lmEffective()) { "mp_ft_cpu" -> "lm-mp2"; "rtm_npu" -> "lm-r2"; else -> "mediapipe" },
        "lmMs" to lmMs.pct(0.5), "lmMsP95" to lmMs.pct(0.95), "pinchMs" to pinchMs.pct(0.5), "maskMs" to maskMs.pct(0.5),
        "maskMsP95" to maskMs.pct(0.95), "detMs" to detMs.pct(0.5), "totalMs" to totalMs.pct(0.5), "totalMsP95" to totalMs.pct(0.95),
        "skipped" to skipped, "timeouts" to timeouts, "npu" to npuState, "qnnBuild" to qnnBuild,
        "pinchP" to (if (lastP < 0) null else Math.round(lastP * 1000) / 1000.0),
        "pinchOn" to (if (lastOn < 0) null else lastOn), "pinchPresses" to pinchPresses, "pinchNear" to pinchNear,
        "lmUsed" to lmUsed, "lmRejected" to lmRejected,
        "acqPalm" to acqPalm, "acqDet" to acqDet, "acqLm" to acqLm, "shortTracks" to shortTracks, "detRuns" to detRuns, "detHits" to detHits,
        "maskFrames" to maskFrames, "maskCropPx" to maskCropPx, "maskGl" to HandModelMaskFeed.glState, "maskGlUploads" to HandModelMaskFeed.glUploads,
        "fallbacks" to HashMap(fallbacks), "loadFailures" to HashMap(failed),
    )

    // ---------------------------------------------------------------- configuration from Dart
    init {
        messenger?.let { MethodChannel(it, "orion/hands/models") }?.setMethodCallHandler { call, result ->
            when (call.method) {
                "configure" -> {
                    configure(call.arguments as? Map<*, *> ?: emptyMap<String, Any>())
                    result.success(stats())
                }
                "stats" -> result.success(stats())
                "annotate" -> {
                    // hands:fake (Dart's synthetic hand): its pinch through the same classifier.
                    val a = call.arguments as? Map<*, *>
                    annotateExec.execute { val r = try { annotate(a) } catch (e: Throwable) { null }; main.post { result.success(r) } }
                }
                else -> result.notImplemented()
            }
        }
    }

    fun configure(a: Map<*, *>) {
        val p = (a["pinch"] as? String)?.takeIf { it in setOf("rule", "fused", "tcn", "shadow") } ?: pinchMode
        val m = (a["mask"] as? String)?.takeIf { it in setOf("capsule", "unet", "unet_v1") } ?: maskMode
        val d = (a["detector"] as? String)?.takeIf { it in setOf("palm", "palm_then_det") } ?: detMode
        val l = (a["landmarks"] as? String)?.takeIf { it in setOf("mediapipe", "mp_ft_cpu", "rtm_npu") } ?: lmMode
        (a["pinchSens"] as? Number)?.let { pinchSens = it.toDouble().coerceIn(0.0, 1.0) }
        (a["threads"] as? Number)?.let { threads = it.toInt().coerceIn(1, 4) }
        (a["minPresence"] as? Number)?.let { minPresence = it.toDouble().coerceIn(0.05, 0.95) }
        (a["deadlineMs"] as? Number)?.let { deadlineMs = it.toLong().coerceIn(20, 300) }
        if (p != pinchMode) { fallbacks.remove("pinch"); synchronized(this) { pinchTracks.clear() } }
        if (m != maskMode) { fallbacks.remove("mask"); HandModelMaskFeed.clear() }
        if (d != detMode) fallbacks.remove("detector")
        if (l != lmMode) { fallbacks.remove("landmarks"); fallbacks.remove("landmarks_r2"); resetTracks = true; synchronized(this) { pinchTracks.clear() } }
        val changed = p != pinchMode || m != maskMode || d != detMode || l != lmMode
        if (changed) { fallbacks.remove("all"); lateInARow = 0 }
        pinchMode = p; maskMode = m; detMode = d; lmMode = l
        HandModelMaskFeed.enabled = m != "capsule"
        for (t in pinchTracks.values) applySens(t.track.hysteresis)
    }

    /** lm-r2 needs the NPU build; elsewhere the choice runs as lm-mp2 (with the reason in fallbacks). */
    private fun lmEffective(): String {
        if (lmMode == "rtm_npu" && (!qnnBuild || fallbacks["landmarks_r2"] != null)) return "mp_ft_cpu"
        return lmMode
    }

    // ---------------------------------------------------------------- the frame
    /** A hand of this frame in camera picture px. */
    private class Hand(
        var pts: DoubleArray, // 42 px
        var z: DoubleArray, // 21, MediaPipe's normalised relative depth
        var world: DoubleArray?, // 63 metres, hand-centred
        var label: String,
        var score: Double,
        var src: String,
    )

    /** A hand the ONNX landmark model follows by itself (lost by MediaPipe, or found by the detector). */
    private class Own(var pts: DoubleArray, var world: DoubleArray?, var label: String, var score: Double, val path: String, val since: Long)

    private val own = ArrayList<Own>()
    @Volatile private var resetTracks = false
    private var noHandFrames = 0
    private var lastDetMs = 0L
    private var seed: DoubleArray? = null // det box in picture px, and its time
    private var seedAt = 0L
    private var mpHadHand = false
    private var lostAt = 0L
    private var mpSince = 0L

    internal fun process(job: Job) {
        if (!job.current()) return
        if (resetTracks) {
            resetTracks = false
            own.clear()
            lastOut = emptyList()
            seed = null
        }
        val geo = job.geo
        val pic = job.pic
        val now = (nanos() / 1_000_000L)
        // MediaPipe's hands in picture px.
        val mp = ArrayList<Hand>()
        for (h in job.hands) {
            val lm = h["landmarks"] as? DoubleArray ?: continue
            if (lm.size < 63) continue
            val pts = DoubleArray(42) { i -> if (i % 2 == 0) (lm[(i / 2) * 3] * geo[0] - geo[2]) / geo[4] else (lm[(i / 2) * 3 + 1] * geo[1] - geo[3]) / geo[4] }
            mp.add(Hand(pts, DoubleArray(21) { lm[it * 3 + 2] }, h["world"] as? DoubleArray, h["hand"] as? String ?: "Unknown", (h["score"] as? Number)?.toDouble() ?: 0.0, "mediapipe"))
        }
        // Acquisitions by path, and tracks that lived under half a second (gate P5).
        if (mp.isNotEmpty() && !mpHadHand) {
            acqPalm++
            mpSince = now
        } else if (mp.isEmpty() && mpHadHand) {
            if (now - mpSince < 500) shortTracks++
        }
        mpHadHand = mp.isNotEmpty()

        var out: List<Hand> = mp
        val lm = lmEffective()
        val useLm = (lm != "mediapipe" && usable("landmarks")) || (detMode == "palm_then_det" && usable("detector") && (own.isNotEmpty() || seed != null))
        if (useLm) {
            val t0 = nanos()
            val r = try { landmarks(mp, pic, job, now) } catch (e: Throwable) {
                fallback("landmarks", "${e.javaClass.simpleName}: ${e.message?.take(120)}"); null
            }
            if (r != null) {
                out = r
                lmMs.add((nanos() - t0) / 1e6)
                if (lmMs.count() >= 30 && (lmMs.pct(0.5) ?: 0.0) > LM_BUDGET_MS) fallback("landmarks", "median ${lmMs.pct(0.5)} ms over the $LM_BUDGET_MS ms budget")
            }
        }
        if (out.isEmpty()) {
            if (noHandFrames == 0) lostAt = now
            noHandFrames++
        } else noHandFrames = 0

        // The pinch classifier on the hands as they go out.
        val pinch = HashMap<Int, Map<String, Any?>>()
        if (pinchOn && usable("pinch") && out.isNotEmpty()) {
            val t0 = nanos()
            try {
                synchronized(this) { for ((i, h) in out.withIndex()) pinch[i] = pinchFor(h, now, job, pic) ?: continue }
            } catch (e: Throwable) {
                fallback("pinch", "${e.javaClass.simpleName}: ${e.message?.take(120)}")
            }
            pinchMs.add((nanos() - t0) / 1e6)
        }
        if (out.isEmpty()) synchronized(this) { pinchTracks.clear() }

        // Out to Dart and the compositor.
        val payloadHands = ArrayList<Map<String, Any>>()
        val view = ArrayList<FloatArray>()
        for ((i, h) in out.withIndex()) {
            // MediaPipe's own hand goes out exactly as it came.
            val mi = mp.indexOfFirst { it === h }
            val orig = if (mi >= 0) job.hands.getOrNull(mi) else null
            val m = HashMap<String, Any>()
            if (orig != null) m.putAll(orig) else {
                val norm = DoubleArray(63)
                for (j in 0 until 21) {
                    norm[j * 3] = (h.pts[j * 2] * geo[4] + geo[2]) / geo[0]
                    norm[j * 3 + 1] = (h.pts[j * 2 + 1] * geo[4] + geo[3]) / geo[1]
                    norm[j * 3 + 2] = h.z[j]
                }
                m["landmarks"] = norm
                h.world?.let { m["world"] = it }
                m["hand"] = h.label
                m["score"] = h.score
            }
            m["src"] = h.src
            pinch[i]?.forEach { (k, v) -> if (v != null) m[k] = v }
            payloadHands.add(m)
            val lmArr = m["landmarks"] as DoubleArray
            view.add(if (orig != null && mi < job.rawView.size) job.rawView[mi] else HandFeed.toView(lmArr, geo, job.intrinsics))
        }
        if (!job.current()) return
        job.payload["hands"] = payloadHands
        totalMs.add((nanos() - job.t0) / 1e6)
        if (job.posted.compareAndSet(false, true)) {
            lateInARow = 0
            job.post(job.payload, view)
        }

        // After the post: the outline and the detector (neither holds the hand's result).
        if (!job.current()) return
        if (maskMode != "capsule" && usable("mask") && out.isNotEmpty()) {
            try {
                mask(out, pic, job, view)
            } catch (e: Throwable) {
                fallback("mask", "${e.javaClass.simpleName}: ${e.message?.take(120)}")
                job.publish { HandModelMaskFeed.clear() }
            }
        } else if (out.isEmpty()) job.publish { HandModelMaskFeed.clear() }
        if (detMode == "palm_then_det" && usable("detector") && out.isEmpty() && noHandFrames >= DET_AFTER_FRAMES && now - lastDetMs >= DET_EVERY_MS) {
            lastDetMs = now
            try {
                detect(pic, now)
            } catch (e: Throwable) {
                fallback("detector", "${e.javaClass.simpleName}: ${e.message?.take(120)}")
            }
        }
    }

    // ---------------------------------------------------------------- landmarks
    private fun landmarks(mp: List<Hand>, pic: HandCrops.Picture, job: Job, now: Long): List<Hand> {
        val lm = lmEffective()
        val replace = lm != "mediapipe"
        val out = ArrayList<Hand>()
        // MediaPipe's hands: the model on the region of MediaPipe's own points of this frame.
        for (h in mp) {
            if (!replace) { out.add(h); continue }
            val r = runLm(lm, h.pts, pic, job) ?: return mp
            if (r.presence < minPresence) { lmRejected++; out.add(h); continue }
            lmUsed++
            out.add(Hand(r.pts, h.z, if (lm == "rtm_npu") r.world else h.world, h.label, h.score, if (lm == "rtm_npu") "lm_r2" else "lm_mp2"))
        }
        // MediaPipe took a hand the model followed: the model's track ends.
        if (mp.isNotEmpty()) {
            own.removeAll { o -> mp.any { centreDist(it.pts, o.pts) < 0.25 * pic.picH } }
            if (detMode != "palm_then_det" && !replace) own.clear()
        }
        // The model's own tracks (a hand MediaPipe lost or never found).
        val it = own.iterator()
        while (it.hasNext()) {
            val o = it.next()
            if (out.any { centreDist(it.pts, o.pts) < 0.25 * pic.picH }) { it.remove(); continue }
            val r = runLm(if (lm == "mediapipe") "mp_ft_cpu" else lm, o.pts, pic, job)
            if (r == null || r.presence < minPresence) {
                if (now - o.since < 500) shortTracks++
                it.remove()
                continue
            }
            o.pts = r.pts
            if (r.world != null) o.world = r.world
            out.add(Hand(r.pts, DoubleArray(21), o.world, r.label ?: o.label, r.score ?: o.score, if (o.path == "det") "det" else if (lm == "rtm_npu") "lm_r2" else "lm_mp2"))
        }
        // A hand MediaPipe lost while the model replaces its points: the model keeps it.
        if (replace && mp.isEmpty() && out.isEmpty() && lastOut.isNotEmpty() && own.isEmpty()) {
            for (h in lastOut) {
                val r = runLm(lm, h.pts, pic, job) ?: continue
                if (r.presence < minPresence) continue
                own.add(Own(r.pts, r.world ?: h.world, r.label ?: h.label, r.score ?: h.score, "lm", now))
                acqLm++
                out.add(Hand(r.pts, DoubleArray(21), r.world ?: h.world, r.label ?: h.label, r.score ?: h.score, if (lm == "rtm_npu") "lm_r2" else "lm_mp2"))
            }
        }
        // The detector's seed: a new track when nothing else has the hand.
        val s = seed
        if (s != null && out.isEmpty() && now - seedAt <= SEED_MS) {
            seed = null
            val cx = (s[0] + s[2]) / 2
            val cy = (s[1] + s[3]) / 2
            val side = maxOf(s[2] - s[0], s[3] - s[1])
            // A square of the box's long side: its region x 1.25 is the box x 1.25.
            val box = doubleArrayOf(cx - side / 2, cy - side / 2, cx + side / 2, cy + side / 2)
            val pts = DoubleArray(42) { i -> if (i % 2 == 0) box[if (i % 4 == 0) 0 else 2] else box[if (i % 4 == 1) 1 else 3] }
            val r = runLm(if (lm == "mediapipe") "mp_ft_cpu" else lm, pts, pic, job)
            if (r != null && r.presence >= minPresence) {
                acqDet++
                own.add(Own(r.pts, r.world, r.label ?: "Unknown", r.score ?: 0.0, "det", now))
                out.add(Hand(r.pts, DoubleArray(21), r.world, r.label ?: "Unknown", r.score ?: 0.0, "det"))
            }
        }
        lastOut = out
        return out
    }

    private var lastOut: List<Hand> = emptyList()

    private class LmResult(val pts: DoubleArray, val presence: Double, val world: DoubleArray?, val label: String?, val score: Double?)

    private fun runLm(which: String, prev: DoubleArray, pic: HandCrops.Picture, job: Job): LmResult? {
        val reg = HandCrops.region(prev, 1.25)
        if (which == "rtm_npu") {
            val m = model("lm_r2_int8.onnx", npu = true)
            if (m == null) {
                fallback("landmarks_r2", failed["lm_r2_int8.onnx"] ?: "lm-r2 not loaded")
                return runLm("mp_ft_cpu", prev, pic, job)
            }
            val a = HandCrops.affine(reg[0], reg[1], reg[2], 256)
            val o = m.run(HandCrops.r2Input(pic, a), longArrayOf(1, 3, 256, 256))
            val (crop, _) = HandCrops.simcc(o["simcc_x"]!!, o["simcc_y"]!!)
            val pts = HandCrops.back(crop, 2, a)
            val depth = o["depth"]!!.map { it / 10f }.toFloatArray()
            val k = job.intrinsics
            val fx = (k?.get("fx") as? Number)?.toDouble() ?: (pic.picW * 0.75)
            val fy = (k?.get("fy") as? Number)?.toDouble() ?: fx
            val cx = (k?.get("cx") as? Number)?.toDouble() ?: pic.picW / 2
            val cy = (k?.get("cy") as? Number)?.toDouble() ?: pic.picH / 2
            val w3 = HandCrops.hand3d(pts, depth, fx, fy, cx, cy)
            // Hand-centred, as MediaPipe's world points (Dart solves the translation itself).
            for (c in 0 until 3) { var s = 0.0; for (j in 0 until 21) s += w3[j * 3 + c]; s /= 21; for (j in 0 until 21) w3[j * 3 + c] -= s }
            val pres = sig(o["presence"]!![0].toDouble())
            val right = sig(o["handedness"]!![0].toDouble())
            return LmResult(pts, pres, w3, if (right > 0.5) "Right" else "Left", maxOf(right, 1 - right))
        }
        val m = model("lm_mp2.onnx") ?: run {
            fallback("landmarks", failed["lm_mp2.onnx"] ?: "lm-mp2 not loaded")
            return null
        }
        val a = HandCrops.affine(reg[0], reg[1], reg[2], 224)
        val o = m.run(HandCrops.mp2Input(pic, a), longArrayOf(1, 3, 224, 224))
        val pts = HandCrops.back(o["landmarks"]!!, 3, a)
        val right = o["handedness"]!![0].toDouble()
        val w = o["world"]?.let { f -> DoubleArray(63) { f[it].toDouble() } }
        return LmResult(pts, o["presence"]!![0].toDouble(), w, if (right > 0.5) "Right" else "Left", maxOf(right, 1 - right))
    }

    private fun centreDist(a: DoubleArray, b: DoubleArray): Double {
        var ax = 0.0; var ay = 0.0; var bx = 0.0; var by = 0.0
        for (j in intArrayOf(0, 5, 9, 13, 17)) { ax += a[j * 2]; ay += a[j * 2 + 1]; bx += b[j * 2]; by += b[j * 2 + 1] }
        return Math.hypot((ax - bx) / 5, (ay - by) / 5)
    }

    private fun sig(v: Double) = 1.0 / (1.0 + Math.exp(-v))

    // ---------------------------------------------------------------- pinch
    private class PinchState(val track: PinchTrack, var centre: DoubleArray, val model: String)

    private val pinchTracks = HashMap<Int, PinchState>()
    private var nextPinchId = 1
    private var norms = HashMap<String, Pair<FloatArray, FloatArray>>()
    private var thresholds = HashMap<String, DoubleArray>()

    private fun pinchSpec(which: String): Boolean {
        if (norms.containsKey(which)) return true
        return try {
            val j = JSONObject(readSpec(which) ?: error("$which.json missing"))
            val mu = j.getJSONArray("mu"); val sd = j.getJSONArray("sd")
            norms[which] = Pair(FloatArray(mu.length()) { mu.getDouble(it).toFloat() }, FloatArray(sd.length()) { sd.getDouble(it).toFloat() })
            thresholds[which] = doubleArrayOf(j.getDouble("on"), j.getDouble("off"), j.optDouble("arm_ms", 90.0))
            true
        } catch (e: Throwable) {
            failed["$which.json"] = "${e.message}"
            false
        }
    }

    /** The press threshold with the sensitivity: 0.5 = the trained one; 1 presses sooner, 0 later. */
    private fun applySens(h: PinchHysteresis) {
        val base = h.baseOn
        h.on = (base + (0.5 - pinchSens) * 0.4).coerceIn(h.off + 0.1, 0.95)
    }

    private fun pinchFor(h: Hand, now: Long, job: Job, pic: HandCrops.Picture): Map<String, Any?>? {
        val which = if (lmEffective() == "rtm_npu" && h.src == "lm_r2") "pinch_v4" else "pinch_v2"
        if (!pinchSpec(which)) { fallback("pinch", "$which spec missing"); return null }
        val m = model("$which.onnx") ?: run { fallback("pinch", failed["$which.onnx"] ?: "$which not loaded"); return null }
        val p3 = h.world ?: return null
        // The track: the nearest palm centre within a quarter of the picture, or a new one.
        var best: Map.Entry<Int, PinchState>? = null
        var bestD = 0.25 * pic.picH
        for (e in pinchTracks) {
            val d = centreDist(e.value.centre, h.pts)
            if (d < bestD && e.value.model == which) { bestD = d; best = e }
        }
        val st = best?.value ?: run {
            val (mu, sd) = norms[which]!!
            val th = thresholds[which]!!
            val hy = PinchHysteresis(th[0], th[1], th[2]).also { it.baseOn = th[0] }
            applySens(hy)
            PinchState(PinchTrack(mu, sd, hy) { rows, n -> m.run(rows, longArrayOf(1, n.toLong(), 90))["logits"]?.let { l -> FloatArray(n) { l[it * 2] } } }, h.pts, which)
                .also { pinchTracks[nextPinchId++] = it }
        }
        st.centre = h.pts
        if (pinchTracks.size > 4) pinchTracks.keys.sorted().take(pinchTracks.size - 4).forEach { pinchTracks.remove(it) }
        val tMs = job.captureNs / 1e6
        val ok = st.track.push(if (tMs > 0) tMs else now.toDouble(), h.pts, p3, pic.picW, pic.picH)
        if (!ok && st.track.lastFailed) { fallback("pinch", "model run failed"); return null }
        val t = st.track
        lastP = t.p
        lastOn = t.hysteresis.on
        if (t.pressedNow) pinchPresses++
        if (t.nearMiss != null) pinchNear++
        return mapOf(
            "pinchP" to t.p, "pinchDown" to t.hysteresis.pressed, "pinchPress" to t.pressedNow, "pinchRelease" to t.releasedNow,
            "pinchNear" to t.nearMiss, "pinchOn" to t.hysteresis.on, "pinchModel" to if (which == "pinch_v4") "pinch-v4" else "pinch-v2",
        )
    }

    /** `hands:fake`: Dart's synthetic hands (image points 0..1 of a [w] x [h] picture and world points) through the classifier. */
    private fun annotate(a: Map<*, *>?): List<Map<String, Any?>?>? {
        if (a == null || !pinchOn || !usable("pinch")) return null
        val w = (a["width"] as? Number)?.toDouble() ?: 640.0
        val h = (a["height"] as? Number)?.toDouble() ?: 480.0
        val tUs = (a["tUs"] as? Number)?.toLong() ?: 0L
        val hands = a["hands"] as? List<*> ?: return null
        val out = ArrayList<Map<String, Any?>?>()
        val pic = HandCrops.Picture(IntArray(0), w.toInt(), h.toInt())
        val job = Job(emptyList(), doubleArrayOf(w, h, 0.0, 0.0, 1.0), null, tUs * 1000, pic, HashMap(), { _, _ -> }, emptyList())
        synchronized(this) {
            for (x in hands) {
                val m = x as? Map<*, *> ?: continue
                val img = (m["image"] as? List<*>)?.map { (it as Number).toDouble() } ?: continue
                val world = (m["world"] as? List<*>)?.map { (it as Number).toDouble() }?.toDoubleArray()
                val pts = DoubleArray(42) { img[it] * (if (it % 2 == 0) w else h) }
                out.add(pinchFor(Hand(pts, DoubleArray(21), world, "Right", 1.0, "fake"), (nanos() / 1_000_000L), job, pic))
            }
        }
        return out
    }

    // ---------------------------------------------------------------- the outline
    private fun mask(out: List<Hand>, pic: HandCrops.Picture, job: Job, view: List<FloatArray>) {
        val asset = if (maskMode == "unet_v1") "mask_v1_int8.onnx" else "mask_v2w8.onnx"
        val m = model(asset) ?: run { fallback("mask", failed[asset] ?: "$asset not loaded"); job.publish { HandModelMaskFeed.clear() }; return }
        val masks = ArrayList<HandModelMaskFeed.Mask>()
        for ((i, h) in out.take(2).withIndex()) {
            val t0 = nanos()
            val (x, a) = HandCrops.maskInput(pic, h.pts, 1.6)
            val lg = m.run(x, longArrayOf(1, 4, 128, 128))["logits"] ?: continue
            val alpha = ByteArray(128 * 128) { j -> (255.0 / (1.0 + Math.exp(-lg[j].toDouble())) + 0.5).toInt().toByte() }
            maskMs.add((nanos() - t0) / 1e6)
            // The crop's corners and the palm centre in the passthrough's uv (HandFeed.toView's mapping).
            val side = 128 / a[0]
            val x0 = -a[1] / a[0]
            val y0 = -a[2] / a[0]
            val geo = job.geo
            fun norm(px: Double, py: Double) = doubleArrayOf((px * geo[4] + geo[2]) / geo[0], (py * geo[4] + geo[3]) / geo[1], 0.0)
            val corners = HandFeed.toView(norm(x0, y0) + norm(x0 + side, y0 + side), geo, job.intrinsics)
            val v = view.getOrNull(i) ?: continue
            var cu = 0f; var cv = 0f
            for (j in intArrayOf(0, 5, 9, 13, 17)) { cu += v[j * 2] / 5; cv += v[j * 2 + 1] / 5 }
            masks.add(HandModelMaskFeed.Mask(alpha, floatArrayOf(corners[0], corners[1], corners[2], corners[3]), cu, cv))
            maskCropPx = side.toInt()
        }
        maskFrames++
        if (maskMs.count() >= 30 && (maskMs.pct(0.5) ?: 0.0) > MASK_BUDGET_MS) fallback("mask", "median ${maskMs.pct(0.5)} ms over the $MASK_BUDGET_MS ms budget")
        job.publish { HandModelMaskFeed.post(job.captureNs, masks, job.owner) }
    }

    // ---------------------------------------------------------------- the close-hand finder
    private fun detect(pic: HandCrops.Picture, now: Long) {
        val m = model("det_r1.onnx") ?: run { fallback("detector", failed["det_r1.onnx"] ?: "det-r1 not loaded"); return }
        val t0 = nanos()
        val (planes, k) = HandCrops.letterbox(pic)
        val o = m.run(HandCrops.detInput(planes), longArrayOf(1, 3, 320, 320))
        val boxes = HandCrops.detDecode(o["cls"]!!, o["reg"]!!, k, DET_THRESHOLD)
        detMs.add((nanos() - t0) / 1e6)
        detRuns++
        if (boxes.isNotEmpty()) {
            detHits++
            seed = boxes[0]
            seedAt = now
        }
        if (detMs.count() >= 20 && (detMs.pct(0.5) ?: 0.0) > DET_BUDGET_MS) fallback("detector", "median ${detMs.pct(0.5)} ms over the $DET_BUDGET_MS ms budget")
    }

    fun dispose() {
        worker?.interrupt()
        timer.shutdownNow()
        for (m in models.values) m?.close()
        models.clear()
    }

    companion object {
        private const val TAG = "OrionHandModels"
        const val LM_BUDGET_MS = 45.0
        const val MASK_BUDGET_MS = 15.0
        const val DET_BUDGET_MS = 60.0
        const val DET_AFTER_FRAMES = 3
        const val DET_EVERY_MS = 250L
        const val DET_THRESHOLD = 0.5
        const val SEED_MS = 400L
    }
}

/** The model outline's newest masks for the compositor (HandModelMaskGl), from the hand models' worker. */
object HandModelMaskFeed {
    /** [alpha] 128 x 128, rows top to bottom; [box] the crop's uv box (u0, v0, u1, v1) at the hand frame; palm centre then. */
    class Mask(val alpha: ByteArray, val box: FloatArray, val cu: Float, val cv: Float)
    class Frame(val captureNs: Long, val masks: List<Mask>, val seq: Long, val arrivalNs: Long, val owner: CameraFrameOwner? = null)

    @Volatile var enabled = false

    /** What the compositor does with them (HandModelMaskGl): on, off, no fresh mask, failed. */
    @Volatile var glState = "off"
    @Volatile var glUploads = 0L
    @Volatile private var storedLatest: Frame? = null
    val latest: Frame? get() = storedLatest?.takeIf { it.owner == null || it.owner.isActive() }
    private var seq = 0L

    @Synchronized fun post(captureNs: Long, masks: List<Mask>, owner: CameraFrameOwner? = null,
                           arrivalNs: Long = SystemClock.elapsedRealtimeNanos()) {
        if (owner != null && !owner.isActive()) return
        seq++
        storedLatest = Frame(captureNs, masks, seq, arrivalNs, owner)
    }

    @Synchronized fun clear() {
        seq++
        storedLatest = null
    }
}
