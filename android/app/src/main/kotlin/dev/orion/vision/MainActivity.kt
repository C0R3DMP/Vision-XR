package dev.orion.vision

import android.Manifest
import android.content.pm.PackageManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Bundle
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import android.view.KeyEvent
import android.view.WindowManager
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * The one activity. Flutter draws both eyes; the Kotlin modules behind the
 * channels give it the camera texture, the head pose, the hands, the web
 * windows and the keys.
 */
class MainActivity : FlutterActivity() {
    private lateinit var camera: CameraModule
    private lateinit var head: HeadSensors
    private lateinit var webWindows: WebWindowModule
    private lateinit var shizuku: ShizukuModule
    @Volatile private lateinit var nativeSpatialInput: NativeSpatialInputGate
    private lateinit var audio: AudioModule
    private lateinit var perf: PerfHints
    private lateinit var compositor: NativeCompositor
    private var keySink: EventChannel.EventSink? = null
    private val powerManager by lazy { getSystemService(Context.POWER_SERVICE) as android.os.PowerManager }
    private var thermalForeground = false
    private var thermalNotice = false
    private var workPaused = false
    private var unregisterTrialBack: (() -> Unit)? = null
    private val trialHandler by lazy { android.os.Handler(mainLooper) }
    private var trialWatchdog: Runnable? = null

    private fun cancelTrialWatchdog() {
        trialWatchdog?.let { trialHandler.removeCallbacks(it) }
        trialWatchdog = null
    }

    /** Android owns escape, even when the Dart event loop or input is frozen. */
    @androidx.annotation.RequiresApi(33)
    private object TrialBackApi {
        fun register(activity: MainActivity, exit: () -> Unit): () -> Unit {
            val callback = android.window.OnBackInvokedCallback { exit() }
            activity.onBackInvokedDispatcher.registerOnBackInvokedCallback(
                android.window.OnBackInvokedDispatcher.PRIORITY_OVERLAY, callback)
            return { activity.onBackInvokedDispatcher.unregisterOnBackInvokedCallback(callback) }
        }
    }

    private fun endTaggedTrial(session: Long, reason: String): Boolean {
        if (!::nativeSpatialInput.isInitialized) return false
        val owner = nativeSpatialInput
        val terminal = owner.endTrial(session) ?: return false
        android.util.Log.i(TAG, "TAGGED_TRIAL_EXIT " + reason)
        android.widget.Toast.makeText(this,"XR trial ended. Reopen the app for normal mode.",android.widget.Toast.LENGTH_LONG).show()
        // Seal admission before cancelling any queued work. Drain is a
        // bounded best effort: failure is never treated as an ACK or reopen.
        cancelTrialWatchdog()
        try { unregisterTrialBack?.invoke() } catch (_: RuntimeException) {}
        unregisterTrialBack = null
        val handler = trialHandler
        val finishOnce = java.util.concurrent.atomic.AtomicBoolean()
        val close = Runnable {
            if (finishOnce.compareAndSet(false,true) && nativeSpatialInput === owner) {
                finish()
            }
        }
        handler.postDelayed(close,1000L)
        try {
            if (::webWindows.isInitialized) {
                webWindows.freezeSpatial(terminal)
                webWindows.stopMicrophoneRequests()
            }
            if (::shizuku.isInitialized) shizuku.drainSpatial(terminal) { handler.post(close) }
            else handler.post(close)
        } finally {
            pauseWork()
            if (::compositor.isInitialized) compositor.leave("tagged trial ended")
        }
        return true
    }

    @Suppress("DEPRECATION")
    override fun onBackPressed() {
        if (::nativeSpatialInput.isInitialized && nativeSpatialInput.trialArmed()) {
            if (nativeSpatialInput.trialEnding()) finish()
            else endTaggedTrial(nativeSpatialInput.bridgeSession,"system Back")
            return
        }
        super.onBackPressed()
    }

    // Thermal suspension is synchronous. Activity.onPause may follow later,
    // but must not stop the same modules a second time (or restart them).
    private fun pauseWork() {
        if (workPaused) return
        workPaused = true
        if (::nativeSpatialInput.isInitialized) nativeSpatialInput.retireTagged()
        if (::compositor.isInitialized) compositor.onActivityPause()
        if (::camera.isInitialized) camera.onPause()
        if (::head.isInitialized) head.pause()
        if (::webWindows.isInitialized) webWindows.pause()
    }
    private val thermalListener = android.os.PowerManager.OnThermalStatusChangedListener { status ->
        // A phone is worn directly against the face in XR. Do not wait
        // for critical throttling after a severe status is reported.
        if (thermalForeground && status >= android.os.PowerManager.THERMAL_STATUS_SEVERE) suspendForHeat(status)
    }

