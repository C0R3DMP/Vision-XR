package dev.orion.vision

import android.app.Activity
import android.content.Context
import android.os.Build
import android.os.PowerManager
import android.os.Process
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Android's performance hints (ADPF) for the frame and the camera, the
 * display's frame rate and the sustained performance mode.
 *
 * - Hint sessions: "ui" (the main thread, which runs Dart's UI work since
 *   Flutter merged the platform and UI threads), "raster" (Flutter's raster
 *   thread, found by name in /proc/self/task) with a 16.7 ms target, and
 *   "camera" (ARCore's GL thread and the hands' prep thread) with the camera
 *   frame's 33.3 ms. The actual durations are reported as they are measured:
 *   the camera's every frame here, the frame's in the batches Flutter gives
 *   its frame timings in (about once a second in a release build), so the
 *   scheduler sees the real load and can raise the right cores' clocks
 *   instead of guessing. No app can lift the kernel's thermal limits: the
 *   hints move work to the right cores within them.
 * - Surface.setFrameRate(60, fixed source) on Flutter's surface, beside the
 *   preferred display mode MainActivity already picks.
 * - The sustained performance mode, when the phone supports it, only on
 *   `perf:set sustained=on` (it caps the clocks for steadiness).
 *
 * Every step fails open and logs why (tag OrionPerf).
 */
class PerfHints(private val activity: Activity, messenger: BinaryMessenger) {
    private val manager = workHints(activity)
    private val sessions = HashMap<String, OwnedWorkSession>()
    private val tids = HashMap<String, IntArray>()
    private val reported = HashMap<String, Long>()
    @Volatile var enabled = true
        private set
    private var frameRateSet = "not tried"
    private var frameRateTarget = 60f

    // Main thread; both votes follow the governor, not a permanent fixed 60.
    fun setTargetRate(hz: Float) {
        frameRateTarget = hz
        if (Build.VERSION.SDK_INT >= 30) {
            surfaceHolder?.let { applyFrameRate(it) }
        }
    }

    @androidx.annotation.RequiresApi(30)
    private fun applyFrameRate(holder: SurfaceHolder) {
        if (!disposed && holder.surface.isValid) try {
            holder.surface.setFrameRate(frameRateTarget, Surface.FRAME_RATE_COMPATIBILITY_DEFAULT)
            frameRateSet = "$frameRateTarget requested"
        } catch (e: Throwable) {
            frameRateSet = "refused: ${e.message}"
        }
    }
    private val worker = java.util.concurrent.Executors.newSingleThreadExecutor { r -> Thread(r, "orion-perf-hints") }
    private val lock = Any()
    private var sustained = false
    @Volatile private var disposed = false
    private val channel = MethodChannel(messenger, "orion/perf")
    private var surfaceHolder: SurfaceHolder? = null
    private var surfaceCallback: SurfaceHolder.Callback? = null

    init {
        instance = this
        channel.setMethodCallHandler { call, result ->
            if (disposed) {
                result.error("perf", "Performance hints no longer active", null)
                return@setMethodCallHandler
            }
            when (call.method) {
                "start" -> result.success(startFrameSessions())
                "report" -> {
                    // Durations in ns, oldest first: [ui...], [raster...]; sent
                    // to the sessions on a worker, never on the platform thread
                    // (which also runs Dart's UI work).
                    val ui = call.argument<List<Number>>("ui")
                    val raster = call.argument<List<Number>>("raster")
                    try {
                        worker.execute {
                            report("ui", ui)
                            report("raster", raster)
                        }
                    } catch (_: java.util.concurrent.RejectedExecutionException) {
                        // Activity disposal can win after the report was queued.
                    }
                    result.success(null)
                }
                "enable" -> {
                    enabled = call.argument<Boolean>("on") ?: true
                    if (!enabled) closeAll() else startFrameSessions()
                    result.success(stats())
                }
                "sustained" -> {
                    val on = call.argument<Boolean>("on") ?: false
                    result.success(setSustained(on))
                }
                "stats" -> result.success(stats())
                else -> result.notImplemented()
            }
        }
        hookFrameRate()
    }

    fun stats(): Map<String, Any?> = synchronized(lock) { mapOf(
        "adpf" to (manager != null),
        "enabled" to enabled,
        "sessions" to sessions.keys.sorted(),
        "tids" to tids.mapValues { it.value.toList() },
        "reports" to HashMap(reported),
        "frameRate" to frameRateSet,
        "sustainedSupported" to sustainedSupported(),
        "sustained" to sustained,
    ) }

    /** The threads of this process whose name contains [part], from /proc. */
    private fun threadsNamed(part: String): IntArray {
        val out = ArrayList<Int>()
        try {
            File("/proc/self/task").listFiles()?.forEach { t ->
                val name = try { File(t, "comm").readText().trim() } catch (e: Throwable) { "" }
                if (name.contains(part)) t.name.toIntOrNull()?.let { out.add(it) }
            }
        } catch (_: Throwable) {}
        return out.toIntArray()
    }

