package dev.orion.vision

import android.Manifest
import android.annotation.SuppressLint
import android.app.AlertDialog
import android.app.Presentation
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.PixelCopy
import android.view.ViewGroup
import android.view.ViewConfiguration
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.PermissionRequest
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.webkit.WebSettingsCompat
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import org.json.JSONObject
import java.io.ByteArrayOutputStream

/**
 * Web windows. Each window is a WebView inside a Presentation on a private
 * VirtualDisplay that the app owns; the display renders into a Flutter
 * texture, so Dart draws the page in both eyes like any other widget. Input
 * is dispatched to the WebView as MotionEvents and key events, text goes in
 * through JavaScript, and screenshots come from the presentation window.
 * Web microphone access requires both explicit site consent and the Android permission.
 */
class WebWindowModule(
    private val activity: FlutterActivity,
    private val textures: TextureRegistry,
    messenger: BinaryMessenger,
    private val spatialInput: NativeSpatialInputGate,
    private val androidDialogAvailable: () -> Boolean,
) {
    private val main = Handler(Looper.getMainLooper())
    private val windows = HashMap<String, WebWindow>()
    private var sink: EventChannel.EventSink? = null
    private var expiryWake: Runnable? = null
    private val microphoneGate = WebMicrophoneGate<PermissionRequest>()
    val microphoneDialogOutstanding: Boolean get() = microphoneGate.androidDialogOutstanding

    fun onMicrophonePermissionResult(granted: Boolean) = microphoneGate.androidResult(granted)

    fun stopMicrophoneRequests() = microphoneGate.stop()

    private fun hasMicrophonePermission(): Boolean =
        ContextCompat.checkSelfPermission(activity, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    init {
        MethodChannel(messenger, "orion/web").setMethodCallHandler { call, result ->
            try {
                handle(call.method, call.arguments as? Map<*, *> ?: emptyMap<String, Any>(), result)
            } catch (e: Exception) {
                result.error("web", e.message, null)
            }
        }
        EventChannel(messenger, "orion/web/events").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                sink = events
            }

            override fun onCancel(arguments: Any?) {
                sink = null
            }
        })
    }

    private fun handle(method: String, args: Map<*, *>, result: MethodChannel.Result) {
        val id = args["id"] as? String
        if (method == "create") {
            val w = WebWindow(
                id = id ?: error("id"),
                generation = (args["generation"] as? Number)?.toLong(),
                width = (args["width"] as Number).toInt(),
                height = (args["height"] as Number).toInt(),
                dpi = (args["dpi"] as? Number)?.toInt() ?: 320,
                userAgent = args["userAgent"] as? String,
                dark = args["dark"] as? Boolean ?: false,
                pageScript = args["pageScript"] as? String,
            )
            windows[w.id]?.dispose()
            windows[w.id] = w
            try {
                w.start(args["url"] as? String)
                result.success(mapOf("textureId" to w.textureId))
            } catch (e: Exception) {
                if (windows[w.id] === w) windows.remove(w.id)
                w.dispose()
                throw e
            }
            return
        }
        val w = windows[id] ?: run {
            result.error("unknown_window", "no window $id", null)
            return
        }
        if (w.disposed && method != "destroy") {
            result.error("window_unavailable", "renderer unavailable", null)
            return
        }
        // Legacy calls capture an actual gate permit too. A later freeze
        // must invalidate their scheduled callbacks, not merely new calls.
        val spatial = when (method) {
            "touch", "tap", "swipe", "mouseWheel", "type", "key" -> true
            else -> false
        }
        val permit = if (spatial) spatialInput.admit(args, SystemClock.elapsedRealtimeNanos()) else null
        if (spatial && permit == null) {
            result.error("spatial_input_closed", "geometry input not admitted", null)
            return
        }
        if (permit != null && !permit.legacy()) scheduleTaggedExpiry(permit)
        val rawContact = NativeSpatialInputGate.exactPositive(args["contactId"])
        val taggedGeneration = NativeSpatialInputGate.exactPositive(args["generation"])
        if (permit != null && !permit.legacy() &&
            (taggedGeneration == null || taggedGeneration != w.generation)) {
            result.error("spatial_input_owner", "window generation mismatch", null)
            return
        }
        // Reserve exact synchronous admission before invoking WebView. A
        // renderer retirement closes subsequent admissions immediately but
        // waits to display incompatible geometry until this invocation ends.
        val dispatch = if (permit != null) spatialInput.beginDispatch(permit,SystemClock.elapsedRealtimeNanos()) else null
        if (spatial && dispatch == null) {
            result.error("spatial_input_closed","geometry input retired before dispatch",null)
            return
        }
        try {
        when (method) {
            "destroy" -> {
                w.dispose(); windows.remove(w.id); result.success(null)
            }
            "navigate" -> {
                w.cancelMicrophoneRequest(); w.webView.loadUrl(args["url"] as String); result.success(null)
            }
            "back" -> {
                if (w.webView.canGoBack()) {
                    w.cancelMicrophoneRequest(); w.webView.goBack(); result.success(true)
                } else {
                    result.success(false)
                }
            }
            "reload" -> {
                w.cancelMicrophoneRequest(); w.webView.reload(); result.success(null)
            }
            "touch" -> {
                if (!w.touch(args["action"] as String, (args["x"] as Number).toFloat(), (args["y"] as Number).toFloat(), permit!!, rawContact)) {
                    result.error("spatial_input_owner", "raw contact not admitted", null)
                } else result.success(null)
            }
            "mouseWheel" -> {
                val generation = (args["generation"] as? Number)?.toLong()
                // Reject a queued wheel from an earlier window with the same ID.
                if (generation == null || generation != w.generation) result.success(false)
                else result.success(w.mouseWheel(
                    (args["x"] as Number).toDouble(), (args["y"] as Number).toDouble(),
                    (args["dx"] as Number).toDouble(), (args["dy"] as Number).toDouble()))
            }
            "tap" -> {
                val owner = permit!!
                val accepted = w.tap((args["x"] as Number).toFloat(), (args["y"] as Number).toFloat(), (args["holdMs"] as? Number)?.toLong() ?: 60L, owner)
                if (!accepted && !owner.legacy()) result.error("spatial_input_closed","tagged tap not admitted",null)
                else result.success(null)
            }
            "swipe" -> {
                val owner = permit!!
                val accepted = w.swipe(
                    (args["x1"] as Number).toFloat(), (args["y1"] as Number).toFloat(),
                    (args["x2"] as Number).toFloat(), (args["y2"] as Number).toFloat(),
                    (args["ms"] as? Number)?.toLong() ?: 300L, owner,
                )
                if (!accepted && !owner.legacy()) result.error("spatial_input_closed","tagged swipe not admitted",null)
                else result.success(null)
            }
            "type" -> w.type(args["text"] as String, result)
            "key" -> w.key(args["key"] as String, result)
            "eval" -> w.webView.evaluateJavascript(args["js"] as String) { v -> result.success(v) }
            "screenshot" -> w.screenshot((args["maxSide"] as? Number)?.toInt() ?: 1024, args["png"] == true, result)
            "setSecureBlock" -> {
                w.captureFence.block(args["on"] == true); result.success(null)
            }
            "info" -> result.success(
                mapOf(
                    "url" to w.webView.url, "title" to w.webView.title,
                    "secure" to w.secureFocused, "textureId" to w.textureId,
                ),
            )
            else -> result.notImplemented()
        }
        } finally {
            if (dispatch != null) spatialInput.finishDispatch(dispatch)
        }
    }

    // Exact-owner watchdog for a future real tagged permit. Every native
    // callback also checks elapsedRealtime; Handler uptime alone is not proof.
    internal var onSpatialPermitExpired: ((NativeSpatialInputGate.Permit) -> Unit)? = null
    internal fun armSpatialPermit(permit: NativeSpatialInputGate.Permit) {
        if (spatialInput.deadlineFor(permit) != null) scheduleTaggedExpiry(permit)
    }
    internal fun cancelRetiredSpatialPermit(permit: NativeSpatialInputGate.Permit) {
        if (!spatialInput.isRetiredPermit(permit)) return
        for (w in windows.values.toList()) w.cancelSpatialInput(permit)
    }

    private fun scheduleTaggedExpiry(permit: NativeSpatialInputGate.Permit) {
        expiryWake?.let { main.removeCallbacks(it) }
        val deadline = spatialInput.deadlineFor(permit) ?: return
        expiryWake = Runnable {
            if (spatialInput.expireIfOwner(permit, SystemClock.elapsedRealtimeNanos())) {
                cancelRetiredSpatialPermit(permit)
                onSpatialPermitExpired?.invoke(permit)
            } else if (spatialInput.deadlineFor(permit) != null) {
                scheduleTaggedExpiry(permit)
            }
        }.also { wake ->
            val remaining = (deadline - SystemClock.elapsedRealtimeNanos()).coerceAtLeast(0L)
            main.postDelayed(wake, ((remaining + 999_999L) / 1_000_000L).coerceAtLeast(1L))
        }
    }

    /** Called on main after the shared gate has synchronously closed. */
    fun freezeSpatial(key: NativeSpatialInputGate.Freeze): Boolean {
        if (!spatialInput.isFrozen(key)) return false
        expiryWake?.let { main.removeCallbacks(it) }
        expiryWake = null
        var ok = true
        for (w in windows.values.toList()) {
            try {
                if (!w.cancelSpatialInput()) ok = false
            } catch (_: Exception) {
                ok = false
            }
        }
        return ok && spatialInput.ackWeb(key)
    }

    fun resume() {
        for (w in windows.values) if (!w.disposed) w.webView.onResume()
        microphoneGate.resume()
    }

    fun pause() {
        spatialInput.retireTagged()
        expiryWake?.let { main.removeCallbacks(it) }
        expiryWake = null
        if (!spatialInput.legacy()) for (w in windows.values.toList()) w.cancelSpatialInput()
        microphoneGate.pause()
        for (w in windows.values) if (!w.disposed) w.webView.onPause()
        CookieManager.getInstance().flush()
    }

    fun dispose() {
        expiryWake?.let { main.removeCallbacks(it) }
        expiryWake = null
        microphoneGate.stop()
        for (w in windows.values) w.dispose()
        windows.clear()
    }

    private fun emit(owner: WebWindow, payload: Map<String, Any?>, terminal: Boolean = false) {
        // A page script can hand back JSON (a rectangle as an array, an object): the channel's codec only takes
        // plain lists and maps, and an unsupported value thrown on the main thread closed the app.
        val plain = plainValue(payload + mapOf("id" to owner.id, "generation" to owner.generation))
        main.post {
            if (windows[owner.id] !== owner || (owner.disposed && !terminal)) return@post
            try {
                sink?.success(plain)
            } catch (_: Throwable) {}
        }
    }

    private fun plainValue(v: Any?): Any? = when (v) {
        null, org.json.JSONObject.NULL -> null
        is org.json.JSONObject -> v.keys().asSequence().associateWith { k -> plainValue(v.opt(k)) }
        is org.json.JSONArray -> (0 until v.length()).map { i -> plainValue(v.opt(i)) }
        is Map<*, *> -> v.entries.associate { (k, x) -> k.toString() to plainValue(x) }
        is Iterable<*> -> v.map { plainValue(it) }
        is Array<*> -> v.map { plainValue(it) }
        is Float -> v.toDouble()
        is Boolean, is Int, is Long, is Double, is String, is ByteArray, is IntArray, is LongArray, is DoubleArray, is FloatArray -> v
        is Number -> v.toDouble()
        else -> v.toString()
    }

    private inner class WebWindow(
        val id: String,
        val generation: Long?,
        val width: Int,
        val height: Int,
        val dpi: Int,
        // A full user agent string (the desktop site for the wide video
        // window); null keeps the stock mobile agent.
        private val userAgent: String? = null,
        // Pages in their dark scheme (prefers-color-scheme: dark from a dark
        // presentation theme) and pages without one darkened by the WebView:
        // a white page in a dark room glares in the headset.
        private val dark: Boolean = false,
        // Run at the start of every page of this window.
        private val pageScript: String? = null,
    ) {
        private val producer: TextureRegistry.SurfaceProducer = textures.createSurfaceProducer()
        val textureId: Long get() = producer.id()
        private var virtualDisplay: VirtualDisplay? = null
        private var presentation: Presentation? = null
        lateinit var webView: WebView
        @Volatile var disposed = false
            private set
        val captureFence = WebCaptureFence()
        val secureFocused: Boolean get() = captureFence.isSecure()
        private var downTime = 0L
        private var touching = false
        private var rawPermit: NativeSpatialInputGate.Permit? = null
        private var rawContact: Long? = null
        private var rawHighPermit: NativeSpatialInputGate.Permit? = null
        private var rawHighWater = 0L
        private var spatialCancelUncertain = false
        private var lastX = 0f
        private var lastY = 0f
        private val scheduled = WebGestureLease()
        private var scheduledPermit: NativeSpatialInputGate.Permit? = null
        private val callbackOwner = Any()

        @SuppressLint("SetJavaScriptEnabled")
        fun start(url: String?) {
            producer.setSize(width, height)
            val dm = activity.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
            val vd = dm.createVirtualDisplay("orion-window-$id", width, height, dpi, producer.surface, 0)
                ?: error("createVirtualDisplay returned null")
            virtualDisplay = vd
            producer.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
                override fun onSurfaceAvailable() {
                    virtualDisplay?.setSurface(producer.surface)
                }

                override fun onSurfaceCleanup() {
                    virtualDisplay?.setSurface(null)
                }
            })

            val display = vd.display
            val theme = if (dark) android.R.style.Theme_DeviceDefault_NoActionBar else android.R.style.Theme_DeviceDefault_Light_NoActionBar
            val p = Presentation(activity, display, theme)
            presentation = p
            val root = FrameLayout(p.context)
            root.setBackgroundColor(Color.BLACK)
            webView = WebView(p.context)
            webView.layoutParams = FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
            root.addView(webView)
            p.setContentView(root)
            configure()
            p.show()
            if (url != null) webView.loadUrl(url)
        }

        private fun configure() {
            val s = webView.settings
            s.javaScriptEnabled = true
            s.domStorageEnabled = true
            s.databaseEnabled = true
            s.mediaPlaybackRequiresUserGesture = false
            s.loadWithOverviewMode = true
            s.useWideViewPort = true
            s.javaScriptCanOpenWindowsAutomatically = false
            s.setSupportMultipleWindows(false)
            s.mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
            s.cacheMode = WebSettings.LOAD_DEFAULT
            // Sites serve the mobile web app to Chrome Mobile. The WebView marker
            // makes some of them refuse (Google sign-in), so the stock UA is kept
            // without it.
            s.userAgentString = userAgent ?: WebSettings.getDefaultUserAgent(activity)
                .replace("; wv", "")
                .replace(Regex("Version/\\d+\\.\\d+ "), "")
            if (userAgent != null) {
                // The desktop site lays out at the window's own CSS width (the
                // texture over its density), not at a 980 px overview.
                s.useWideViewPort = false
                s.loadWithOverviewMode = false
            }
            if (dark && WebViewFeature.isFeatureSupported(WebViewFeature.ALGORITHMIC_DARKENING)) {
                WebSettingsCompat.setAlgorithmicDarkeningAllowed(s, true)
            }
            webView.setBackgroundColor(Color.BLACK)
            webView.isFocusable = true
            webView.isFocusableInTouchMode = true
            val cookies = CookieManager.getInstance()
            cookies.setAcceptCookie(true)
            cookies.setAcceptThirdPartyCookies(webView, true)

            webView.addJavascriptInterface(Bridge(), "OrionBridge")
            if (WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
                WebViewCompat.addDocumentStartJavaScript(webView, FOCUS_SCRIPT, setOf("*"))
                pageScript?.let { WebViewCompat.addDocumentStartJavaScript(webView, it, setOf("*")) }
            }

            webView.webViewClient = object : WebViewClient() {
                override fun onPageStarted(view: WebView, url: String?, favicon: Bitmap?) {
                    cancelMicrophoneRequest()
                    captureFence.navigate()
                    emit(this@WebWindow, mapOf("id" to id, "event" to "started", "url" to url))
                }

                // The new page's first pixels are on screen: the window may
                // show it (before this the texture is black).
                override fun onPageCommitVisible(view: WebView, url: String?) {
                    emit(this@WebWindow, mapOf("id" to id, "event" to "visible", "url" to url))
                }

                override fun onPageFinished(view: WebView, url: String?) {
                    if (!WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
                        view.evaluateJavascript(FOCUS_SCRIPT, null)
                        pageScript?.let { view.evaluateJavascript(it, null) }
                    }
                    emit(this@WebWindow, mapOf("id" to id, "event" to "finished", "url" to url, "title" to view.title))
                }

                override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                    if (request.isForMainFrame) {
                        emit(this@WebWindow, mapOf("id" to id, "event" to "error", "message" to error.description.toString(), "url" to request.url.toString()))
                    }
                }

                // Android requires every WebView whose renderer died to be
                // removed/destroyed. Do not let a dead renderer kill the
                // whole Orion shell or publish into a same-ID replacement.
                override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                    dispose(rendererGone = true)
                    emit(this@WebWindow, mapOf("event" to "rendererGone",
                        "message" to "Web renderer stopped; reopen this window."), terminal = true)
                    return true
                }

                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                    val scheme = request.url.scheme ?: return true
                    // Everything stays inside the window; app links never leave it.
                    return !(scheme == "http" || scheme == "https")
                }
            }
            webView.webChromeClient = object : WebChromeClient() {
                override fun onPermissionRequest(request: PermissionRequest) {
                    askMicrophone(request)
                }

                override fun onPermissionRequestCanceled(request: PermissionRequest) {
                    if (microphoneRequest !== request) return
                    microphoneGate.cancel(request, notify = false)
                    clearMicrophoneRequest(request)
                }

                override fun onProgressChanged(view: WebView, newProgress: Int) {
                    emit(this@WebWindow, mapOf("id" to id, "event" to "progress", "progress" to newProgress))
                }

                override fun onReceivedTitle(view: WebView, title: String?) {
                    emit(this@WebWindow, mapOf("id" to id, "event" to "title", "title" to title, "url" to view.url))
                }
            }
        }

        private var microphoneRequest: PermissionRequest? = null
        private var microphoneConsent: AlertDialog? = null

        fun cancelMicrophoneRequest() {
            val request = microphoneRequest ?: return
            microphoneGate.cancel(request)
            clearMicrophoneRequest(request)
        }

        private fun clearMicrophoneRequest(request: PermissionRequest) {
            if (microphoneRequest !== request) return
            microphoneRequest = null
            val dialog = microphoneConsent
            microphoneConsent = null
            try { dialog?.dismiss() } catch (_: Exception) {}
        }

        private fun replyMicrophone(request: PermissionRequest, allow: Boolean) {
            // A WebView renderer can die or cancel just before the host reply.
            // Never let a retired renderer turn a permission decision into an app crash.
            try {
                if (allow) request.grant(arrayOf(PermissionRequest.RESOURCE_AUDIO_CAPTURE))
                else request.deny()
            } catch (_: Exception) {}
        }

        private fun askMicrophone(request: PermissionRequest) {
            val origin = try { WebMicOrigin.of(request.origin.toString()) } catch (_: Exception) { null }
            fun eligible(): Boolean = try {
                !disposed && windows[id] === this@WebWindow &&
                    !activity.isFinishing && !activity.isDestroyed &&
                    WebMicOrigin.eligible(request.origin.toString(), webView.url,
                        request.resources, PermissionRequest.RESOURCE_AUDIO_CAPTURE)
            } catch (_: Exception) { false }
            if (origin == null || microphoneRequest != null || !eligible() ||
                !androidDialogAvailable()) {
                replyMicrophone(request, false)
                return
            }
            microphoneRequest = request
            if (!microphoneGate.begin(request, ::eligible) { allowed ->
                    clearMicrophoneRequest(request)
                    // Recheck the OS permission at the point of delivery.
                    // No video, unknown resources or native assistant are enabled.
                    replyMicrophone(request, allowed && hasMicrophonePermission())
                }) return

            try {
                microphoneConsent = AlertDialog.Builder(activity)
                    .setTitle("Website microphone")
                    .setMessage("Allow $origin to use the microphone? This is for the website, not the voice assistant.")
                    .setNegativeButton("Deny") { _, _ ->
                        microphoneGate.consent(request, false, false) { false }
                    }
                    .setPositiveButton("Allow") { _, _ ->
                        microphoneConsent = null
                        microphoneGate.consent(request, true, hasMicrophonePermission()) {
                            if (!androidDialogAvailable()) false else try {
                                ActivityCompat.requestPermissions(activity,
                                    arrayOf(Manifest.permission.RECORD_AUDIO), MIC_PERMISSION_REQUEST)
                                true
                            } catch (_: Exception) { false }
                        }
                    }
                    .setOnCancelListener {
                        microphoneGate.consent(request, false, false) { false }
                    }
                    .show()
            } catch (_: Exception) {
                microphoneGate.cancel(request)
            }
        }

        inner class Bridge {
            @JavascriptInterface
            fun post(json: String) {
                try {
                    val map = WebBridgePayload.decode(json) ?: return
                    if (disposed) return
                    captureFence.focus(map["secure"] == true)
                    emit(this@WebWindow, map)
                } catch (_: Exception) {}
            }
        }

        // Input. Coordinates arrive normalised 0..1 over the texture.

        fun touch(action: String, nx: Float, ny: Float,
            permit: NativeSpatialInputGate.Permit, contact: Long?): Boolean {
            if (!spatialInput.permits(permit, SystemClock.elapsedRealtimeNanos())) return false
            if (!permit.legacy()) {
                if (contact == null || action !in setOf("down", "move", "up", "cancel")) return false
                if (action == "down") {
                    if (touching) return false
                    if (rawHighPermit !== permit) {
                        rawHighPermit = permit
                        rawHighWater = 0L
                    }
                    if (contact <= rawHighWater) return false
                    rawHighWater = contact
                } else if (!touching || rawPermit !== permit || rawContact != contact) return false
            }
            val x = nx * width
            val y = ny * height
            val now = SystemClock.uptimeMillis()
            when (action) {
                "down" -> {
                    // Raw pointer ownership wins over any queued emulated
                    // command. The old stream ends with CANCEL, never UP.
                    cancelScheduled(sendCancel = true)
                    if (touching) dispatch(MotionEvent.ACTION_CANCEL, lastX, lastY, now)
                    downTime = now
                    touching = true
                    rawPermit = permit
                    rawContact = contact
                    dispatch(MotionEvent.ACTION_DOWN, x, y, now)
                }
                "move" -> if (touching) dispatch(MotionEvent.ACTION_MOVE, x, y, now)
                "up" -> if (touching) {
                    dispatch(MotionEvent.ACTION_UP, x, y, now); touching = false
                    rawPermit = null; rawContact = null
                }
                "cancel" -> if (touching) {
                    dispatch(MotionEvent.ACTION_CANCEL, x, y, now); touching = false
                    rawPermit = null; rawContact = null
                }
            }
            return true
        }

        fun cancelSpatialInput(expected: NativeSpatialInputGate.Permit? = null): Boolean {
            if (disposed) return true
            val rawOwned = touching && (expected == null || rawPermit === expected)
            val scheduledOwned = scheduled.active && (expected == null || scheduledPermit === expected)
            val hadContact = rawOwned || scheduledOwned
            // Retire captured state before dispatching. Never cancel an
            // unrelated newer permit from a delayed renderer retirement.
            if (expected == null || rawOwned) { touching = false; rawPermit = null; rawContact = null }
            if (expected == null || scheduledOwned) cancelScheduled(sendCancel = false)
            if (hadContact) {
                try {
                    dispatch(MotionEvent.ACTION_CANCEL, lastX, lastY, SystemClock.uptimeMillis())
                } catch (_: Exception) {
                    spatialCancelUncertain = true
                }
            }
            // If a renderer didn't accept CANCEL, a future new lease alone
            // cannot prove it drained. Destroy/retire that owner instead.
            return !spatialCancelUncertain
        }

        fun mouseWheel(nx: Double, ny: Double, dx: Double, dy: Double): Boolean {
            if (touching || scheduled.active || disposed || !::webView.isInitialized || virtualDisplay == null) return false
            // Flutter on Android turns the physical axis into logical pixels
            // using the Activity's scroll-factor and DPR. Invert that step
            // so WebView receives the original signed wheel axes.
            val config = ViewConfiguration.get(activity)
            val density = activity.resources.displayMetrics.density.toDouble()
            val event = WebMouseWheel.event(width, height, nx, ny, dx, dy, density,
                config.scaledHorizontalScrollFactor.toDouble(), config.scaledVerticalScrollFactor.toDouble(),
                SystemClock.uptimeMillis()) ?: return false
            return try {
                webView.dispatchGenericMotionEvent(event)
            } finally {
                event.recycle()
            }
        }

        private fun cancelScheduled(sendCancel: Boolean) {
            val active = scheduled.cancel()
            scheduledPermit = null
            main.removeCallbacksAndMessages(callbackOwner)
            if (active && sendCancel && !disposed) {
                try {
                    dispatch(MotionEvent.ACTION_CANCEL, lastX, lastY, SystemClock.uptimeMillis())
                } catch (e: Exception) {
                    spatialCancelUncertain = true
                    throw e
                }
            }
        }

        private fun beginScheduled(x: Float, y: Float, permit: NativeSpatialInputGate.Permit): Long? {
            if (disposed || touching || !spatialInput.permits(permit, SystemClock.elapsedRealtimeNanos())) return null
            cancelScheduled(sendCancel = true)
            downTime = SystemClock.uptimeMillis()
            val lease = scheduled.begin()
            scheduledPermit = permit
            try {
                dispatch(MotionEvent.ACTION_DOWN, x, y, downTime)
            } catch (e: Exception) {
                spatialCancelUncertain = true
                cancelScheduled(sendCancel = false)
                throw e
            }
            return lease
        }

        private fun scheduledEvent(lease: Long, action: Int, x: Float, y: Float, at: Long,
            permit: NativeSpatialInputGate.Permit) {
            main.postAtTime({
                if (!disposed && scheduled.owns(lease)) {
                    val reservation = spatialInput.beginDispatch(permit,SystemClock.elapsedRealtimeNanos())
                    if (reservation == null) {
                        cancelSpatialInput(permit)
                        return@postAtTime
                    }
                    try {
                        dispatch(action, x, y, SystemClock.uptimeMillis())
                        if (action == MotionEvent.ACTION_UP) {
                            scheduled.finish(lease)
                            scheduledPermit = null
                        }
                    } catch (_: Exception) {
                        spatialCancelUncertain = true
                        cancelScheduled(sendCancel = false)
                    } finally {
                        spatialInput.finishDispatch(reservation)
                    }
                }
            }, callbackOwner, at)
        }

        fun tap(nx: Float, ny: Float, holdMs: Long, permit: NativeSpatialInputGate.Permit): Boolean {
            val x = nx * width
            val y = ny * height
            val lease = beginScheduled(x, y, permit) ?: return false
            scheduledEvent(lease, MotionEvent.ACTION_UP, x, y, downTime + holdMs.coerceIn(1L, 1500L), permit)
            return true
        }

        fun swipe(nx1: Float, ny1: Float, nx2: Float, ny2: Float, ms: Long, permit: NativeSpatialInputGate.Permit): Boolean {
            val x1 = nx1 * width
            val y1 = ny1 * height
            val x2 = nx2 * width
            val y2 = ny2 * height
            val duration = ms.coerceIn(1L, 1500L)
            val steps = maxOf(4, (duration / 12L).toInt())
            val lease = beginScheduled(x1, y1, permit) ?: return false
            val start = downTime
            for (i in 1..steps) {
                val f = i.toFloat() / steps
                val e = 1f - (1f - f) * (1f - f)
                scheduledEvent(lease, MotionEvent.ACTION_MOVE,
                    x1 + (x2 - x1) * e, y1 + (y2 - y1) * e, start + duration * i / steps, permit)
            }
            scheduledEvent(lease, MotionEvent.ACTION_UP, x2, y2, start + duration + 8, permit)
            return true
        }

        private fun dispatch(action: Int, x: Float, y: Float, time: Long) {
            if (disposed || !::webView.isInitialized) return
            lastX = x
            lastY = y
            val ev = WebFingerTouch.event(downTime, time, action, x, y)
            try {
                webView.dispatchTouchEvent(ev)
            } finally {
                ev.recycle()
            }
        }

        fun type(text: String, result: MethodChannel.Result) {
            val js = "(function(){var el=document.activeElement;if(!el||el===document.body){return 'none';}" +
                "var ok=document.execCommand('insertText',false,${JSONObject.quote(text)});" +
                "if(!ok){if('value' in el){var s=el.selectionStart||el.value.length;el.value=el.value.slice(0,s)+${JSONObject.quote(text)}+el.value.slice(s);" +
                "el.dispatchEvent(new InputEvent('input',{bubbles:true,inputType:'insertText',data:${JSONObject.quote(text)}}));}}return 'ok';})()"
            webView.evaluateJavascript(js) { v -> result.success(v?.trim('"')) }
        }

        fun key(key: String, result: MethodChannel.Result) {
            when (key) {
                "back" -> {
                    if (webView.canGoBack()) webView.goBack()
                    result.success("ok")
                }
                "backspace" -> webView.evaluateJavascript(
                    "(function(){var el=document.activeElement;if(!el)return 'none';if(!document.execCommand('delete')){" +
                        "if('value' in el){var s=el.selectionStart||el.value.length;if(s>0){el.value=el.value.slice(0,s-1)+el.value.slice(s);" +
                        "el.dispatchEvent(new InputEvent('input',{bubbles:true,inputType:'deleteContentBackward'}));}}}return 'ok';})()",
                ) { v -> result.success(v?.trim('"')) }
                "enter" -> {
                    sendKey(KeyEvent.KEYCODE_ENTER)
                    webView.evaluateJavascript(
                        "(function(){var el=document.activeElement;if(!el)return 'none';" +
                            "var ev=new KeyboardEvent('keydown',{key:'Enter',code:'Enter',keyCode:13,which:13,bubbles:true});el.dispatchEvent(ev);" +
                            "if(el.tagName==='TEXTAREA'){document.execCommand('insertText',false,'\\n');}" +
                            "else if(el.form&&el.form.requestSubmit){el.form.requestSubmit();}return 'ok';})()",
                    ) { v -> result.success(v?.trim('"')) }
                }
                "escape" -> {
                    webView.evaluateJavascript("(function(){if(document.activeElement)document.activeElement.blur();return 'ok';})()") { v -> result.success(v?.trim('"')) }
                }
                "tab" -> {
                    sendKey(KeyEvent.KEYCODE_TAB); result.success("ok")
                }
                "left" -> {
                    sendKey(KeyEvent.KEYCODE_DPAD_LEFT); result.success("ok")
                }
                "right" -> {
                    sendKey(KeyEvent.KEYCODE_DPAD_RIGHT); result.success("ok")
                }
                "up" -> {
                    sendKey(KeyEvent.KEYCODE_DPAD_UP); result.success("ok")
                }
                "down" -> {
                    sendKey(KeyEvent.KEYCODE_DPAD_DOWN); result.success("ok")
                }
                "space" -> {
                    sendKey(KeyEvent.KEYCODE_SPACE); result.success("ok")
                }
                "playPause" -> webView.evaluateJavascript(
                    "(function(){var v=document.querySelector('video');if(!v)return 'none';if(v.paused){v.play();return 'play';}v.pause();return 'pause';})()",
                ) { v -> result.success(v?.trim('"')) }
                else -> result.error("bad_key", "unknown key $key", null)
            }
        }

        private fun sendKey(code: Int) {
            val now = SystemClock.uptimeMillis()
            webView.dispatchKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_DOWN, code, 0))
            webView.dispatchKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_UP, code, 0))
        }

        fun screenshot(maxSide: Int, png: Boolean, result: MethodChannel.Result) {
            val ticket = captureFence.ticket()
            if (ticket == null || disposed || windows[id] !== this) {
                result.success(null)
                return
            }
            val window = presentation?.window
            val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            var done = false // PixelCopy callback and synchronous failure both on main.
            val finish = finish@{ ok: Boolean ->
                if (done) return@finish
                done = true
                try {
                    if (disposed || windows[id] !== this || !captureFence.valid(ticket)) {
                        result.success(null)
                        return@finish
                    }
                    if (!ok) {
                        // Software fallback without video layers, still gated.
                        try { webView.draw(Canvas(bitmap)) } catch (_: Exception) {}
                    }
                    val bytes = encode(bitmap, maxSide, png)
                    if (!captureFence.deliver(ticket) { result.success(bytes) }) result.success(null)
                } catch (e: Exception) {
                    result.error("capture", e.javaClass.simpleName, null)
                } finally {
                    bitmap.recycle()
                }
            }
            if (window != null && Build.VERSION.SDK_INT >= 26) {
                try {
                    PixelCopy.request(window, bitmap, { code -> finish(code == PixelCopy.SUCCESS) }, main)
                } catch (e: Exception) {
                    finish(false)
                }
            } else {
                finish(false)
            }
        }

        private fun encode(src: Bitmap, maxSide: Int, png: Boolean): ByteArray {
            val scale = minOf(1f, maxSide.toFloat() / maxOf(src.width, src.height))
            val scaled = if (scale < 1f) {
                Bitmap.createScaledBitmap(src, (src.width * scale).toInt(), (src.height * scale).toInt(), true)
            } else {
                src
            }
            try {
                val out = ByteArrayOutputStream()
                scaled.compress(if (png) Bitmap.CompressFormat.PNG else Bitmap.CompressFormat.JPEG, 82, out)
                return out.toByteArray()
            } finally {
                if (scaled !== src) scaled.recycle()
            }
        }

        fun dispose(rendererGone: Boolean = false) {
            if (disposed) return
            cancelMicrophoneRequest()
            disposed = true
            captureFence.dispose()
            cancelScheduled(sendCancel = false)
            touching = false
            if (::webView.isInitialized) {
                if (!rendererGone) {
                    try { webView.stopLoading() } catch (_: Exception) {}
                }
                try { (webView.parent as? ViewGroup)?.removeView(webView) } catch (_: Exception) {}
                try { webView.destroy() } catch (_: Exception) {}
            }
            try { presentation?.dismiss() } catch (_: Exception) {}
            presentation = null
            try { virtualDisplay?.release() } catch (_: Exception) {}
            virtualDisplay = null
            try { producer.release() } catch (_: Exception) {}
        }
    }

    companion object {
        internal const val MIC_PERMISSION_REQUEST = 7002
        private const val TAG = "OrionWeb"

        /**
         * Reports focus changes of text inputs to the shell, with the field's
         * kind and whether it is a password field. The value is never sent
         * for password fields.
         */
        private val FOCUS_SCRIPT = """
            (function(){
              if (window.__orionFocusHooked) return; window.__orionFocusHooked = true;
              function kind(el){
                var tag = (el.tagName||'').toLowerCase();
                if (tag === 'textarea') return 'textarea';
                if (el.isContentEditable) return 'contentEditable';
                if (tag !== 'input') return null;
                var t = (el.getAttribute('type')||'text').toLowerCase();
                if (['text','email','password','number','search','url','tel'].indexOf(t) < 0) return null;
                if (t === 'tel') return 'number';
                return t;
              }
              function describe(el){
                var k = kind(el); if (!k) return null;
                var r = el.getBoundingClientRect();
                var w = window.innerWidth || 1, h = window.innerHeight || 1;
                var secure = k === 'password' || (el.getAttribute('autocomplete')||'').indexOf('password') >= 0;
                var lang = (el.closest('[lang]') || document.documentElement).getAttribute('lang') || '';
                return {event:'focus', kind:k, secure:secure,
                        placeholder: el.getAttribute('placeholder') || el.getAttribute('aria-label') || null,
                        value: secure ? null : (el.value !== undefined ? el.value : el.textContent),
                        bounds: [r.left / w, r.top / h, r.right / w, r.bottom / h],
                        language: lang.slice(0,2) || (document.documentElement.getAttribute('dir') === 'rtl' ? 'ar' : 'en')};
              }
              document.addEventListener('focusin', function(e){
                var d = describe(e.target); if (d) window.OrionBridge.post(JSON.stringify(d));
              }, true);
              // The shell may have hidden this page's keyboard when the
              // wearer changed windows. Clicking its still-focused field
              // must be able to reopen it even without another DOM focusin.
              document.addEventListener('click', function(e){
                var el = document.activeElement;
                if (!el || !(el === e.target || el.contains(e.target))) return;
                var d = describe(el); if (d) window.OrionBridge.post(JSON.stringify(d));
              }, true);
              document.addEventListener('focusout', function(e){
                if (kind(e.target)) window.OrionBridge.post(JSON.stringify({event:'blur'}));
              }, true);
            })();
        """.trimIndent()
    }
}
