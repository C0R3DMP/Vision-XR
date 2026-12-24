package dev.orion.vision

import android.content.ComponentName
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import rikka.shizuku.Shizuku
import java.util.concurrent.Executors

/**
 * The Shizuku route (M3b): native apps on a virtual display owned by the
 * shell, input through `input -d`. Off unless the settings switch is on,
 * Shizuku is installed and running, and the user granted this app.
 */
class ShizukuModule(
    private val activity: FlutterActivity,
    private val textures: TextureRegistry,
    messenger: BinaryMessenger,
    private val spatialInput: NativeSpatialInputGate,
) {
    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    @Volatile private var service: IOrionShell? = null
    private var pendingPermission: MethodChannel.Result? = null
    private val windows = HashMap<String, NativeWindow>()

    private class NativeWindow(val id: String, val producer: TextureRegistry.SurfaceProducer, val displayId: Int, val width: Int, val height: Int) {
        @Volatile var live = true
    }

    private val args = Shizuku.UserServiceArgs(ComponentName(activity.packageName, OrionShellService::class.java.name))
        .daemon(false)
        .processNameSuffix("shell")
        .debuggable(false)
        .version(2)

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName, binder: IBinder) {
            service = IOrionShell.Stub.asInterface(binder)
        }

        override fun onServiceDisconnected(name: ComponentName) {
            service = null
            for (w in windows.values) w.live = false
        }
    }

    private val permissionListener = Shizuku.OnRequestPermissionResultListener { _, grantResult ->
        pendingPermission?.success(grantResult == PackageManager.PERMISSION_GRANTED)
        pendingPermission = null
    }

    init {
        try {
            Shizuku.addRequestPermissionResultListener(permissionListener)
        } catch (_: Throwable) {}
        MethodChannel(messenger, "orion/shizuku").setMethodCallHandler { call, result ->
            try {
                handle(call.method, call.arguments as? Map<*, *> ?: emptyMap<String, Any>(), result)
            } catch (e: Throwable) {
                result.error("shizuku", e.message, null)
            }
        }
    }

    private fun status(): Map<String, Any?> {
        val installed = try {
            activity.packageManager.getPackageInfo("moe.shizuku.privileged.api", 0); true
        } catch (e: Exception) {
            false
        }
        val alive = try {
            Shizuku.pingBinder()
        } catch (t: Throwable) {
            false
        }
        val granted = alive && try {
            Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED
        } catch (t: Throwable) {
            false
        }
        return mapOf("installed" to installed, "running" to alive, "granted" to granted, "bound" to (service != null))
    }

    private fun handle(method: String, args: Map<*, *>, result: MethodChannel.Result) {
        when (method) {
            "status" -> result.success(status())
            "requestPermission" -> {
                if (!Shizuku.pingBinder()) {
                    result.success(false); return
                }
                if (Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED) {
                    result.success(true); return
                }
                pendingPermission = result
                Shizuku.requestPermission(SHIZUKU_REQUEST)
            }
            "bind" -> {
                if (service != null) {
                    result.success(true); return
                }
                Shizuku.bindUserService(this.args, connection)
                // The binder arrives on the main thread a moment later.
                main.postDelayed({ result.success(service != null) }, 1500)
            }
            "exec" -> {
                // Arbitrary shell input is not an allowed tagged bypass.
                val permit = spatialInput.legacyPermit()
                val s = service
                if (permit == null) {
                    result.error("spatial_input_closed", "shell input unavailable in tagged mode", null)
                    return
                }
                io.execute {
                    val out = try {
                        if (s != null && service === s && spatialInput.permits(permit, android.os.SystemClock.elapsedRealtimeNanos())) {
                            s.exec(args["command"] as String)
                        } else "error: input owner retired"
                    } catch (e: Throwable) {
                        "error: ${e.message ?: "shell command failed"}"
                    }
                    main.post { result.success(out) }
                }
            }
            "createWindow" -> createWindow(args, result)
            "destroyWindow" -> {
                val id = args["id"] as String
                windows.remove(id)?.let { w ->
                    w.live = false
                    io.execute {
                        try {
                            service?.releaseDisplay(w.displayId)
                        } catch (_: Throwable) {}
                        main.post { w.producer.release() }
                    }
                }
                result.success(null)
            }
            "input" -> {
                // External shell gestures cannot safely cancel an already
                // running input process. Tagged external input stays off.
                val permit = spatialInput.legacyPermit()
                val s = service
                if (permit == null) {
                    result.error("spatial_input_closed", "external tagged input not supported", null)
                    return
                }
                val w = windows[args["id"] as String] ?: run {
                    result.error("unknown_window", "no native window", null); return
                }
                val kind = args["kind"] as String
                val cmd = when (kind) {
                    "tap" -> "input -d ${w.displayId} tap ${px(args["x"], w.width)} ${px(args["y"], w.height)}"
                    "swipe" -> "input -d ${w.displayId} swipe ${px(args["x1"], w.width)} ${px(args["y1"], w.height)} ${px(args["x2"], w.width)} ${px(args["y2"], w.height)} ${(args["ms"] as? Number)?.toInt() ?: 300}"
                    "text" -> "input -d ${w.displayId} text '${(args["text"] as String).replace("'", "'\\''").replace(" ", "%s")}'"
                    "key" -> "input -d ${w.displayId} keyevent ${args["keycode"]}"
                    else -> null
                }
                if (cmd == null) {
                    result.error("bad_kind", kind, null); return
                }
                io.execute {
                    val out = try {
                        if (s != null && service === s && w.live &&
                            spatialInput.permits(permit, android.os.SystemClock.elapsedRealtimeNanos())) {
                            s.exec(cmd)
                        } else "error: input owner retired"
                    } catch (e: Throwable) {
                        "error: ${e.message ?: "external input failed"}"
                    }
                    main.post { result.success(out) }
                }
            }
            else -> result.notImplemented()
        }
    }

    /** Single executor sentinel: any already-running input must return
     * before the exact freeze can be acknowledged. No fake cancellation.
     */
    fun drainSpatial(key: NativeSpatialInputGate.Freeze, done: (Boolean) -> Unit) {
        if (!spatialInput.isFrozen(key)) { done(false); return }
        try {
            io.execute { main.post { done(spatialInput.ackExternal(key)) } }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            done(false)
        }
    }

    private fun px(v: Any?, size: Int): Int = (((v as? Number)?.toDouble() ?: 0.5) * size).toInt().coerceIn(0, size - 1)

    private fun createWindow(args: Map<*, *>, result: MethodChannel.Result) {
        val s = service ?: run {
            result.error("not_bound", "Shizuku service not bound", null); return
        }
        val id = args["id"] as String
        val pkg = args["package"] as String
        val width = (args["width"] as Number).toInt()
        val height = (args["height"] as Number).toInt()
        val dpi = (args["dpi"] as? Number)?.toInt() ?: 320
        val producer = textures.createSurfaceProducer()
        producer.setSize(width, height)
        val surface = producer.surface
        io.execute {
            var allocated = -1
            try {
                val displayId = s.createDisplay(surface, width, height, dpi, "orion-native-$id")
                if (displayId <= 0) {
                    main.post {
                        producer.release()
                        result.error("display", "a shell context and an allowed secondary display are required", null)
                    }
                    return@execute
                }
                allocated = displayId
                val w = NativeWindow(id, producer, displayId, width, height)
                producer.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
                    override fun onSurfaceAvailable() {
                        io.execute {
                            try {
                                s.setDisplaySurface(displayId, producer.surface)
                            } catch (_: Throwable) {}
                        }
                    }

                    override fun onSurfaceCleanup() = Unit
                })
                // The launcher activity of the package, then the launch onto our display.
                val resolved = s.exec("cmd package resolve-activity --brief -c android.intent.category.LAUNCHER $pkg | tail -n 1").trim()
                val component = if (resolved.contains("/")) resolved else pkg
                val launch = s.exec("am start -W --display $displayId -n $component")
                check(launchAccepted(launch)) { "Android did not confirm the secondary display launch" }
                main.post {
                    windows.put(id, w)?.live = false
                    result.success(mapOf("textureId" to producer.id(), "displayId" to displayId, "launch" to launch.trim()))
                }
            } catch (t: Throwable) {
                if (allocated > 0) {
                    try { s.releaseDisplay(allocated) } catch (_: Exception) {}
                }
                main.post {
                    producer.release()
                    result.error("shizuku", t.message, null)
                }
            }
        }
    }

    fun dispose() {
        for (w in windows.values) {
            w.live = false
            try {
                service?.releaseDisplay(w.displayId)
            } catch (_: Throwable) {}
            w.producer.release()
        }
        windows.clear()
        try {
            Shizuku.removeRequestPermissionResultListener(permissionListener)
            if (service != null) Shizuku.unbindUserService(args, connection, true)
        } catch (_: Throwable) {}
        io.shutdown()
    }

    companion object {
        private const val TAG = "OrionShizuku"
        private const val SHIZUKU_REQUEST = 7002
    }
}

// A "Starting" line is printed even on rejected launches. Require the
// completion status from am start -W and reject contradictory output.
internal fun launchAccepted(output: String): Boolean {
    val lines = output.lineSequence().map { it.trim() }
    return lines.any { it == "Status: ok" } && lines.none {
        it.startsWith("Error", ignoreCase = true) || it.contains("Exception") ||
            it.contains("Permission Denial", ignoreCase = true) ||
            (it.startsWith("Status:") && it != "Status: ok")
    }
}