    private fun suspendForHeat(status: Int) {
        if (!thermalForeground || thermalNotice) return
        thermalNotice = true
        android.util.Log.w(TAG, "THERMAL_SUSPEND status=$status (intentional, not an exception)")
        android.widget.Toast.makeText(this, "Orion paused: phone too hot. Remove the headset and let the phone cool before reopening.", android.widget.Toast.LENGTH_LONG).show()
        // Stop expensive work before waiting for the lifecycle callback.
        // Reopening while hot is blocked again by onResume.
        if (::webWindows.isInitialized) webWindows.stopMicrophoneRequests()
        pauseWork()
        if (!moveTaskToBack(true)) finish()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        val textures = flutterEngine.renderer
        // The wearer's keys (Android Keystore) and the phone's heat for the performance governor.
        SecureStore.attach(this, messenger)
        SystemStats.attach(this, messenger)

        camera = CameraModule(this, textures, messenger)
        head = HeadSensors(this, messenger)
        val inputOwner = NativeSpatialInputGate(java.util.function.LongSupplier { android.os.SystemClock.elapsedRealtimeNanos() })
        nativeSpatialInput = inputOwner
        val webOwner = WebWindowModule(this, textures, messenger, inputOwner) { permissionResult == null }
        val externalOwner = ShizukuModule(this, textures, messenger, inputOwner)
        webWindows = webOwner
        shizuku = externalOwner
        val spatialInputChannel = MethodChannel(messenger, "orion/spatial_input")
        spatialInputChannel.setMethodCallHandler { call, result ->
            if (nativeSpatialInput !== inputOwner) {
                result.error("spatial_input_owner", "retired bridge session", null)
                return@setMethodCallHandler
            }
            when (call.method) {
                "session" -> result.success(mapOf("bridgeSession" to inputOwner.bridgeSession))
                "armTrial" -> {
                    val a = call.arguments as? Map<*, *>
                    val session = NativeSpatialInputGate.exactPositive(a?.get("bridgeSession"))
                    if (session == null || workPaused || !thermalForeground || isFinishing ||
                        !inputOwner.armTrial(session)) result.success(null)
                    else {
                        try {
                            if (android.os.Build.VERSION.SDK_INT >= 33) {
                                unregisterTrialBack = TrialBackApi.register(this) {
                                    endTaggedTrial(session,"system Back")
                                }
                            }
                            trialWatchdog = Runnable {
                                endTaggedTrial(session,"startup watchdog")
                            }.also { trialHandler.postDelayed(it,10000L) }
                            android.widget.Toast.makeText(this,"XR trial active. Use system Back to exit.",android.widget.Toast.LENGTH_LONG).show()
                            result.success(mapOf("bridgeSession" to session, "phase" to "trialArmed"))
                        } catch (_: RuntimeException) {
                            endTaggedTrial(session,"Back registration failed")
                            result.success(null)
                        }
                    }
                }
                "endTrial" -> {
                    val a = call.arguments as? Map<*, *>
                    val session = NativeSpatialInputGate.exactPositive(a?.get("bridgeSession"))
                    result.success(session != null && endTaggedTrial(session,"Dart abort"))
                }
                "freeze" -> {
                    val args = call.arguments as? Map<*, *>
                    val bridge = NativeSpatialInputGate.exactPositive(args?.get("bridgeSession"))
                    val epoch = NativeSpatialInputGate.exactPositive(args?.get("epoch"))
                    val key = if (bridge != null && epoch != null) inputOwner.freeze(bridge, epoch) else null
                    if (key == null) {
                        result.error("spatial_input_owner", "invalid or retired freeze", null)
                    } else {
                        val webDrained = webOwner.freezeSpatial(key)
                        externalOwner.drainSpatial(key) { externalDrained ->
                            val exact = nativeSpatialInput === inputOwner && inputOwner.isFrozen(key)
                            result.success(mapOf(
                                "bridgeSession" to bridge, "epoch" to epoch,
                                "phase" to if (exact && webDrained && externalDrained && inputOwner.drained(key)) "drained" else "incomplete",
                                "webDrained" to (exact && webDrained),
                                "externalDrained" to (exact && externalDrained),
                            ))
                        }
                    }
                }
                "thaw", "refresh" -> {
                    val a = call.arguments as? Map<*, *>
                    val bridge = NativeSpatialInputGate.exactPositive(a?.get("bridgeSession"))
                    val inputEpoch = NativeSpatialInputGate.exactPositive(a?.get("inputEpoch"))
                    val session = NativeSpatialInputGate.exactPositive(a?.get("session"))
                    val generation = NativeSpatialInputGate.exactPositive(a?.get("generation"))
                    val cameraEpoch = NativeSpatialInputGate.exactPositive(a?.get("cameraEpoch"))
                    val revision = NativeSpatialInputGate.exactPositive(a?.get("cameraRevision"))
                    val ordinal = NativeSpatialInputGate.exactPositive(a?.get("latchOrdinal"))
                    val capture = NativeSpatialInputGate.exactPositive(a?.get("captureNs"))
                    val pose = NativeSpatialInputGate.exactPositive(a?.get("uiPoseNs"))
                    val presented = NativeSpatialInputGate.exactPositive(a?.get("presentedNs"))
                    if (!::compositor.isInitialized || !inputOwner.trialArmed() || inputOwner.trialEnding() ||
                        bridge == null || inputEpoch == null || session == null || generation == null || cameraEpoch == null || revision == null ||
                        ordinal == null || capture == null || pose == null || presented == null ||
                        a?.get("mode") != "natural") {
                        result.error("presentation_unavailable","invalid actual receipt identity",null)
                    } else {
                        compositor.settleTaggedNatural(inputOwner,bridge,inputEpoch,session,generation,cameraEpoch,revision,
                            ordinal,capture,pose,presented,call.method == "refresh") { ack, permit ->
                            if (nativeSpatialInput !== inputOwner || ack == null || permit == null ||
                                !inputOwner.permits(permit,android.os.SystemClock.elapsedRealtimeNanos())) {
                                if (permit != null) compositor.taggedPermitExpired(permit)
                                result.success(null)
                            } else {
                                webOwner.armSpatialPermit(permit)
                                cancelTrialWatchdog()
                                result.success(ack)
                            }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
        audio = AudioModule(this, messenger)
        perf = PerfHints(this, messenger)
        compositor = NativeCompositor(this, flutterEngine.renderer)
        compositor.cameraProjection = camera.cameraProjection
        compositor.handProjection = camera.handProjection
        compositor.cameraHook = { target -> camera.nativeTarget = target }
        val compositorChannel = MethodChannel(messenger, "orion/compositor")
        compositor.onLegacyViewportPresented = { epoch ->
            compositorChannel.invokeMethod("legacyViewportPresented", mapOf("epoch" to epoch.toString()))
        }
        compositor.onProjectionPresented = { stamp ->
            compositorChannel.invokeMethod("projectionPresented", mapOf(
                "source" to "arcore-rear-upright",
                "epoch" to stamp.basis.epoch.toString(),
                "revision" to stamp.basis.revision.toString(),
                "captureNs" to stamp.captureNs.toString(),
            ))
        }
        compositor.onTaggedNaturalPresented = { receipt ->
            compositorChannel.invokeMethod("taggedNaturalPresented", receipt)
        }
        compositor.onTaggedNaturalRetired = { retired, permit ->
            if (nativeSpatialInput === inputOwner) {
                if (permit != null) webOwner.cancelRetiredSpatialPermit(permit)
                spatialInputChannel.invokeMethod("taggedNaturalRetired",retired)
                if (inputOwner.trialArmed()) endTaggedTrial(inputOwner.bridgeSession,"native presentation retired")
            }
        }
        webOwner.onSpatialPermitExpired = { permit -> compositor.taggedPermitExpired(permit) }
        compositor.onAutoOff = { reason ->
            compositorChannel.invokeMethod("autoOff", mapOf("reason" to reason))
            if (inputOwner.trialArmed()) endTaggedTrial(inputOwner.bridgeSession,"compositor lost")
        }
        compositorChannel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    // Null when it is on, else why not.
                    "enter" -> result.success(compositor.enter(compositorParams(call.arguments as Map<*, *>)))
                    "update" -> {
                        compositor.update(compositorParams(call.arguments as Map<*, *>))
                        result.success(null)
                    }
                    // Deliberately no Dart activation yet: proof requires a
                    // real GL owner and an exact already-drained native fence.
                    "taggedNaturalOwner" -> compositor.taggedNaturalOwner { result.success(it) }
                    "prepareTaggedNatural" -> {
                        val a = call.arguments as? Map<*, *>
                        val bridge = NativeSpatialInputGate.exactPositive(a?.get("bridgeSession"))
                        val inputEpoch = NativeSpatialInputGate.exactPositive(a?.get("inputEpoch"))
                        val session = NativeSpatialInputGate.exactPositive(a?.get("session"))
                        val generation = NativeSpatialInputGate.exactPositive(a?.get("generation"))
                        val cameraEpoch = NativeSpatialInputGate.exactPositive(a?.get("cameraEpoch"))
                        val revision = NativeSpatialInputGate.exactPositive(a?.get("cameraRevision"))
                        val key = if (bridge != null && inputEpoch != null) inputOwner.drainedExact(bridge,inputEpoch) else null
                        if (nativeSpatialInput !== inputOwner || !inputOwner.trialArmed() ||
                            inputOwner.trialEnding() || key == null || session == null ||
                            generation == null || cameraEpoch == null || revision == null || a?.get("mode") != "natural") {
                            result.error("geometry_prepare", "invalid owner or drain", null)
                        } else {
                            compositor.prepareTaggedNatural(session,generation,cameraEpoch,revision,inputOwner,key,
                                { nativeSpatialInput === inputOwner }) { ok ->
                                result.success(mapOf(
                                    "phase" to if (ok) "prepared" else "rejected",
                                    "bridgeSession" to key.session, "inputEpoch" to key.epoch,
                                    "session" to session, "generation" to generation,
                                    "cameraEpoch" to cameraEpoch, "cameraRevision" to revision, "mode" to "natural",
                                ))
                            }
                        }
                    }
                    "leave" -> {
                        compositor.leave(call.argument<String>("reason") ?: "asked")
                        result.success(null)
                    }
                    "stats" -> result.success(compositor.stats() + mapOf("arRunning" to camera.arRunning))
                    "debugFail" -> {
                        compositor.debugFail = call.argument<String>("kind")
                        result.success(null)
                    }
                    // The hands in front of the windows.
                    "handMask" -> {
                        compositor.hands.tun = handMaskTun(call.arguments as Map<*, *>)
                        result.success(null)
                    }
                    "overlay" -> {
                        val a = call.arguments as Map<*, *>
                        compositor.overlay = NativeCompositor.Overlay(
                            ((a["poseUs"] as? Number)?.toLong() ?: 0L) * 1000,
                            floats(a["cursors"]),
                            floats(a["rings"]),
                            floats(a["hints"]),
                        )
                        result.success(null)
                    }
                    "debugCamera" -> result.success(compositor.debugCamera(call.argument<String>("path")))
                    "fakeHands" -> {
                        // hands:fake: the synthetic hands in the passthrough's
                        // frame, as the hand model's would come.
                        val a = call.arguments as Map<*, *>
                        if (compositor.debugCameraOn) {
                            // The debug camera posts its picture's own hands.
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        val list = (a["hands"] as? List<*>)?.map { floats(it) }?.filter { it.size >= 42 } ?: emptyList()
                        HandFeed.post((a["captureNs"] as? Number)?.toLong() ?: android.os.SystemClock.elapsedRealtimeNanos(), list)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Throwable) {
                result.error("compositor", e.message, null)
            }
        }

        EventChannel(messenger, "orion/keys").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                keySink = events
            }

            override fun onCancel(arguments: Any?) {
                keySink = null
            }
        })

        MethodChannel(messenger, "orion/shell").setMethodCallHandler { call, result ->
            when (call.method) {
                "externalFilesDir" -> result.success(getExternalFilesDir(null)?.absolutePath)
                "requestPermissions" -> requestRuntimePermissions(result)
                // The setup screen's links (where a key is made): the phone's own browser, https only.
                "openUrl" -> {
                    val url = call.argument<String>("url") ?: ""
                    val ok = url.startsWith("https://") && try {
                        startActivity(Intent(Intent.ACTION_VIEW, android.net.Uri.parse(url)))
                        true
                    } catch (_: Exception) {
                        false
                    }
                    result.success(ok)
                }
                "keepScreenOn" -> {
                    val on = call.argument<Boolean>("on") ?: true
                    if (on) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    result.success(null)
                }
                "refreshRate" -> {
                    val hz = call.argument<Number>("hz")?.toFloat() ?: 60f
                    val virtual = call.argument<Boolean>("virtualEnvironment") ?: false
                    if (::camera.isInitialized) camera.colorVisible = !virtual
                    result.success(setRefreshRate(hz))
                }
                "displayInfo" -> {
                    val metrics = resources.displayMetrics
                    val screen = orionDisplay
                    result.success(
                        mapOf(
                            "widthPx" to metrics.widthPixels,
                            "heightPx" to metrics.heightPixels,
                            "xdpi" to metrics.xdpi,
                            "ydpi" to metrics.ydpi,
                            "density" to metrics.density,
                            "rotation" to (screen?.rotation ?: 0),
                            "refreshHz" to (screen?.refreshRate ?: 60f),
                            "sdkInt" to android.os.Build.VERSION.SDK_INT,
                            "model" to android.os.Build.MODEL,
                        ) + panelInfo(),
                    )
                }
                else -> result.notImplemented()
            }
        }
    }

    /**
     * The whole panel and where the app's window sits on it, so the lens
     * centres can be placed around the glass's own centre (the viewer
     * geometry, lib/core/viewer.dart).
     */
    private fun panelInfo(): Map<String, Int> {
        if (android.os.Build.VERSION.SDK_INT < 30) return emptyMap()
        val panel = windowManager.maximumWindowMetrics.bounds
        val win = windowManager.currentWindowMetrics.bounds
        return mapOf(
            "panelWidthPx" to panel.width(),
            "panelHeightPx" to panel.height(),
            "windowLeftPx" to win.left,
            "windowTopPx" to win.top,
        )
    }

    private var permissionResult: MethodChannel.Result? = null

    private fun floats(v: Any?): FloatArray = when (v) {
        is DoubleArray -> FloatArray(v.size) { v[it].toFloat() }
        is FloatArray -> v
        is List<*> -> FloatArray(v.size) { (v[it] as? Number)?.toFloat() ?: 0f }
        else -> FloatArray(0)
    }

    /** The hand mask's tunables from Dart (HandTunables `ncOcclusion*`). */
    private fun handMaskTun(m: Map<*, *>): HandOcclusion.Tun {
        val d = HandOcclusion.Tun()
        fun f(k: String, def: Float) = (m[k] as? Number)?.toFloat() ?: def
        fun b(k: String, def: Boolean) = m[k] as? Boolean ?: def
        return HandOcclusion.Tun(
            enabled = b("enabled", d.enabled),
            width = f("width", d.width),
            dilation = f("dilation", d.dilation),
            slope = f("slope", d.slope),
            bias = f("bias", d.bias),
            gain = f("gain", d.gain),
            clampLogit = f("clamp", d.clampLogit),
            stepPx = f("stepPx", d.stepPx),
            lumLo = f("lumLo", d.lumLo),
            lumHi = f("lumHi", d.lumHi),
            core = f("core", d.core),
            sigma = f("sigma", d.sigma),
            forearm = b("forearm", d.forearm),
            thr = f("thr", d.thr),
            colour = b("colour", d.colour),
            fadeMs = f("fadeMs", d.fadeMs),
            maxLeadMs = f("maxLeadMs", d.maxLeadMs),
            budgetMs = f("budgetMs", d.budgetMs),
            quality = (m["quality"] as? Number)?.toInt() ?: d.quality,
            scale = ((m["scale"] as? Number)?.toInt() ?: d.scale).coerceIn(1, 8),
            edge = b("edge", d.edge),
        )
    }

    /** The compositor's parameters from Dart (logical px; NativeCompositor.Params). */
    private fun compositorParams(a: Map<*, *>): NativeCompositor.Params {
        fun f(v: Any?) = (v as Number).toFloat()
        fun fa(v: Any?) = (v as List<*>).map { f(it) }.toFloatArray()
        val eyes = (a["eyes"] as List<*>).map { e ->
            val m = e as Map<*, *>
            val axis = fa(m["axis"])
            NativeCompositor.Eye(axis[0], axis[1], f(m["focal"]), fa(m["camRect"]), m["lens"]?.let { fa(it) })
        }
        return NativeCompositor.Params(
            eyeW = f(a["eyeW"]), eyeH = f(a["eyeH"]), dpr = f(a["dpr"]),
            eyes = eyes,
            rollSign = (a["rollSign"] as Number).toDouble(),
            camLatencyNs = ((a["camLatencyMs"] as Number).toDouble() * 1e6).toLong(),
            predictNs = ((a["predictMs"] as Number? ?: 0).toDouble() * 1e6).toLong(),
            nativeCamera = a["nativeCamera"] == true,
            flipCam = a["flipCam"] == true,
            flipUi = a["flipUi"] == true,
            rec = (a["rec"] as? Map<*, *>)?.let { r ->
                val frame = fa(r["frame"])
                val axis = fa(r["axis"])
                RecordGeometry(frame[0], frame[1], axis[0], axis[1], fa(r["camRect"]), f(r["interLensM"]), f(r["noseTan"]))
            },
            recordStrip = a["recordStrip"] != false,
            requestedProjectionEpoch = (a["projectionEpoch"] as? String)?.toLongOrNull()?.coerceAtLeast(0L) ?: 0L,
            acceptedProjectionEpoch = (a["acceptedProjectionEpoch"] as? String)?.toLongOrNull()?.coerceAtLeast(0L) ?: 0L,
            acceptedProjectionRevision = (a["acceptedProjectionRevision"] as? String)?.toLongOrNull()?.coerceAtLeast(0L) ?: 0L,
            retiringProjectionEpoch = (a["retiringProjectionEpoch"] as? String)?.toLongOrNull()?.coerceAtLeast(0L) ?: 0L,
            environmentMode = EnvironmentMode.parse(a["environmentMode"]),
        )
    }

    /**
     * Asks the display for the mode of the current resolution whose refresh
     * rate is nearest the sustainable 30–60 fps target. The S22 Ultra runs at
     * 120 Hz by default; the headset view cannot fill 8.3 ms frames, and a
     * fixed 60 Hz paces evenly and costs less power and heat.
     */
    private fun setRefreshRate(hz: Float): Float {
        // Surface votes request the intended production cadence; on a 60/120
        // panel 30fps is a software cap, not necessarily a real display mode.
        val target = hz.takeIf { it.isFinite() && it > 0f }?.coerceIn(30f, 60f) ?: 60f
        if (::compositor.isInitialized) compositor.setTargetRate(target)
        if (::perf.isInitialized) perf.setTargetRate(target)
        val d = orionDisplay ?: return 0f
        val cur = d.mode
        val modes = d.supportedModes.filter { it.physicalWidth == cur.physicalWidth && it.physicalHeight == cur.physicalHeight }
        val pick = modes.minByOrNull { Math.abs(it.refreshRate - target) }
        if (pick == null) return d.refreshRate
        val attrs = window.attributes
        attrs.preferredDisplayModeId = pick.modeId
        window.attributes = attrs
        return pick.refreshRate
    }

    /**
     * Debug commands from adb, for smoke tests without a headset:
     * adb shell am broadcast -a dev.orion.vision.COMMAND --es text "open youtube"
     * They reach Dart on the keys channel as key COMMAND.
     */
    private val commandReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val text = intent.getStringExtra("text") ?: return
            keySink?.success(mapOf("key" to "COMMAND", "down" to true, "t" to System.currentTimeMillis(), "text" to text))
        }
    }

