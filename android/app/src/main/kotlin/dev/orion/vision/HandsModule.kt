package dev.orion.vision

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import com.google.mediapipe.framework.image.BitmapExtractor
import com.google.mediapipe.framework.image.BitmapImageBuilder
import com.google.mediapipe.framework.image.MPImage
import com.google.mediapipe.tasks.core.BaseOptions
import com.google.mediapipe.tasks.core.Delegate
import com.google.mediapipe.tasks.vision.core.RunningMode
import com.google.mediapipe.tasks.vision.handlandmarker.HandLandmarker
import com.google.mediapipe.tasks.vision.handlandmarker.HandLandmarkerResult
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ConcurrentHashMap

/**
 * Hands through MediaPipe Tasks HandLandmarker in live stream mode. Each
 * result goes to Dart with, per hand, the 21 normalised image landmarks, the
 * 21 world landmarks (metres, hand-centred, camera axes), the handedness and
 * its score; and, per frame, the capture time and the times the frame
 * reached the analyser, the model returned and the result was posted, all
 * on the elapsedRealtime clock (the head sensor's clock), plus the camera
 * intrinsics of the analysis image. Dart does the geometry and the pinch.
 */
class HandsModule(private val context: Context, messenger: BinaryMessenger,
    private val handProjection: CalibratedHandFeed<HandFeed.Frame>) {
    private val main = Handler(Looper.getMainLooper())
    private val lock = Any()
    @Volatile private var landmarker: HandLandmarker? = null
    @Volatile private var graph: Graph? = null
    @Volatile private var sink: EventChannel.EventSink? = null
    @Volatile private var disposed = false
    private var lastTimestampMs = -1L

    // The running configuration, set from Dart (hands:set handsDelegate=gpu ...).
    // GPU and one hand by default; Dart applies the tunables at start.
    @Volatile var delegate = "gpu"
        private set
    @Volatile var numHands = 1
        private set
    /** At most this many frames a second go to the model; 0 = every camera frame. */
    @Volatile var maxHz = 0.0

    /**
     * The landmark model: "full" (MediaPipe's hand_landmarker.task) or
     * "lite" (hand_landmarker_lite.task: the same palm detector with
     * MediaPipe's lite landmark model, its metadata copied from the full
     * one; laptop CPU 4.2 against 7.8 ms a tracked frame, landmarks within
     * 2.4 to 3.8 percent of the palm's size of the full model's).
     */
    @Volatile var model = "full"
    /**
     * The model input's longest side in px; 0 = the camera picture as it is.
     * 480 since 2026-11-17: my hands are 21 to 53 cm from the camera,
     * 200 to 400 px tall in a 640 x 480 picture, more than the landmark
     * model's 224 px crop at 480 too.
     */
    @Volatile var inputMaxSide = 480
    /**
     * Build the input from the YUV planes in one pass (HandInputKernel) into
     * pooled bitmaps; false = the old path (an ARGB bitmap, a rotated copy,
     * a padded copy drawn with Canvas), kept for a side-by-side check.
     */
    @Volatile var fastPrep = true
    /**
     * The padded input fits inside the plain input's size (the picture is
     * scaled down first, then padded); false = the picture at its own size
     * with the black around it (1152 x 864 for 640 x 480 at pad 0.4).
     */
    @Volatile var padFit = true
    /** A frame still out after this long rebuilds the landmarker (never a second submit into it). */
    @Volatile var stallMs = 3000L

    // Close hands. A hand 20 to 30 cm from the
    // camera fills the picture and is cut by its edges; MediaPipe's palm
    // detector misses such palms. The model's input is then the camera
    // picture with black added on every side ([pad] of its size), so the
    // hand is smaller in the input and ends at black rather than an edge.

    /** Black added on each side, as a fraction of the picture's size. */
    @Volatile var pad = 0.4
    /** 'adaptive' (padded and plain frames in turn while no hand is tracked; a
     *  tracked hand keeps the input it was found in; padded after a big hand
     *  was lost), 'always' or 'off'. */
    @Volatile var padMode = "adaptive"
    @Volatile var minDetect = 0.4f
    @Volatile var minPresence = 0.35f
    @Volatile var minTracking = 0.3f

    // Adaptive padding belongs to the graph whose temporal tracking produced
    // it. A restart must search afresh, not inherit a retired graph's mode.
    private class Graph {
        val gate = HandGraphGate()
        val owner = CameraFrameOwner()
        var tracked = false
        var trackedPadded = false
        var bigLostAt = 0L
        var alternate = false
        var lastBig = false
    }
    @Volatile var paddedFrames = 0L
        private set
    @Volatile var plainFrames = 0L
        private set

    /** How each frame in the graph was made: [modelW, modelH, padL, padT, scale]. */
    private val geometry = ConcurrentHashMap<Long, HandSubmission>()

    // The producer can read this from a different thread than submission.
    @Volatile private var lastSubmitAt = 0L
    private val submitted = ConcurrentHashMap<Long, LongArray>()
    private var results = 0L
    private var lastRateAt = 0L
    @Volatile var rateHz = 0.0
        private set
    @Volatile var inferenceMs = 0.0
        private set
    /**
     * Frame age at the analyser (capture to arrival) and the preparation
     * (the analysis thread's start to submit; before 2026-11-17 it ran from
     * the frame's arrival on the GL thread, so it held the passthrough draw
     * and the plane copy too), ms, smoothed.
     */
    @Volatile var ageMs = 0.0
        private set
    @Volatile var prepMs = 0.0
        private set
    /** The input's own build (planes or bitmap to the model's input), ms, smoothed: part of [prepMs]. */
    @Volatile var convertMs = 0.0
        private set
    @Volatile var dropped = 0L
        private set
    @Volatile var throttled = 0L
        private set
    @Volatile var stalls = 0L
        private set
    @Volatile var errors = 0L
        private set
    @Volatile var rebuilds = 0L
        private set
    @Volatile var lastError: String? = null
        private set

    /**
     * Where a hand frame's time goes, the median of the last 32 frames:
     * queue, from the frame reaching the app to
     * the model taking it (the analysis thread's wait and the input's
     * build); infer, from the model taking it to its result (MediaPipe's
     * graph: the GPU delegate's share of a GPU the compositor also draws on
     * shows here).
     */
    private val queueRing = Ring()
    private val inferRing = Ring()

    private class Ring {
        private val v = DoubleArray(32)
        private var n = 0
        @Synchronized fun add(x: Double) {
            v[n % v.size] = x
            n++
        }
        @Synchronized fun median(): Double? {
            val k = minOf(n, v.size)
            if (k == 0) return null
            val s = v.copyOf(k)
            s.sort()
            return Math.round(s[k / 2] * 10) / 10.0
        }
    }

    /** The delegate the running landmarker was built with (the GPU can be refused). */
    @Volatile var activeDelegate = "none"
        private set

    /** Intrinsics of the upright analysis image, set by the camera module. */
    @Volatile var intrinsics: Map<String, Any?>? = null

    /** The hand's pixels for the occlusion, from the same frames. */
    private val segmenter = HandSegmenter(context, messenger)

    /** The trained hand models behind the Developer switches (all off by default). */
    val models = HandModels(context, messenger)

    init {
        EventChannel(messenger, "orion/hands").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                sink = events
                Thread { ensure() }.start()
            }

            override fun onCancel(arguments: Any?) {
                sink = null
            }
        })
        MethodChannel(messenger, "orion/hands/control").setMethodCallHandler { call, result ->
            when (call.method) {
                // The clock Dart compares its own with, for capture-to-pointer latency.
                "clock" -> result.success(SystemClock.elapsedRealtimeNanos())
                "intrinsics" -> result.success(intrinsics)
                "stats" -> result.success(stats())
                "configure" -> {
                    val d = (call.argument<String>("delegate") ?: delegate).lowercase()
                    val n = call.argument<Int>("numHands") ?: numHands
                    call.argument<Number>("maxHz")?.let { maxHz = it.toDouble() }
                    call.argument<Int>("inputMaxSide")?.let { inputMaxSide = it }
                    call.argument<Boolean>("fastPrep")?.let { fastPrep = it }
                    call.argument<Boolean>("padFit")?.let { padFit = it }
                    call.argument<Number>("stallMs")?.let { stallMs = it.toLong() }
                    call.argument<Boolean>("segment")?.let { segmenter.enabled = it }
                    call.argument<Number>("segThreshold")?.let { segmenter.threshold = it.toFloat() }
                    call.argument<Number>("pad")?.let { pad = it.toDouble().coerceIn(0.0, 1.0) }
                    call.argument<String>("padMode")?.let { if (it in setOf("adaptive", "always", "off")) padMode = it }
                    val det = call.argument<Number>("minDetect")?.toFloat()?.coerceIn(0.05f, 0.95f) ?: minDetect
                    val pres = call.argument<Number>("minPresence")?.toFloat()?.coerceIn(0.05f, 0.95f) ?: minPresence
                    val trk = call.argument<Number>("minTracking")?.toFloat()?.coerceIn(0.05f, 0.95f) ?: minTracking
                    val confChanged = det != minDetect || pres != minPresence || trk != minTracking
                    minDetect = det
                    minPresence = pres
                    minTracking = trk
                    val nm = when (call.argument<String>("model")) {
                        "lite" -> "lite"
                        "full" -> "full"
                        else -> model
                    }
                    val modelChanged = nm != model
                    model = nm
                    val nd = if (d == "gpu") "gpu" else "cpu"
                    val nn = n.coerceIn(1, 2)
                    val rebuild = nd != delegate || nn != numHands || confChanged || modelChanged
                    delegate = nd
                    numHands = nn
                    if (rebuild) Thread { rebuild("configure") }.start()
                    result.success(stats())
                }
                else -> result.notImplemented()
            }
        }
    }

    fun stats(): Map<String, Any?> = mapOf(
        "rateHz" to rateHz, "inferenceMs" to inferenceMs, "ageMs" to ageMs, "prepMs" to prepMs,
        "queueMs" to queueRing.median(), "inferMs" to inferRing.median(),
        "convertMs" to convertMs, "fastPrep" to fastPrep, "padFit" to padFit,
        "dropped" to dropped, "throttled" to throttled, "stalls" to stalls, "errors" to errors,
        "rebuilds" to rebuilds, "lastError" to lastError,
        "delegate" to delegate, "activeDelegate" to activeDelegate, "numHands" to numHands,
        "maxHz" to maxHz, "inputMaxSide" to inputMaxSide, "model" to model,
        "pad" to pad, "padMode" to padMode, "paddedFrames" to paddedFrames, "plainFrames" to plainFrames,
        "minDetect" to minDetect, "minPresence" to minPresence, "minTracking" to minTracking,
    ) + segmenter.stats()

    private fun rebuild(why: String, expected: Graph? = null) {
        synchronized(lock) {
            if (disposed || (expected != null && graph !== expected)) return
            close()
            ensure()
        }
    }

    private fun ensure() {
        synchronized(lock) {
            if (disposed || landmarker != null) return
            val want = if (delegate == "gpu") Delegate.GPU else Delegate.CPU
            fun open(wanted: Delegate) {
                val next = Graph()
                try {
                    val lm = build(wanted, next)
                    landmarker = lm
                    graph = next
                    activeDelegate = if (wanted == Delegate.GPU) "gpu" else "cpu"
                } catch (e: Throwable) {
                    next.gate.retire()
                    next.owner.invalidate()
                    throw e
                }
            }
            try {
                open(want)
            } catch (e: Throwable) {
                if (want == Delegate.GPU) {
                    try {
                        open(Delegate.CPU)
                    } catch (e2: Throwable) {
                        fail(e2)
                        return
                    }
                } else {
                    fail(e)
                    return
                }
            }
            rebuilds++
        }
    }

    private fun fail(e: Throwable) {
        // Also the x86_64 emulator, where MediaPipe ships no native library.
        lastError = e.message
        main.post { sink?.error("hands", e.message, null) }
    }

    private fun close() {
        // Invalidate before the blocking vendor close: old callbacks, including
        // a delayed error, cannot release or publish into a replacement graph.
        val old = graph
        graph = null
        old?.gate?.retire()
        old?.owner?.invalidate()
        try {
            landmarker?.close()
        } catch (_: Throwable) {}
        landmarker = null
        activeDelegate = "none"
        submitted.clear()
        geometry.clear()
    }

    private fun build(delegate: Delegate, ownerGraph: Graph): HandLandmarker {
        val base = BaseOptions.builder()
            .setModelAssetPath(if (model == "lite") "hand_landmarker_lite.task" else "hand_landmarker.task")
            .setDelegate(delegate)
            .build()
        val options = HandLandmarker.HandLandmarkerOptions.builder()
            .setBaseOptions(base)
            .setRunningMode(RunningMode.LIVE_STREAM)
            .setNumHands(numHands)
            // Lower than MediaPipe's 0.5 (2026-11-16): a close, cut palm
            // scores low at detection, and a hand moving toward the camera
            // grows fast, so its box overlaps the last one less (tracking is
            // that overlap); the shell's own gate (handedness score, points in
            // the picture) still decides what may press.
            .setMinHandDetectionConfidence(minDetect)
            .setMinHandPresenceConfidence(minPresence)
            .setMinTrackingConfidence(minTracking)
            .setResultListener { result, input -> onResult(ownerGraph, result, input) }
            .setErrorListener { e ->
                // MediaPipe supplies no frame timestamp here. We cannot tell
                // whether the failing frame's tensors are still in use, so
                // retire this graph through the producer's recovery path.
                if (ownerGraph.gate.fail()) {
                    ownerGraph.owner.invalidate()
                    errors++
                    lastError = e.message
                }
            }
            .build()
        return HandLandmarker.createFromOptions(context, options)
    }

    /**
     * Whether the analyser should build a bitmap for the hands from this
     * frame: a listener and a landmarker exist, no frame is in the graph, and
     * the rate cap allows one.
     */
    fun wantsFrame(): Boolean {
        val current = graph ?: return false
        if (disposed || sink == null || landmarker == null) return false
        val now = SystemClock.elapsedRealtime()
        if (current.gate.requestRecovery(now, stallMs)) {
            val failed = current.gate.isFailed()
            if (!failed) stalls++
            current.owner.invalidate()
            Thread { rebuild(if (failed) "model error" else "stall", current) }.start()
            return false
        }
        if (!current.gate.acceptsFrame()) {
            dropped++
            return false
        }
        val hz = maxHz
        if (hz > 0 && SystemClock.elapsedRealtime() - lastSubmitAt < 1000.0 / hz - 4) {
            throttled++
            return false
        }
        return true
    }

    /**
     * Called on the analysis thread with the upright RGBA frame (the CameraX
     * path), after [wantsFrame] said yes. [frameTimeMs] is the camera
     * timestamp (MediaPipe needs it monotonic); [captureNs] and [arrivedNs]
     * are the capture and analyser-arrival times on the elapsedRealtime clock.
     */
    fun detect(bitmap: Bitmap, frameTimeMs: Long, captureNs: Long, arrivedNs: Long,
               owner: CameraFrameOwner? = null, frameLens: Map<String, Any?>? = null) {
        if (owner != null && !owner.isActive()) return
        submit(frameTimeMs, captureNs, arrivedNs, arrivedNs, maxOf(bitmap.width, bitmap.height), owner = owner, capturedLens = frameLens) { p, maxSide -> makeInput(bitmap, p, maxSide) }
    }

    /**
     * The ARCore path: the CPU image's planes, turned upright by [rotation]
     * (clockwise). With [fastPrep] the model's input is built from them in
     * one pass; otherwise as before (an ARGB bitmap, then [makeInput]).
     */
    fun detectYuv(yuv: YuvCopy, rotation: Int, frameTimeMs: Long, captureNs: Long, arrivedNs: Long, startNs: Long = arrivedNs, viewportBasis: Map<String, Any?>? = null,
                  owner: CameraFrameOwner? = null, frameLens: Map<String, Any?>? = null) {
        if (owner != null && !owner.isActive()) return
        submit(frameTimeMs, captureNs, arrivedNs, startNs, maxOf(yuv.width, yuv.height), viewportBasis, owner, frameLens) { p, maxSide ->
            if (fastPrep) inputs.build(yuv, rotation, p, maxSide) else makeInput(yuv.toBitmap(rotation), p, maxSide)
        }
    }

    private val inputs = HandInputBuilder()

    private fun submit(frameTimeMs: Long, captureNs: Long, arrivedNs: Long, startNs: Long,
                       pictureSide: Int, viewportBasis: Map<String, Any?>? = null,
                       owner: CameraFrameOwner? = null, capturedLens: Map<String, Any?>? = null, make: (pad: Double, maxSide: Int) -> Pair<Bitmap, DoubleArray>) {
        // The caller asked wantsFrame() first; the slot claim below still
        // guards the one-frame rule.
        if (sink == null || (owner != null && !owner.isActive())) return
        synchronized(lock) {
            if (disposed || (owner != null && !owner.isActive())) return
            val lm = landmarker ?: return
            val current = graph ?: return
            var ts = frameTimeMs
            if (ts <= lastTimestampMs) ts = lastTimestampMs + 1
            // The advisory wantsFrame() check doesn't reserve a slot.
            val now = SystemClock.elapsedRealtime()
            if (!current.gate.claim(ts, now)) {
                dropped++
                return
            }
            lastTimestampMs = ts
            lastSubmitAt = now
            val padded = when (padMode) {
                "always" -> pad > 0
                "off" -> false
                else -> pad > 0 && when {
                    // A tracked hand keeps the input it was found in (its
                    // box from the last frame is in that input's terms).
                    current.tracked -> current.trackedPadded
                    // A big hand was just lost: look for it padded.
                    current.bigLostAt > 0 && now - current.bigLostAt < 1000 -> true
                    // Searching: plain and padded frames in turn, so far and
                    // close hands are both found.
                    else -> {
                        current.alternate = !current.alternate
                        current.alternate
                    }
                }
            }
            // The padded input is by default the picture's own size: the
            // picture is scaled into its middle (downscale first, then pad),
            // so only 0.31 of its px are converted and the model gets 1.2 MB,
            // not the 4 MB of a 1152 x 864 input.
            val plainMax = inputMaxSide
            val maxSide = if (!padded) plainMax else if (padFit) pictureSide else plainMax
            val c0 = SystemClock.elapsedRealtimeNanos()
            val (input, geo) = try {
                make(if (padded) pad else 0.0, maxSide)
            } catch (e: Throwable) {
                current.gate.finish(ts)
                errors++
                lastError = e.message
                return
            }
            convertMs = convertMs * 0.9 + (SystemClock.elapsedRealtimeNanos() - c0) / 1e6 * 0.1
            if (padded) paddedFrames++ else plainFrames++
            if (!current.owner.isActive() || (owner != null && !owner.isActive())) {
                current.gate.finish(ts)
                return
            }
            val legacyLens = if (owner != null) capturedLens else intrinsics
            val snapshot = if (viewportBasis == null) legacyLens
                else (legacyLens ?: emptyMap()) + ("viewportBasis" to viewportBasis)
            val frameOwner = if (owner == null) current.owner else CameraFrameOwner(owner, current.owner)
            geometry[ts] = HandSubmission(geo, snapshot, frameOwner)
            if (geometry.size > 32) geometry.keys.sorted().take(geometry.size - 16).forEach { geometry.remove(it) }
            val submitNs = SystemClock.elapsedRealtimeNanos()
            if (captureNs > 0) ageMs = ageMs * 0.9 + (arrivedNs - captureNs) / 1e6 * 0.1
            // From the analysis thread taking the frame to the model (the GL
            // thread's own part, the plane copy, is cam_cpu_ms).
            prepMs = prepMs * 0.9 + (submitNs - startNs) / 1e6 * 0.1
            if (arrivedNs > 0) queueRing.add((submitNs - arrivedNs) / 1e6)
            submitted[ts] = longArrayOf(captureNs, arrivedNs, submitNs)
            if (submitted.size > 32) submitted.keys.sorted().take(submitted.size - 16).forEach { submitted.remove(it) }
            try {
                val image: MPImage = BitmapImageBuilder(input).build()
                lm.detectAsync(image, ts)
            } catch (e: Exception) {
                // A synchronous model failure may follow a partial enqueue.
                // Do not admit another frame until the graph is rebuilt.
                current.gate.fail()
                current.owner.invalidate()
                submitted.remove(ts)
                geometry.remove(ts)
                errors++
                lastError = e.message
            }
        }
    }

    /**
     * The model's input from the camera picture: [p] of its size added in
     * black on every side, the whole scaled so its longest side is at most
     * [maxSide] (0: no cap). Returns the input and [modelW, modelH, padL,
     * padT, scale] (camera_geometry.dart, HandInputGeometry.padded).
     */
    private fun makeInput(src: Bitmap, p: Double, maxSide: Int): Pair<Bitmap, DoubleArray> {
        val pw = src.width * (1 + 2 * p)
        val ph = src.height * (1 + 2 * p)
        val k = if (maxSide > 0) minOf(1.0, maxSide / maxOf(pw, ph)) else 1.0
        val mw = Math.round(pw * k).toInt()
        val mh = Math.round(ph * k).toInt()
        val padL = src.width * p * k
        val padT = src.height * p * k
        val geo = doubleArrayOf(mw.toDouble(), mh.toDouble(), padL, padT, k)
        if (p == 0.0 && k == 1.0) return Pair(src, geo)
        if (p == 0.0) return Pair(Bitmap.createScaledBitmap(src, mw, mh, true), geo)
        val out = Bitmap.createBitmap(mw, mh, Bitmap.Config.ARGB_8888)
        out.eraseColor(Color.BLACK)
        val dst = RectF(padL.toFloat(), padT.toFloat(), (padL + src.width * k).toFloat(), (padT + src.height * k).toFloat())
        Canvas(out).drawBitmap(src, null, dst, filterPaint)
        return Pair(out, geo)
    }

    private val filterPaint = Paint(Paint.FILTER_BITMAP_FLAG)

    private fun onResult(current: Graph, result: HandLandmarkerResult, input: MPImage) {
        // Hold the slot through adaptive policy updates and input bitmap copies.
        // Otherwise the next frame may be built using stale tracking state.
        val ts = result.timestampMs()
        val submittedFrame = HandSubmission.take(current.gate, geometry, ts) ?: return
        try {
            consumeResult(current, submittedFrame, result, input)
        } finally {
            current.gate.finish(ts)
        }
    }

    private fun consumeResult(current: Graph, submittedFrame: HandSubmission, result: HandLandmarkerResult, input: MPImage) {
        val owner = submittedFrame.owner
        if (owner != null && !owner.isActive()) {
            submitted.remove(result.timestampMs())
            return
        }
        fun publish(action: () -> Unit) {
            if (owner == null) action() else owner.publish(action)
        }
        // Keep the calibration from submission, even if autofocus or the
        // camera session changed while MediaPipe was processing this frame.
        val geo = submittedFrame.geometry
        val frameLens = submittedFrame.lens
        val doneNs = SystemClock.elapsedRealtimeNanos()
        val now = SystemClock.uptimeMillis()
        results++
        if (lastRateAt == 0L) lastRateAt = now
        if (now - lastRateAt >= 1000) {
            rateHz = results * 1000.0 / (now - lastRateAt)
            results = 0
            lastRateAt = now
        }
        val times = submitted.remove(result.timestampMs())
        // The pad policy: is a hand tracked, in which input, and was a lost
        // hand big (over half the picture's height, or at its edge)?
        val found = result.landmarks().isNotEmpty()
        if (found) {
            var top = 1f
            var bottom = 0f
            var left = 1f
            var right = 0f
            for (q in result.landmarks()[0]) {
                top = minOf(top, q.y()); bottom = maxOf(bottom, q.y()); left = minOf(left, q.x()); right = maxOf(right, q.x())
            }
            // In camera picture fractions.
            val camH = (geo[1] - 2 * geo[3])
            val camW = (geo[0] - 2 * geo[2])
            val hFrac = (bottom - top) * geo[1] / camH
            val l = (left * geo[0] - geo[2]) / camW
            val r = (right * geo[0] - geo[2]) / camW
            val t = (top * geo[1] - geo[3]) / camH
            val b = (bottom * geo[1] - geo[3]) / camH
            current.lastBig = hFrac > 0.55 || l < 0.03 || r > 0.97 || t < 0.03 || b > 0.97
            if (!current.tracked) current.trackedPadded = geo[2] > 0.0
        } else if (current.tracked && current.lastBig) {
            current.bigLostAt = SystemClock.elapsedRealtime()
        }
        current.tracked = found
        val captureNs = times?.get(0) ?: 0L
        val arrivedNs = times?.get(1) ?: 0L
        val submitNs = times?.get(2) ?: 0L
        // Model time on one clock: submitted to returned.
        if (submitNs > 0) inferRing.add((doneNs - submitNs) / 1e6)
        if (submitNs > 0) inferenceMs = if (inferenceMs == 0.0) (doneNs - submitNs) / 1e6 else inferenceMs * 0.8 + (doneNs - submitNs) / 1e6 * 0.2
        val hands = ArrayList<Map<String, Any>>()
        val viewHands = ArrayList<FloatArray>()
        val landmarks = result.landmarks()
        val world = result.worldLandmarks()
        val handed = result.handednesses()
        for (i in landmarks.indices) {
            val pts = DoubleArray(landmarks[i].size * 3)
            for ((j, p) in landmarks[i].withIndex()) {
                pts[j * 3] = p.x().toDouble()
                pts[j * 3 + 1] = p.y().toDouble()
                pts[j * 3 + 2] = p.z().toDouble()
            }
            val hand = HashMap<String, Any>()
            hand["landmarks"] = pts
            // The native compositor's hand mask takes them here, not through
            // Dart.
            if (pts.size >= 63) viewHands.add(HandFeed.toView(pts, geo, frameLens))
            if (i < world.size) {
                val w = DoubleArray(world[i].size * 3)
                for ((j, p) in world[i].withIndex()) {
                    w[j * 3] = p.x().toDouble()
                    w[j * 3 + 1] = p.y().toDouble()
                    w[j * 3 + 2] = p.z().toDouble()
                }
                hand["world"] = w
            }
            if (i < handed.size && handed[i].isNotEmpty()) {
                hand["hand"] = handed[i][0].categoryName()
                hand["score"] = handed[i][0].score().toDouble()
            } else {
                hand["hand"] = "Unknown"
                hand["score"] = 0.0
            }
            hands.add(hand)
        }
        // The hands' box for the segmenter: the landmarks' bounds grown by a
        // fifth of their size on each side.
        if ((owner == null || owner.isActive()) && landmarks.isNotEmpty() && segmenter.wants()) {
            var l = 1f; var t = 1f; var r = 0f; var b = 0f
            for (hand in landmarks) for (q in hand) {
                l = minOf(l, q.x()); t = minOf(t, q.y()); r = maxOf(r, q.x()); b = maxOf(b, q.y())
            }
            val gw = (r - l) * 0.2f
            val gh = (b - t) * 0.2f
            try {
                // A copy: the input bitmaps are pooled and reused (HandInputBuilder).
                val frame = BitmapExtractor.extract(input)
                segmenter.submit(
                    frame.copy(Bitmap.Config.ARGB_8888, false), l - gw, t - gh, r + gw, b + gh, captureNs,
                    mapOf("intrinsics" to frameLens, "input" to mapOf("modelW" to geo[0], "modelH" to geo[1], "padL" to geo[2], "padT" to geo[3], "scale" to geo[4])),
                    owner,
                )
            } catch (e: Throwable) {
                // The hands never stop for the occlusion.
                segmenter.enabled = false
            }
        }
        fun postNative(view: List<FloatArray>) = publish {
            HandFeed.post(captureNs, view, frameLens = frameLens, calibrated = handProjection, owner = owner)
        }
        // The trained models, only when a Developer switch is on: they post the result.
        val withModels = models.active
        if (!withModels) postNative(viewHands)
        val payload = HashMap<String, Any?>()
        payload["hands"] = hands
        payload["t"] = result.timestampMs()
        payload["width"] = input.width
        payload["height"] = input.height
        payload["rateHz"] = rateHz
        payload["inferenceMs"] = inferenceMs
        payload["captureNs"] = captureNs
        payload["arrivedNs"] = arrivedNs
        payload["submitNs"] = submitNs
        payload["resultNs"] = doneNs
        payload["dropped"] = dropped
        payload["ageMs"] = ageMs
        payload["prepMs"] = prepMs
        payload["delegate"] = activeDelegate
        payload["intrinsics"] = frameLens
        payload["input"] = mapOf("modelW" to geo[0], "modelH" to geo[1], "padL" to geo[2], "padT" to geo[3], "scale" to geo[4])
        if (withModels) {
            val post: (HashMap<String, Any?>, List<FloatArray>) -> Unit = { p, v ->
                postNative(v)
                main.post {
                    publish {
                        p["sentNs"] = SystemClock.elapsedRealtimeNanos()
                        sink?.success(p)
                    }
                }
            }
            val taken = try {
                if (owner != null && !owner.isActive()) return
                models.submit(hands, geo, frameLens, captureNs, BitmapExtractor.extract(input), payload, viewHands, post, owner)
            } catch (e: Throwable) {
                false
            }
            if (taken) return
            postNative(viewHands)
        }
        main.post {
            publish {
                payload["sentNs"] = SystemClock.elapsedRealtimeNanos()
                sink?.success(payload)
            }
        }
    }

    fun dispose() {
        disposed = true
        sink = null
        synchronized(lock) { close() }
        segmenter.dispose()
        models.dispose()
    }

    companion object {
        private const val TAG = "OrionHands"
    }
}
