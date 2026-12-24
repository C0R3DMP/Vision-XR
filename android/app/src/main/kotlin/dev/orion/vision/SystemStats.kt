package dev.orion.vision

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.PowerManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * The phone's heat for the performance governor (lib/app/perf_governor.dart):
 * the thermal status and the thermal headroom, sampled once a second on its
 * own thread. Dart reads the last sample over "orion/system". The numbers
 * stay in memory: nothing is written to a file and nothing is sent anywhere.
 */
object SystemStats {
    @Volatile private var cached: Map<String, Any?> = emptyMap()
    private var thread: HandlerThread? = null
    // PowerManager.getThermalHeadroom must not be sampled more often
    // than every 10 seconds. Preserve the last sample between status polls.
    private var headroomAt = -1L
    private var cachedHeadroom: Float? = null

    fun attach(context: Context, messenger: BinaryMessenger) {
        start(context.applicationContext)
        MethodChannel(messenger, "orion/system").setMethodCallHandler { call, result ->
            when (call.method) {
                "stats" -> result.success(cached)
                else -> result.notImplemented()
            }
        }
    }

    private fun start(context: Context) {
        if (thread != null) return
        val t = HandlerThread("orion-system-stats").also { it.start() }
        thread = t
        val h = Handler(t.looper)
        h.post(object : Runnable {
            override fun run() {
                try {
                    cached = sample(context)
                } catch (_: Throwable) {
                    // The governor keeps its last value.
                }
                h.postDelayed(this, 1000)
            }
        })
    }

    private fun sample(context: Context): Map<String, Any?> {
        val out = mutableMapOf<String, Any?>()
        val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
        out["thermal"] = when (pm.currentThermalStatus) {
            PowerManager.THERMAL_STATUS_NONE -> "none"
            PowerManager.THERMAL_STATUS_LIGHT -> "light"
            PowerManager.THERMAL_STATUS_MODERATE -> "moderate"
            PowerManager.THERMAL_STATUS_SEVERE -> "severe"
            PowerManager.THERMAL_STATUS_CRITICAL -> "critical"
            PowerManager.THERMAL_STATUS_EMERGENCY -> "emergency"
            PowerManager.THERMAL_STATUS_SHUTDOWN -> "shutdown"
            else -> "unknown"
        }
        if (Build.VERSION.SDK_INT >= 30) {
            val now = android.os.SystemClock.elapsedRealtime()
            if (headroomAt < 0 || now - headroomAt >= 10_000L) {
                headroomAt = now
                cachedHeadroom = try {
                    pm.getThermalHeadroom(10).takeIf { it.isFinite() && it >= 0f }
                } catch (_: RuntimeException) { null }
            }
            cachedHeadroom?.let { out["thermal_headroom"] = Math.round(it * 100) / 100.0 }
        }
        return out
    }
}
