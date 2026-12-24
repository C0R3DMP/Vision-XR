package dev.orion.vision

import android.content.Context
import android.graphics.Bitmap
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import com.google.mediapipe.framework.image.BitmapImageBuilder
import com.google.mediapipe.framework.image.ByteBufferExtractor
import com.google.mediapipe.tasks.core.BaseOptions
import com.google.mediapipe.tasks.core.Delegate
import com.google.mediapipe.tasks.vision.core.RunningMode
import com.google.mediapipe.tasks.vision.imagesegmenter.ImageSegmenter
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import java.nio.ByteOrder
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * The hand's pixels for the occlusion: MediaPipe's
 * selfie multiclass segmenter run on a square crop around the tracked hands
 * of the same analysis frame the landmarks came from. Its body-skin
 * confidence becomes the alpha of a small RGBA image (white), sent to Dart
 * with the crop's place in the image, so the shell draws the passthrough
 * through it. One crop in flight; a busy segmenter drops the frame.
 */
class HandSegmenter(private val context: Context, messenger: BinaryMessenger) {
    private val main = Handler(Looper.getMainLooper())
    private val exec = Executors.newSingleThreadExecutor { r -> Thread(r, "orion-handseg").apply { priority = Thread.NORM_PRIORITY - 1 } }
    private val busy = AtomicBoolean(false)
    private var segmenter: ImageSegmenter? = null
    private var sink: EventChannel.EventSink? = null
    @Volatile var enabled = true
    /** The confidence that maps to half alpha; edges above it are kept (an inward feather). */
    @Volatile var threshold = 0.55f
    @Volatile var segMs = 0.0
        private set
    @Volatile var rateHz = 0.0
        private set
    @Volatile var failed: String? = null
        private set
    private var count = 0
    private var rateAt = 0L
    private var errors = 0

    init {
        EventChannel(messenger, "orion/hands/mask").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                sink = events
            }

            override fun onCancel(arguments: Any?) {
                sink = null
            }
        })
    }

    /**
     * The segmenter, built once. Any failure (no model in the assets, no
     * delegate, a missing native library) is logged once and leaves the
     * occlusion on the landmark silhouette: Dart draws that when no mask
     * comes.
     */
    private fun ensure(): ImageSegmenter? {
        segmenter?.let { return it }
        if (failed != null) return null
        try {
            context.assets.openFd("selfie_multiclass_256x256.tflite").close()
        } catch (e: Throwable) {
            failed = "model missing"
            return null
        }
        for (d in listOf(Delegate.GPU, Delegate.CPU)) {
            try {
                val base = BaseOptions.builder().setModelAssetPath("selfie_multiclass_256x256.tflite").setDelegate(d).build()
                val opts = ImageSegmenter.ImageSegmenterOptions.builder()
                    .setBaseOptions(base)
                    .setRunningMode(RunningMode.IMAGE)
                    .setOutputConfidenceMasks(true)
                    .setOutputCategoryMask(false)
                    .build()
                segmenter = ImageSegmenter.createFromOptions(context, opts)
                return segmenter
            } catch (_: Throwable) {}
        }
        failed = "no delegate"
        return null
    }

    /**
     * Segments the hands of [frame] inside the normalised box [l], [t], [r],
     * [b] (the landmarks' bounds, grown by the caller). Runs on its own thread;
     * returns at once.
     */
    /** Whether a frame given now would be taken (on, listened to, not busy). */
    fun wants(): Boolean = enabled && sink != null && !busy.get()

    fun submit(frame: Bitmap, l: Float, t: Float, r: Float, b: Float, captureNs: Long, meta: Map<String, Any?> = emptyMap(), owner: CameraFrameOwner? = null) {
        if (!enabled || sink == null || (owner != null && !owner.isActive())) return
        if (!busy.compareAndSet(false, true)) return
        exec.execute {
            try {
                if (owner == null || owner.isActive()) run(frame, l, t, r, b, captureNs, meta, owner)
            } catch (e: Throwable) {
                // Ten failures turn the segmentation off (the silhouette stays).
                errors++
                if (errors >= 10) {
                    enabled = false
                    failed = "failed $errors times: ${e.message}"
                }
            } finally {
                busy.set(false)
            }
        }
    }

    private fun run(frame: Bitmap, l: Float, t: Float, r: Float, b: Float, captureNs: Long, meta: Map<String, Any?>, owner: CameraFrameOwner?) {
        val seg = ensure() ?: return
        val w = frame.width
        val h = frame.height
        // A square crop in px (the model is square), clamped to the image.
        val cx = (l + r) / 2 * w
        val cy = (t + b) / 2 * h
        var side = maxOf((r - l) * w, (b - t) * h)
        side = side.coerceIn(48f, minOf(w, h).toFloat())
        val x0 = (cx - side / 2).coerceIn(0f, w - side).toInt()
        val y0 = (cy - side / 2).coerceIn(0f, h - side).toInt()
        val s = side.toInt()
        val t0 = SystemClock.elapsedRealtimeNanos()
        val crop = Bitmap.createBitmap(frame, x0, y0, s, s)
        val res = seg.segment(BitmapImageBuilder(crop).build())
        val masks = res.confidenceMasks().orElse(null) ?: return
        if (masks.size < 3) return
        // Classes: 0 background, 1 hair, 2 body skin, 3 face skin, 4 clothes, 5 others.
        val m = masks[2]
        val mw = m.width
        val mh = m.height
        val buf = ByteBufferExtractor.extract(m).order(ByteOrder.nativeOrder()).asFloatBuffer()
        val out = ByteArray(mw * mh * 4)
        val lo = threshold - 0.12f
        val hi = threshold + 0.12f
        for (i in 0 until mw * mh) {
            val c = buf.get(i)
            // A short ramp around the threshold: crisp edges, a pixel of feather.
            val a = ((c - lo) / (hi - lo)).coerceIn(0f, 1f)
            val v = (a * 255f + 0.5f).toInt()
            out[i * 4] = 255.toByte()
            out[i * 4 + 1] = 255.toByte()
            out[i * 4 + 2] = 255.toByte()
            out[i * 4 + 3] = v.toByte()
        }
        val ms = (SystemClock.elapsedRealtimeNanos() - t0) / 1e6
        segMs = if (segMs == 0.0) ms else segMs * 0.8 + ms * 0.2
        count++
        val now = SystemClock.elapsedRealtime()
        if (rateAt == 0L) rateAt = now
        if (now - rateAt >= 1000) {
            rateHz = count * 1000.0 / (now - rateAt)
            count = 0
            rateAt = now
        }
        val payload = mapOf(
            "rgba" to out, "w" to mw, "h" to mh,
            "l" to x0.toDouble() / w, "t" to y0.toDouble() / h,
            "r" to (x0 + s).toDouble() / w, "b" to (y0 + s).toDouble() / h,
            "captureNs" to captureNs, "segMs" to ms,
        ) + meta
        main.post {
            if (owner == null) sink?.success(payload) else owner.publish { sink?.success(payload) }
        }
    }

    fun stats(): Map<String, Any?> = mapOf("segMs" to segMs, "segHz" to rateHz, "segEnabled" to enabled, "segFailed" to failed, "segErrors" to errors)

    fun dispose() {
        try {
            exec.execute {
                try {
                    segmenter?.close()
                } catch (_: Throwable) {}
                segmenter = null
            }
            exec.shutdown()
        } catch (_: Throwable) {}
    }

    companion object {
        private const val TAG = "OrionHandSeg"
    }
}