    private fun startFrameSessions(): Map<String, Any?> {
        if (!enabled) return stats()
        // Dart's UI work: Flutter's own UI thread when it has one ("1.ui"),
        // else the main thread (the platform and UI threads merged).
        val ui = threadsNamed(".ui")
        open("ui", if (ui.isNotEmpty()) ui else intArrayOf(Process.myPid()), FRAME_NS)
        val raster = threadsNamed("raster")
        if (raster.isNotEmpty()) open("raster", raster, FRAME_NS)
        return stats()
    }

    /** The camera's session: ARCore's GL thread and the hands' prep thread. */
    fun startCamera(threads: IntArray) {
        if (!enabled) return
        val t = threads.filter { it > 0 }.toIntArray()
        if (t.isEmpty()) return
        synchronized(lock) {
            if (disposed || !enabled || (tids["camera"]?.contentEquals(t) == true && sessions.containsKey("camera"))) return
            open("camera", t, CAMERA_NS)
        }
    }

    private fun open(name: String, threads: IntArray, targetNs: Long) = synchronized(lock) {
        if (disposed || !enabled) return@synchronized
        val m = manager ?: return@synchronized
        try {
            sessions.remove(name)?.close()
            val s = m.createHintSession(threads, targetNs)
            if (s == null) {
                return@synchronized
            }
            sessions[name] = OwnedWorkSession(s)
            tids[name] = threads
        } catch (_: Throwable) {}
    }

    private fun report(name: String, ns: List<Number>?) {
        val s = synchronized(lock) { if (disposed || !enabled) null else sessions[name] } ?: return
        if (ns == null) return
        try {
            var count = 0
            for (v in ns) if (s.report(v.toLong())) count++
            synchronized(lock) {
                if (sessions[name] === s) reported[name] = (reported[name] ?: 0L) + count
            }
        } catch (e: Throwable) {
            synchronized(lock) {
                if (sessions[name] === s) runCatching { sessions.remove(name)?.close() }
            }
        }
    }

    /** One camera frame's work (the GL thread and the prep), ns. */
    fun reportCamera(ns: Long) {
        val s = synchronized(lock) { if (disposed || !enabled) null else sessions["camera"] } ?: return
        try {
            if (s.report(ns)) synchronized(lock) {
                if (sessions["camera"] === s) reported["camera"] = (reported["camera"] ?: 0L) + 1
            }
        } catch (e: Throwable) {
            synchronized(lock) {
                if (sessions["camera"] === s) runCatching { sessions.remove("camera")?.close() }
            }
        }
    }

    private fun closeAll() = synchronized(lock) {
        for (s in sessions.values) try { s.close() } catch (_: Throwable) {}
        sessions.clear()
    }

    fun dispose() {
        disposed = true
        enabled = false
        if (instance === this) {
            instance = null
            channel.setMethodCallHandler(null)
        }
        surfaceCallback?.let { surfaceHolder?.removeCallback(it) }
        surfaceCallback = null
        surfaceHolder = null
        worker.shutdownNow()
        closeAll()
    }

    private fun sustainedSupported(): Boolean = try {
        (activity.getSystemService(Context.POWER_SERVICE) as PowerManager).isSustainedPerformanceModeSupported
    } catch (e: Throwable) {
        false
    }

    private fun setSustained(on: Boolean): Map<String, Any?> {
        if (on && !sustainedSupported()) {
        } else {
            activity.runOnUiThread { if (!disposed) activity.window.setSustainedPerformanceMode(on) }
            sustained = on
        }
        return stats()
    }

    /** Surface.setFrameRate(60) on Flutter's SurfaceView once its surface exists. */
    private fun hookFrameRate() {
        if (Build.VERSION.SDK_INT < 30) {
            frameRateSet = "needs Android 11"
            return
        }
        activity.window.decorView.post {
            if (disposed) return@post
            val sv = findSurfaceView(activity.window.decorView)
            if (sv == null) {
                frameRateSet = "no SurfaceView (texture render mode)"
                return@post
            }
            val apply = { holder: SurfaceHolder -> applyFrameRate(holder) }
            if (sv.holder.surface?.isValid == true) apply(sv.holder)
            val callback = object : SurfaceHolder.Callback {
                override fun surfaceCreated(holder: SurfaceHolder) = apply(holder)
                override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}
                override fun surfaceDestroyed(holder: SurfaceHolder) {}
            }
            surfaceHolder = sv.holder
            surfaceCallback = callback
            sv.holder.addCallback(callback)
        }
    }

    private fun findSurfaceView(v: View): SurfaceView? {
        if (v is SurfaceView) return v
        if (v is ViewGroup) for (i in 0 until v.childCount) findSurfaceView(v.getChildAt(i))?.let { return it }
        return null
    }

    companion object {
        private const val TAG = "OrionPerf"
        const val FRAME_NS = 16_666_667L
        const val CAMERA_NS = 33_333_333L
        @Volatile private var current: java.lang.ref.WeakReference<PerfHints>? = null
        fun forActivity(owner: Activity): PerfHints? =
            instance?.takeIf { it.activity === owner && !it.disposed }
        private var instance: PerfHints?
            get() = current?.get()
            private set(value) { current = value?.let { java.lang.ref.WeakReference(it) } }
    }
}