    private fun requestRuntimePermissions(result: MethodChannel.Result) {
        val wanted = arrayOf(Manifest.permission.CAMERA)
        val missing = wanted.filter { ContextCompat.checkSelfPermission(this, it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isEmpty()) {
            result.success(true)
            return
        }
        // Do not overlap the separate web microphone permission dialog.
        if (::webWindows.isInitialized && webWindows.microphoneDialogOutstanding) {
            result.success(false)
            return
        }
        permissionResult?.success(false)
        permissionResult = result
        ActivityCompat.requestPermissions(this, missing.toTypedArray(), PERMISSION_REQUEST)
    }

    private fun permissionState(): String = listOf(Manifest.permission.CAMERA).joinToString(", ") {
        "${it.substringAfterLast('.')} ${if (ContextCompat.checkSelfPermission(this, it) == PackageManager.PERMISSION_GRANTED) "granted" else "DENIED"}"
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == WebWindowModule.MIC_PERMISSION_REQUEST && ::webWindows.isInitialized) {
            val granted = permissions.size == 1 && permissions[0] == Manifest.permission.RECORD_AUDIO &&
                grantResults.size == 1 && grantResults[0] == PackageManager.PERMISSION_GRANTED
            webWindows.onMicrophonePermissionResult(granted)
        } else if (requestCode == PERMISSION_REQUEST) {
            val camera = ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
            permissionResult?.success(camera)
            permissionResult = null
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (android.os.Build.VERSION.SDK_INT >= 30) logLastProcessExit()
        // Only senders holding DUMP (adb's shell, not other apps) can drive the assistant this way.
        ContextCompat.registerReceiver(this, commandReceiver, IntentFilter("${packageName}.COMMAND"), "android.permission.DUMP", null, ContextCompat.RECEIVER_EXPORTED)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        // Draw over the camera cutout's edge too: the eyes are placed around
        // the glass's centre, so the surface must cover the whole panel.
        window.attributes = window.attributes.also {
            it.layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }
        val controller = WindowInsetsControllerCompat(window, window.decorView)
        controller.hide(WindowInsetsCompat.Type.systemBars())
        controller.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        // 60 Hz until Dart says otherwise (hands:set refreshHz=...).
        try {
            setRefreshRate(60f)
        } catch (_: Exception) {}
    }

    /** Local diagnostic only: no crash contents, microphone, URLs or uploads. */
    @androidx.annotation.RequiresApi(30)
    private fun logLastProcessExit() {
        try {
            val am = getSystemService(Context.ACTIVITY_SERVICE) as android.app.ActivityManager
            val last = am.getHistoricalProcessExitReasons(packageName, 0, 1).firstOrNull() ?: return
            android.util.Log.i(TAG, "PRIOR_PROCESS_EXIT reason=${last.reason} status=${last.status} time=${last.timestamp}")
        } catch (_: RuntimeException) {
            // Historical exit information is not guaranteed on every device.
        }
    }

    override fun onResume() {
        super.onResume()
        if (::nativeSpatialInput.isInitialized && nativeSpatialInput.trialEnding()) { finish(); return }
        thermalForeground = true
        thermalNotice = false
        powerManager.addThermalStatusListener(mainExecutor, thermalListener)
        val status = powerManager.currentThermalStatus
        if (status >= android.os.PowerManager.THERMAL_STATUS_SEVERE) {
            suspendForHeat(status)
            return
        }
        workPaused = false
        if (::compositor.isInitialized) compositor.onActivityResume()
        if (::head.isInitialized) head.resume()
        if (::webWindows.isInitialized) webWindows.resume()
        if (::camera.isInitialized) camera.onResume()
    }

    override fun onPause() {
        thermalForeground = false
        powerManager.removeThermalStatusListener(thermalListener)
        if (::nativeSpatialInput.isInitialized && nativeSpatialInput.trialArmed()) {
            endTaggedTrial(nativeSpatialInput.bridgeSession,"activity paused")
        }
        pauseWork()
        super.onPause()
    }

    override fun onStop() {
        if (::webWindows.isInitialized) webWindows.stopMicrophoneRequests()
        super.onStop()
    }

    override fun onDestroy() {
        cancelTrialWatchdog()
        try { unregisterTrialBack?.invoke() } catch (_: RuntimeException) {}
        unregisterTrialBack = null
        pauseWork()
        if (::nativeSpatialInput.isInitialized) nativeSpatialInput.dispose()
        unregisterReceiver(commandReceiver)
        if (::camera.isInitialized) camera.dispose()
        if (::head.isInitialized) head.dispose()
        if (::perf.isInitialized) perf.dispose()
        if (::webWindows.isInitialized) webWindows.dispose()
        if (::shizuku.isInitialized) shizuku.dispose()
        if (::audio.isInitialized) audio.dispose()
        super.onDestroy()
    }

    /** Volume keys are the push-to-talk buttons reachable inside the headset. */
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val code = event.keyCode
        if (code == KeyEvent.KEYCODE_VOLUME_DOWN || code == KeyEvent.KEYCODE_VOLUME_UP ||
            code == KeyEvent.KEYCODE_HEADSETHOOK || code == KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE
        ) {
            if (event.repeatCount == 0) {
                keySink?.success(
                    mapOf(
                        "key" to KeyEvent.keyCodeToString(code),
                        "down" to (event.action == KeyEvent.ACTION_DOWN),
                        "t" to event.eventTime,
                    ),
                )
            }
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    companion object {
        private const val PERMISSION_REQUEST = 7001
        private const val TAG = "OrionActivity"
    }
}
