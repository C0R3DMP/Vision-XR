package dev.orion.vision

import android.app.Activity
import android.os.Build
import android.os.PerformanceHintManager
import android.view.Display
import androidx.annotation.RequiresApi
import androidx.core.content.ContextCompat

// Keep the activity's own display on Android 11+, including null after detachment.
// On Android 10 AndroidX uses the activity's WindowManager.
internal val Activity.orionDisplay: Display?
    get() = if (Build.VERSION.SDK_INT >= 30) display else ContextCompat.getDisplayOrDefault(this)

// No API 31 classes in the signatures of PerfHints or either interface.
internal fun interface WorkHints {
    fun createHintSession(threads: IntArray, targetNs: Long): WorkSession?
}

internal interface WorkSession {
    fun reportActualWorkDuration(ns: Long)
    fun close()
}

internal fun workHints(activity: Activity): WorkHints? {
    if (Build.VERSION.SDK_INT < 31) return null
    return try {
        Api31Hints.connect(activity)
    } catch (_: RuntimeException) {
        null
    }
}

@RequiresApi(31)
private class Api31Hints(private val manager: PerformanceHintManager) : WorkHints {
    override fun createHintSession(threads: IntArray, targetNs: Long): WorkSession? {
        val session = manager.createHintSession(threads, targetNs) ?: return null
        return object : WorkSession {
            override fun reportActualWorkDuration(ns: Long) = session.reportActualWorkDuration(ns)
            override fun close() = session.close()
        }
    }

    companion object {
        fun connect(activity: Activity): WorkHints? =
            activity.getSystemService(PerformanceHintManager::class.java)?.let { Api31Hints(it) }
    }
}
