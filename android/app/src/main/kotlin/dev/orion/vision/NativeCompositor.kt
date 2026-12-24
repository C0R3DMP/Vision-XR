package dev.orion.vision

import android.app.Activity
import android.graphics.BitmapFactory
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLExt
import android.opengl.EGLSurface
import android.opengl.GLES11Ext
import android.opengl.GLES30
import android.opengl.GLUtils
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import android.view.Choreographer
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.ViewGroup
import android.widget.FrameLayout
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.renderer.FlutterRenderer
import io.flutter.embedding.engine.renderer.RenderSurface
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import java.util.function.BooleanSupplier

/**
 * The native passthrough compositor. It owns
 * the display: a SurfaceView over Flutter's, drawn at the display's rate
 * (Choreographer) on its own thread and EGL context (high priority where
 * the driver grants it), whatever rate Flutter and the camera run at.
 *
 * Flutter's engine renders into an offscreen window instead of its
 * SurfaceView (the hybrid composition route: the FlutterSurfaceView paused,
 * FlutterRenderer.swapSurface), at twice the screen's height: the top row
 * holds each eye's world layer (windows, keyboard, hands), the bottom row
 * each eye's head-locked layer (bars, HUD, capsule). Flutter draws no
 * camera and no lens pass in this mode. ARCore's passthrough draw goes into
 * a second offscreen window.
 *
 * Every display frame: the newest finished Flutter frame and camera frame
 * are latched (only once their producers' GPU work is done,
 * [HwImageSource]); the camera is turned from its capture rotation and the
 * world layer from the rotation Flutter drew it with (read from a pixel
 * strip Flutter writes into each frame, so a frame and its pose cannot be
 * mismatched) to the newest rotation sensor sample; the head-locked layer
 * goes on top unturned; the lens pre-distortion of shaders/lens.frag is
 * applied per eye. Rotation only, as Cardboard's async reprojection does.
 *
 * Off by default (`spatial:set passthrough=native` turns it on); it reverts
 * by itself, with the reason logged, when Flutter's frames stop, the pose
 * strip cannot be read or EGL fails.
 */
class NativeCompositor(private val activity: Activity, private val renderer: FlutterRenderer) {
    enum class State { OFF, STARTING, ON }

    @Volatile var state = State.OFF
        private set
    @Volatile var lastReason = "never started"
        private set

    /** Called on the main thread when the compositor turns itself off. */
    var onAutoOff: ((String) -> Unit)? = null
    // Separate from the legacy projection acceptance notification. This is
    // only emitted for an exact, successful tagged Natural EGL presentation.
    var onTaggedNaturalPresented: ((Map<String, Any>) -> Unit)? = null
    private val taggedPresentation = TaggedNaturalPresentation()
    internal var onTaggedNaturalRetired: ((Map<String, Any>, NativeSpatialInputGate.Permit?) -> Unit)? = null
    private class TaggedInputOwner(val gate: NativeSpatialInputGate,
        val key: NativeSpatialInputGate.Freeze, val tag: GeometryPresentationGate.Tag,
        val owner: TaggedNaturalPresentation.Owner, val gyroEpoch: Long, val bridgeValid: () -> Boolean)
    private val taggedInputRef = AtomicReference<TaggedInputOwner?>()
    @Volatile private var taggedDispatchGate: NativeSpatialInputGate? = null
    private val taggedInputOwner: TaggedInputOwner? get() = taggedInputRef.get()

    // This immutable-owner predicate runs under the native admission monitor.
    // Never call the presentation adapter or gate from it; only inspect live
    // volatile identities and independently synchronized camera/gyro history.
    private fun liveTaggedOwner(input: TaggedInputOwner): Boolean {
        val o = input.owner
        return taggedInputOwner === input && input.bridgeValid() && state == State.ON &&
            renderSessions.isCurrent(o.session) && foreground.permits(o.session.lifecycle) &&
            gl === o.session.owner && ui === o.session.source && p === o.params &&
            cam === o.cameraSource && (nextCam == null || nextCam === o.cameraSource) &&
            cameraProjection === o.camera && o.camera.isCurrentBasis(o.basis) &&
            GyroHistory.epoch() == input.gyroEpoch && debugCam == null && rec == null
    }

    private fun ownsTaggedRender(input: TaggedInputOwner?, now: Long): Boolean =
        input != null && taggedInputOwner === input && input.gate.ownsRender(input.key,input.tag,now)

    // Can run on GL, camera, or main. Close admission before posting WebView
    // cancellation. An old callback cannot retire a superseding key.
    private fun retireTaggedInput(input: TaggedInputOwner?, reason: String) {
        if (input == null || !taggedInputRef.compareAndSet(input,null)) return
        val permit = input.gate.retireExact(input.key)
        taggedPresentation.invalidateExact(input.owner,input.tag)
        main.post {
            onTaggedNaturalRetired?.invoke(mapOf(
                "bridgeSession" to input.key.session, "inputEpoch" to input.key.epoch,
                "session" to input.tag.session, "generation" to input.tag.generation,
                "cameraEpoch" to input.tag.epoch, "cameraRevision" to input.tag.revision,
                "mode" to "natural", "reason" to reason,
            ),permit)
        }
    }

    internal fun taggedPermitExpired(permit: NativeSpatialInputGate.Permit) {
        val current = taggedInputOwner ?: return
        if (current.key === permit.freeze && current.gate.isRetiredPermit(permit))
            retireTaggedInput(current,"native input deadline or owner expired")
    }


    /** The passthrough's window provider is handed to ARCore while on. */
    var cameraHook: ((((Int, Int) -> Surface?)?) -> Unit)? = null

    private val main = Handler(Looper.getMainLooper())
    private var thread: HandlerThread? = null
    @Volatile private var gl: Handler? = null

    // Main thread objects.
    private var surfaceView: SurfaceView? = null
    private var flutterView: FlutterView? = null
    private var renderSurface: RenderSurface? = null
    private var screenW = 0
    private var screenH = 0

    /**
     * The record HUD strip under the two rows (2026-11-19, "the sharp HUD"):
     * Flutter's offscreen surface is this many px taller than two screens.
     * While a Framed recording runs, Dart lays the top bar group and the
     * toolbar group out there at the video's own pixel density, and the
     * record pass copies them 1:1 into the margins instead of magnifying the
     * head-locked layer (about 12 px a degree) 2.5 to 3 times.
     */
    private var stripPx = 0

    /** Flutter's surface height, px: two screens and the record HUD strip. */
    private val surfaceH: Int get() = screenH * 2 + stripPx
    private var wanted = false
    private val foreground = CompositorForeground()
    // Keep shared GL fields owned by the old thread until teardown finishes.
    private var retiring = false
    private var resumeNotBefore = 0L
    private var queuedStart: Runnable? = null

    private fun cancelQueuedStart() {
        queuedStart?.let { main.removeCallbacks(it) }
        queuedStart = null
    }

    private fun queueStart() {
        cancelQueuedStart()
        if (!wanted || !foreground.visible() || retiring || state != State.OFF) return
        val ticket = foreground.ticket()
        val start = Runnable {
            queuedStart = null
            if (!foreground.permits(ticket) || !wanted || retiring || state != State.OFF) return@Runnable
            val latest = p ?: return@Runnable
            val error = enter(latest)
            if (error != null) onAutoOff?.invoke(error)
        }
        queuedStart = start
        main.postDelayed(start, (resumeNotBefore - SystemClock.uptimeMillis()).coerceAtLeast(0L))
    }

    // GL thread objects.
    private var display: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var context: EGLContext = EGL14.EGL_NO_CONTEXT
    private var config: EGLConfig? = null
    private var pbuffer: EGLSurface = EGL14.EGL_NO_SURFACE
    private var window: EGLSurface = EGL14.EGL_NO_SURFACE
    private var winW = 0
    private var winH = 0
    @Volatile private var ui: HwImageSource? = null
    @Volatile private var cam: HwImageSource? = null
    @Volatile private var nextCam: HwImageSource? = null
    private var retiredCam: HwImageSource? = null
    private var uiTex = 0
    private var camTex = 0
    // One panorama at a time; loaded on the GL thread only when selected.
    private var environmentTex = 0
    private var loadedEnvironment: EnvironmentMode? = null
    private var eyeProgram = 0
    private var stripProgram = 0
    private var stripFbo = 0
    private var stripTex = 0
    private val stripPixels: ByteBuffer = ByteBuffer.allocateDirect(GeometryStrip.V2_CELLS * 4).order(ByteOrder.nativeOrder())
    private var choreographer: Choreographer? = null
    @Volatile private var running = false
    private var loopTicket = 0L
    private val renderSessions = RenderSurfaceSessions()

    /** Granted EGL context priority: high, medium, low or "default". */
    @Volatile var priority = "default"
        private set

    // Parameters from Dart (logical px), set on the main thread, read on GL.
    @Volatile private var p: Params? = null

    /**
     * The wearer's hands in front of the windows: the mask is computed in the camera picture at a quarter of its
     * resolution (the pass program, scissored to the hands' box) once per new
     * camera or hand frame, and a second eye program takes it from there with
     * an edge-aware upsample (the eye program above stays as it was and draws
     * whenever no hand or pointer is in view, the switch is off or the mask's
     * programs fail to build).
     */
    val hands = HandOcclusion()

    /** The mask model's outline in the mask pass (HandModelMaskGl), when its Developer switch is on. */
    val modelMask = HandModelMaskGl()
    private var maskGlsl: String? = null
    private var maskUpGlsl: String? = null
    private var maskProgram = 0 // 0 not built yet, -1 failed
    private var passProgram = 0
    private var maskTex = 0
    private var maskFbo = 0
    private var maskW = 0
    private var maskH = 0
    private var maskDirty = true
    private var maskVersion = -1L
    private var maskTun: HandOcclusion.Tun? = null
    private val maskBoxUv = FloatArray(4)
    private var maskPxSum = 0L
    private var maskPasses = 0
    @Volatile var maskState = "off"
        private set

    /**
     * The pointer and pinch feedback drawn in front of the hands (Dart sends
     * it with each frame it draws): the frame's head pose time, per eye up to
     * two cursors (x, y in the world layer's eye px at that pose, kind 1 ring
     * or 2 dot, the press flash 0..1 or -1), and per hand the pinch ring
     * (pointer u, v, radius px, pinching 0 or 1).
     */
    class Overlay(val poseNs: Long, val cursors: FloatArray, val rings: FloatArray, val worldHints: FloatArray)

    @Volatile var overlay: Overlay? = null

    class Eye(
        val axisX: Float, val axisY: Float, val focal: Float,
        val camRect: FloatArray,
        /** axisX, axisY, lensPx, scale, k1, k2, bandL, bandT, bandR, bandB; null: no lens pass. */
        val lens: FloatArray?,
    )

    class Params(
        val eyeW: Float, val eyeH: Float, val dpr: Float,
        val eyes: List<Eye>,
        val rollSign: Double,
        val camLatencyNs: Long,
        val predictNs: Long,
        val nativeCamera: Boolean,
        val flipCam: Boolean,
        val flipUi: Boolean,
        /** The recording's centre view (CentreEyeScene); null: no native recording. */
        val rec: RecordGeometry? = null,
        /** Flutter's surface gets the record HUD strip under its two rows (read at the start only). */
        val recordStrip: Boolean = true,
        val requestedProjectionEpoch: Long = 0L,
        val retiringProjectionEpoch: Long = 0L,
        val environmentMode: EnvironmentMode = EnvironmentMode.CAMERA,
        val acceptedProjectionEpoch: Long = 0L,
        val acceptedProjectionRevision: Long = 0L,
    )

    /** Flutter's surface height in logical px (the shaders' uUiSize.y): two eye rows and the strip. */
    private fun uiHeight(params: Params): Float {
        val u = ui
        return if (u != null && params.dpr > 0f) u.height / params.dpr else params.eyeH * 2
    }

    /** The record HUD strip's height, px (0: none); the shell reads it from its own size too. */
    val recordStripPx: Int get() = stripPx

    // Stats (GL thread writes, any thread reads).
    private var statAt = 0L
    private var swaps = 0
    private var misses = 0
    private var uiLatches = 0
    private var camLatches = 0
    private var lastFrameNs = 0L
    private var stallLoggedAt = 0L
    private val composeMs = Stat()
    private val latchMs = Stat()
    private val readMs = Stat()
    private val swapMs = Stat()
    private val uiWarpMs = Stat()
    private val uiWarpDeg = Stat()
    private val camWarpMs = Stat()
    private val camWarpDeg = Stat()
    private val mtpMs = Stat()
    private val handN = Stat()
    private val handCov = Stat()
    private val handConf = Stat()
    private val handAge = Stat()
    private val handLead = Stat()
    private val gpuAll = Stat()
    private val gpuHands = Stat()
    private val gpuBase = Stat()
    private val colourMs = Stat()
    private var baseGpuMs: Double? = null
    @Volatile private var snapshot: Map<String, Any?> = emptyMap()
    private var badStrip = 0
    private var badStripTotal = 0L
    private var camClockFallbacks = 0L
    private var uiPoseNs = 0L
    private val uiSourcePose = UiSourcePose()
    private val uiPoseWatchdog = UiPoseWatchdog()
    private var uiSeq = -1L
    private var uiTagged = false
    private var uiLegacyVisible = false
    private var uiGeometryGeneration = 0L
    private val uiStripCells: Int get() = if (uiTagged) GeometryStrip.V2_CELLS else GeometryStrip.V1_CELLS
    private var lastUiAt = 0L
    private var startedAt = 0L
    @Volatile var cameraProjection: NativeCameraProjection.Frames? = null
    @Volatile var handProjection: CalibratedHandFeed<HandFeed.Frame>? = null
    @Volatile var onProjectionPresented: ((NativeCameraProjection.Stamp) -> Unit)? = null
    @Volatile var onLegacyViewportPresented: ((Long) -> Unit)? = null
    private var legacyNoticeEpoch = 0L
    private var lastProjectionNoticeAt = 0L
    private var lastProjectionNoticeEpoch = 0L
    private var camNs = 0L
    private val latchedCameraStamp = NativeCameraProjection.Latched()
    private var frameProjection: NativeCameraProjection? = null
    @Volatile private var committedProjectionEpoch = 0L
    private var periodNs = 16_666_667L
    private val cadence = SustainedFrameCadence()
    @Volatile private var requestedHz = 60f
    private var cadenceReadNs = Long.MIN_VALUE
    private var cadenceTarget = -1f

    fun setTargetRate(hz: Float) {
        requestedHz = hz
        if (android.os.Build.VERSION.SDK_INT >= 30) {
            try {
                surfaceView?.holder?.surface?.takeIf { it.isValid }?.setFrameRate(hz, Surface.FRAME_RATE_COMPATIBILITY_DEFAULT)
            } catch (_: Throwable) {}
        }
    }

    private class Stat {
        private val v = DoubleArray(256)
        private var n = 0
        fun add(x: Double) {
            if (n < v.size) v[n++] = x
        }
        fun median(): Double? {
            if (n == 0) return null
            val s = v.copyOf(n)
            s.sort()
            return Math.round(s[n / 2] * 10) / 10.0
        }
        fun p90(): Double? {
            if (n == 0) return null
            val s = v.copyOf(n)
            s.sort()
            return Math.round(s[((n - 1) * 0.9).toInt()] * 10) / 10.0
        }
        fun clear() {
            n = 0
        }
    }

    // ---------------------------------------------------------------- main thread

    // ---------------------------------------------------------------- the recording

    /**
     * The recording drawn by the compositor: after each display frame, one more pass draws the
     * centre view (one undistorted 16:9 picture at the camera's true field
     * of view: the camera, the left eye's world layer read at the centre eye's
     * directions, the head-locked layer, the hands in front, the pointer, the
     * privacy plates) straight into the H.264 encoder's input Surface, from
     * the same textures the eyes were drawn with, with the frame's vsync time
     * as its presentation time. Same EGL context, same thread: an EGL window
     * surface on the encoder's Surface, swap interval 0, and the pass is left
     * out (counted) while the encoder is more than three frames behind, so
     * the wearer's frame never waits for the encoder. The file's frames sit
     * on a constant grid at the rate chosen at the start ([RecordSchedule]:
     * 30 fps by default, 60 on request, never changed inside a file): the
     * pass draws a new picture into its own texture once per slot and copies
     * it to the encoder; a slot the display skipped repeats the picture
     * before, caught up over the next frames, never more than two writes a
     * frame and never while the encoder holds [RecordSchedule.maxInFlight].
     */
    private class Rec(val target: RecordTarget, val surface: Surface, val w: Int, val h: Int) {
        var egl: EGLSurface = EGL14.EGL_NO_SURFACE
        val released = CountDownLatch(1)
        val schedule = RecordSchedule(target.targetFps)
        val plan = LongArray(8)
        /** The last picture, kept to fill the slots the display skipped (and drawn once, read for each slot). */
        var fbo = 0
        var fboTex = 0
        var hasPicture = false
        var environmentMode: EnvironmentMode? = null
        /** The compositor's own rate before the recording (for the log). */
        var baseFps = 60.0
        var lateDrops = 0
        var frames = 0
        var everDrawn = false
        // The last second's figures (recStats).
        var secFresh = 0
        var secRepeats = 0
        var secDeferred = 0L
        var secLeftOut = 0L
        var secLagMs = 0.0
    }

    @Volatile private var rec: Rec? = null
    private var recProgram = 0
    private var recConfig: EGLConfig? = null
    private val recMs = Stat()
    private val recGpuMs = Stat()
    private val recQueries = IntArray(3)
    private var recQueryLive = 0
    private var recQueryNext = 0
    private var recFrames = 0
    private val recCur = FloatArray(8)
    private val recRing = FloatArray(8)
    private val recOvBox = FloatArray(4)
    private val recPlates = FloatArray(PLATES * 8)
    private val recHudCut = FloatArray(8)
    private val recMag = FloatArray(8)
    private val barIndex = IntArray(2)
    private val recDst = FloatArray(8)
    private var recFramedN = 0
    /** Per framed group: (strip x0, y0 px, video x0, y0 px) and whether it is copied 1:1 from the strip. */
    private val recSharp = FloatArray(8)
    private val recSharpOn = IntArray(2)
    /** Framed groups drawn from the strip / from the head-locked layer (the log's figures). */
    private var recSharpGroups = 0L
    private var recFilteredGroups = 0L
    private var recWindowM = 0f
    private val recLoc = HashMap<String, Int>()
    private var recLocProg = 0
    private val recDrawMs = Stat()
    private val recSwapMs = Stat()

    /**
     * What the recording must leave out, from Dart while a recording runs:
     * the privacy plates (each four corners in the left eye's world-layer px:
     * the glass keyboard over a password field and the window holding it),
     * the debug HUD's box in each eye's head-locked layer (l, t, r, b; -1
     * none) unless it is wanted in the video, and the windows' distance for
     * the centre eye's half-IPD shift.
     */
    class RecordMask(
        val plates: FloatArray,
        val hudCut: FloatArray,
        val windowM: Float,
        /** The head-locked controls shown bigger in the video (l, t, r, b, the left eye's head-locked px; at most two). */
        val bars: FloatArray = FloatArray(0),
        /** How much bigger (1: true size). */
        val hudScale: Float = 1f,
        /** Framed: the bars drawn in the video's top and bottom margins instead of magnified in place. */
        val framed: Boolean = false,
        /**
         * Per entry of [bars] (l, t, r, b, Flutter surface px; -1 none): the
         * same group laid out in the record HUD strip at the video's density,
         * copied 1:1 into the margin (Framed only; else the old filtered read).
         */
        val sharp: FloatArray = FloatArray(0),
    )

    @Volatile private var recMask: RecordMask? = null
    @Volatile private var recMaskPrev: RecordMask? = null

    fun recordMask(m: RecordMask) {
        recMaskPrev = recMask
        recMask = m
    }

    /** Whether a recording is drawn here now. */
    val recording: Boolean get() = rec != null

    /**
     * Takes the encoder's input [surface] for the recording; null when it
     * is drawn here from the next display frame on, else why not (the
     * recording then takes Flutter's path). Any thread; waits for the GL
     * thread up to a second.
     */
    fun attachRecorder(surface: Surface, w: Int, h: Int, target: RecordTarget): String? {
        if (!foreground.visible()) return "the activity is paused"
        if (state != State.ON) return "the native compositor is ${state.name.lowercase()}"
        if (rec != null) return "a recording is already drawn here"
        val params = p ?: return "no parameters"
        if (params.rec == null) return "no record geometry from Dart"
        val h0 = gl ?: return "no GL thread"
        val latch = CountDownLatch(1)
        var err: String? = null
        h0.post {
            try {
                err = attachOnGl(surface, w, h, target)
            } catch (e: Throwable) {
                err = "${e.javaClass.simpleName}: ${e.message}"
            }
            latch.countDown()
        }
        if (!latch.await(1, TimeUnit.SECONDS)) return "the GL thread did not answer"
        return err
    }

    private fun attachOnGl(surface: Surface, w: Int, h: Int, target: RecordTarget): String? {
        if (display == EGL14.EGL_NO_DISPLAY) return "no EGL display"
        // A recordable config for the encoder's surface only (the display's
        // own config stays as it is).
        if (recConfig == null) {
            val attribs = intArrayOf(
                EGL14.EGL_RED_SIZE, 8, EGL14.EGL_GREEN_SIZE, 8, EGL14.EGL_BLUE_SIZE, 8, EGL14.EGL_ALPHA_SIZE, 8,
                EGL14.EGL_RENDERABLE_TYPE, 0x40 /* EGL_OPENGL_ES3_BIT */,
                EGL14.EGL_SURFACE_TYPE, EGL14.EGL_WINDOW_BIT,
                EGL_RECORDABLE_ANDROID, 1,
                EGL14.EGL_NONE,
            )
            val configs = arrayOfNulls<EGLConfig>(1)
            val n = IntArray(1)
            recConfig = if (EGL14.eglChooseConfig(display, attribs, 0, configs, 0, 1, n, 0) && n[0] > 0) configs[0] else config
        }
        var egl = EGL14.eglCreateWindowSurface(display, recConfig, surface, intArrayOf(EGL14.EGL_NONE), 0)
        if (egl == EGL14.EGL_NO_SURFACE && recConfig !== config) {
            egl = EGL14.eglCreateWindowSurface(display, config, surface, intArrayOf(EGL14.EGL_NONE), 0)
        }
        if (egl == EGL14.EGL_NO_SURFACE) return "eglCreateWindowSurface on the encoder failed: 0x${Integer.toHexString(EGL14.eglGetError())}"
        val back = if (window != EGL14.EGL_NO_SURFACE) window else pbuffer
        if (!EGL14.eglMakeCurrent(display, egl, egl, context)) {
            var e = EGL14.eglGetError()
            EGL14.eglMakeCurrent(display, back, back, context)
            EGL14.eglDestroySurface(display, egl)
            // The recordable config does not fit the context: the display's own.
            egl = if (recConfig !== config) EGL14.eglCreateWindowSurface(display, config, surface, intArrayOf(EGL14.EGL_NONE), 0) else EGL14.EGL_NO_SURFACE
            if (egl == EGL14.EGL_NO_SURFACE || !EGL14.eglMakeCurrent(display, egl, egl, context)) {
                if (egl != EGL14.EGL_NO_SURFACE) {
                    e = EGL14.eglGetError()
                    EGL14.eglMakeCurrent(display, back, back, context)
                    EGL14.eglDestroySurface(display, egl)
                }
                return "the encoder's surface does not fit the compositor's context: 0x${Integer.toHexString(e)}"
            }
            recConfig = config
        }
        // Never wait for the encoder's vsync (it has none); the backlog check
        // keeps its queue short.
        EGL14.eglSwapInterval(display, 0)
        if (recProgram == 0) {
            try {
                recProgram = link(VERTEX, EYE_MASK_HEAD + REC_HEAD + (maskUpGlsl ?: NO_MASK_UP) + EYE_OVERLAY + REC_MAIN)
            } catch (e: Throwable) {
                EGL14.eglMakeCurrent(display, back, back, context)
                EGL14.eglDestroySurface(display, egl)
                return "record program not built: ${e.message?.take(200)}"
            }
        }
        EGL14.eglMakeCurrent(display, back, back, context)
        if (timerQueries && recQueries[0] == 0) GLES30.glGenQueries(recQueries.size, recQueries, 0)
        val ids = IntArray(1)
        GLES30.glGenTextures(1, ids, 0)
        val fboTex = ids[0]
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, fboTex)
        GLES30.glTexStorage2D(GLES30.GL_TEXTURE_2D, 1, GLES30.GL_RGBA8, w, h)
        GLES30.glGenFramebuffers(1, ids, 0)
        val fbo = ids[0]
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, fbo)
        GLES30.glFramebufferTexture2D(GLES30.GL_FRAMEBUFFER, GLES30.GL_COLOR_ATTACHMENT0, GLES30.GL_TEXTURE_2D, fboTex, 0)
        val fboOk = GLES30.glCheckFramebufferStatus(GLES30.GL_FRAMEBUFFER) == GLES30.GL_FRAMEBUFFER_COMPLETE
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        if (!fboOk) {
            GLES30.glDeleteFramebuffers(1, intArrayOf(fbo), 0)
            GLES30.glDeleteTextures(1, intArrayOf(fboTex), 0)
            EGL14.eglDestroySurface(display, egl)
            return "the record pass's picture buffer is incomplete"
        }
        recQueryLive = 0
        recMs.clear()
        recGpuMs.clear()
        // The mask is kept from the last recording: Dart sends it only when
        // it changes, so what it sent last is what holds now.
        val r = Rec(target, surface, w, h)
        r.egl = egl
        r.fbo = fbo
        r.fboTex = fboTex
        val hz = 1e9 / periodNs
        r.baseFps = minOf(hz, (snapshot["fps"] as? Double)?.takeIf { it > 1 } ?: hz)
        retireTaggedInput(taggedInputOwner,"recording began")
        rec = r
        return null
    }

    /** Lets go of the encoder's surface (the recording stops); waits for the GL thread up to a second. */
    fun detachRecorder() {
        val r = rec ?: return
        // When leave() came first it has posted the release already.
        gl?.post { releaseRec(r, "stopped", lost = false) }
        r.released.await(1, TimeUnit.SECONDS)
    }

    private fun releaseRec(r: Rec, reason: String, lost: Boolean) {
        if (r.released.count == 0L) return
        if (rec === r) rec = null
        if (r.egl != EGL14.EGL_NO_SURFACE && display != EGL14.EGL_NO_DISPLAY) {
            val back = if (window != EGL14.EGL_NO_SURFACE) window else pbuffer
            EGL14.eglMakeCurrent(display, back, back, context)
            EGL14.eglDestroySurface(display, r.egl)
            r.egl = EGL14.EGL_NO_SURFACE
            if (r.fbo != 0) GLES30.glDeleteFramebuffers(1, intArrayOf(r.fbo), 0)
            if (r.fboTex != 0) GLES30.glDeleteTextures(1, intArrayOf(r.fboTex), 0)
            r.fbo = 0
            r.fboTex = 0
        }
        r.released.countDown()
        val sc = r.schedule
        if (lost) r.target.lost(reason)
    }

    private fun releaseRecNoGl(r: Rec, reason: String) {
        if (rec === r) rec = null
        r.released.countDown()
        r.target.lost("the native compositor left: $reason")
    }

    private fun recordFrame(r: Rec, params: Params, frameNs: Long, hasCam: Boolean, hasUi: Boolean, handsDrawn: Boolean, overlayNow: Boolean) {
        val g = params.rec ?: return
        // Never repeat a cached picture of the previous background.
        if (r.environmentMode != params.environmentMode) {
            r.environmentMode = params.environmentMode
            r.hasPicture = false
        }
        if (r.egl == EGL14.EGL_NO_SURFACE || !r.target.accepts(frameNs)) return
        // Nothing before the first word from Dart on what to leave out (a
        // password plate, the debug HUD): seen on the emulator, a starved
        // Flutter sent none and the HUD was in the video. Flutter not
        // drawing for 3 s ends the compositor anyway.
        if (recMask == null) return
        val ptsNs = frameNs - r.target.t0Ns
        if (ptsNs < 0) {
            r.lateDrops++
            r.target.dropped("late")
            return
        }
        val sc = r.schedule
        r.secLagMs = maxOf(r.secLagMs, sc.lagMs(ptsNs))
        val given = sc.leftOut
        val n = sc.plan(ptsNs, r.target.backlog(), r.plan)
        // Slots given up (the encoder could not keep the rate for a second): counted for the file's log.
        for (k in 0 until (sc.leftOut - given).toInt()) r.target.dropped("backlog")
        if (n == 0) return
        val fresh = sc.freshLast(ptsNs, r.plan, n)
        val c0 = System.nanoTime()
        if (!EGL14.eglMakeCurrent(display, r.egl, r.egl, context)) {
            releaseRec(r, "eglMakeCurrent on the encoder's surface failed: 0x${Integer.toHexString(EGL14.eglGetError())}", lost = true)
            EGL14.eglMakeCurrent(display, window, window, context)
            return
        }
        var ok = true
        var drew = false
        var swapNs = 0L
        for (i in 0 until n) {
            val slot = r.plan[i]
            val isFresh = fresh && i == n - 1 || !r.hasPicture
            if (isFresh) {
                // A new picture: the display frame's own slot (or the very first).
                val q = beginRecTimer()
                GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, r.fbo)
                drawRecord(params, g, r, hasCam, hasUi, handsDrawn, overlayNow)
                GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
                if (q >= 0) GLES30.glEndQuery(GL_TIME_ELAPSED_EXT)
                r.hasPicture = true
                drew = true
            }
            val cs = System.nanoTime()
            ok = present(r, slot)
            swapNs += System.nanoTime() - cs
            if (!ok) break
            sc.wrote(slot, isFresh)
            if (isFresh) r.secFresh++ else r.secRepeats++
        }
        val c1 = System.nanoTime()
        val err = if (ok) 0 else EGL14.eglGetError()
        EGL14.eglMakeCurrent(display, window, window, context)
        if (!ok) {
            releaseRec(r, "eglSwapBuffers on the encoder's surface failed: 0x${Integer.toHexString(err)}", lost = true)
            return
        }
        recDrawMs.add((c1 - c0 - swapNs) / 1e6)
        recSwapMs.add(swapNs / 1e6)
        if (!r.everDrawn && drew) {
            r.everDrawn = true
        }
        recMs.add((c1 - c0) / 1e6)
    }

    /** Copies the kept picture to the encoder's surface for [slot] (current: the encoder's surface). */
    private fun present(r: Rec, slot: Long): Boolean {
        GLES30.glBindFramebuffer(GLES30.GL_READ_FRAMEBUFFER, r.fbo)
        GLES30.glBindFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, 0)
        GLES30.glBlitFramebuffer(0, 0, r.w, r.h, 0, 0, r.w, r.h, GLES30.GL_COLOR_BUFFER_BIT, GLES30.GL_NEAREST)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        val ptsUs = r.schedule.ptsUs(slot)
        EGLExt.eglPresentationTimeANDROID(display, r.egl, ptsUs * 1000)
        if (!EGL14.eglSwapBuffers(display, r.egl)) return false
        r.frames++
        recFrames++
        r.target.submitted(ptsUs, System.nanoTime())
        return true
    }

    private fun beginRecTimer(): Int {
        if (!timerQueries || recQueries[0] == 0) return -1
        for (k in recQueries.indices) {
            if (recQueryLive and (1 shl k) == 0) continue
            val avail = IntArray(1)
            GLES30.glGetQueryObjectuiv(recQueries[k], GLES30.GL_QUERY_RESULT_AVAILABLE, avail, 0)
            if (avail[0] == 0) continue
            val ns = IntArray(1)
            GLES30.glGetQueryObjectuiv(recQueries[k], GLES30.GL_QUERY_RESULT, ns, 0)
            recQueryLive = recQueryLive and (1 shl k).inv()
            val disjoint = IntArray(1)
            GLES30.glGetIntegerv(GL_GPU_DISJOINT_EXT, disjoint, 0)
            if (disjoint[0] == 0) recGpuMs.add((ns[0].toLong() and 0xffffffffL) / 1e6)
        }
        val k = recQueryNext
        if (recQueryLive and (1 shl k) != 0) return -1
        recQueryNext = (recQueryNext + 1) % recQueries.size
        recQueryLive = recQueryLive or (1 shl k)
        GLES30.glBeginQuery(GL_TIME_ELAPSED_EXT, recQueries[k])
        return k
    }

    private fun drawRecord(params: Params, g: RecordGeometry, r: Rec, hasCam: Boolean, hasUi: Boolean, handsDrawn: Boolean, overlayNow: Boolean) {
        val prog = recProgram
        val e0 = params.eyes[0]
        val e1 = params.eyes.getOrNull(1)
        val mask = recMask
        // Looked up once per program: each lookup is a driver round trip
        // (on the emulator's GL translator a synchronous one).
        if (recLocProg != prog) {
            recLoc.clear()
            recLocProg = prog
        }
        fun loc(n: String) = recLoc.getOrPut(n) { GLES30.glGetUniformLocation(prog, n) }
        val prev = recMaskPrev
        // The windows' depth eases to a new value over about 150 ms: a jump
        // (the nearest window changing) moved every window at once.
        val windowTarget = mask?.windowM ?: 1.2f
        recWindowM = if (recWindowM <= 0f) windowTarget else recWindowM + (windowTarget - recWindowM) * 0.12f
        val windowM = recWindowM
        val wL = g.worldShiftPx(e0.focal, windowM, true)
        val wR = g.worldShiftPx(e0.focal, windowM, false)
        GLES30.glViewport(0, 0, r.w, r.h)
        GLES30.glUseProgram(prog)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, camTex)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE1)
        GLES30.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, uiTex)
        GLES30.glUniform1i(loc("uCam"), 0)
        GLES30.glUniform1i(loc("uUi"), 1)
        GLES30.glUniform2f(loc("uEye"), params.eyeW, params.eyeH)
        GLES30.glUniform2f(loc("uUiSize"), params.eyeW * params.eyes.size, uiHeight(params))
        GLES30.glUniform1i(loc("uHasCam"), if (hasCam && params.environmentMode.showsCamera) 1 else 0)
        GLES30.glUniform1i(loc("uHasUi"), if (hasUi) 1 else 0)
        GLES30.glUniform1i(loc("uFlipCam"), if (params.flipCam) 1 else 0)
        GLES30.glUniform1i(loc("uFlipUi"), if (params.flipUi) 1 else 0)
        // The video is drawn from the camera frame's own pose (2026-11-19):
        // the camera fills the frame exactly (the frame is the largest 16:9
        // inside its picture), and the windows are turned into that pose
        // (UI pose <- now <- camera pose). The headset's late warp (camera
        // pose -> now) turned the picture inside the frame instead, so the
        // frame's edges showed black wedges whenever the head moved (the
        // my "black lines", frames at 3.1 s and 7.6 s of my file).
        // The head-locked layer stays fixed in the frame either way.
        if (hasCam) {
            PoseMath.transpose(sCam, recCamT)
            PoseMath.mul(sUi, recCamT, recUiFromCam)
        } else {
            System.arraycopy(ident, 0, recCamT, 0, 9)
            System.arraycopy(sUi, 0, recUiFromCam, 0, 9)
        }
        GLES30.glUniformMatrix3fv(loc("uSCam"), 1, false, mat3(ident), 0)
        GLES30.glUniformMatrix3fv(loc("uSUi"), 1, false, mat3(recUiFromCam), 0)
        bindEnvironment(prog, params.environmentMode)
        GLES30.glUniform1f(loc("uF"), e0.focal)
        // The mask's side (as setEyeMaskUniforms, with the cached places).
        GLES30.glActiveTexture(GLES30.GL_TEXTURE2)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, maskTex)
        GLES30.glUniform1i(loc("uMask"), 2)
        GLES30.glUniform2f(loc("uMaskSize"), maxOf(1, maskW).toFloat(), maxOf(1, maskH).toFloat())
        if (handsDrawn && maskTex != 0) {
            GLES30.glUniform4f(loc("uMaskBox"), maskBoxUv[0], maskBoxUv[1], maskBoxUv[2], maskBoxUv[3])
        } else {
            GLES30.glUniform4f(loc("uMaskBox"), -1f, -1f, -1f, -1f)
        }
        val hk = hands.uK
        GLES30.glUniform4f(loc("uHandMix"), hk[1], hk[5], hk[2], hk[6])
        GLES30.glUniform2f(loc("uMaskEdge"), if (hands.tun.edge) 1f else 0f, hands.tun.sigma)
        GLES30.glUniform1f(loc("uUnit"), (e0.focal * Math.tan(Math.toRadians(0.12))).toFloat())
        GLES30.glUniform2f(loc("uRecAxis"), g.axisX, g.axisY)
        GLES30.glUniform4f(loc("uRecCam"), g.camRect[0], g.camRect[1], g.camRect[2], g.camRect[3])
        GLES30.glUniform2f(loc("uAxisL"), e0.axisX, e0.axisY)
        GLES30.glUniform2f(loc("uAxisR"), e1?.axisX ?: e0.axisX, e1?.axisY ?: e0.axisY)
        GLES30.glUniform1i(loc("uTwoEyes"), if (e1 != null) 1 else 0)
        GLES30.glUniform2f(loc("uWShift"), wL, wR)
        GLES30.glUniform2f(loc("uHShift"), g.hudShiftPx(e0.focal, true), g.hudShiftPx(e0.focal, false))
        GLES30.glUniform4f(loc("uStrip"), 0f, params.eyeH - STRIP_CELL - 1, STRIP_CELL * uiStripCells + 1, params.eyeH)
        recHudCut.fill(-10f)
        mask?.hudCut?.let { System.arraycopy(it, 0, recHudCut, 0, minOf(8, it.size)) }
        GLES30.glUniform4fv(loc("uHudCut"), 2, recHudCut, 0)
        // The plates of this mask and the one before (a plate that came a
        // frame late or went a frame early still covers); more than fit:
        // the whole picture is covered.
        var n = 0
        var cover = false
        for (m in listOf(mask, prev)) {
            val pl = m?.plates ?: continue
            var i = 0
            while (i + 8 <= pl.size) {
                if (n < PLATES) {
                    System.arraycopy(pl, i, recPlates, n * 8, 8)
                    n++
                } else {
                    cover = true
                }
                i += 8
            }
        }
        GLES30.glUniform1i(loc("uPlates"), n)
        GLES30.glUniform4fv(loc("uPlate"), PLATES * 2, recPlates, 0)
        GLES30.glUniform1i(loc("uCover"), if (cover) 1 else 0)
        // The head-locked controls bigger in the video, the hands and the
        // pointer over them alike (one map for every layer).
        var mags = 0
        val bars = mask?.bars
        val k = mask?.hudScale ?: 1f
        val framed = mask?.framed == true
        if (bars != null && (k > 1.001f || framed)) {
            var i = 0
            while (i + 4 <= bars.size && mags < 2) {
                val b = g.hudBoxToFrame(bars, i, e0.axisX, e0.axisY, e0.focal)
                barIndex[mags] = i / 4
                i += 4
                // A bar outside the video (its centre off the frame) is not magnified.
                val cx = (b[0] + b[2]) / 2
                val cy = (b[1] + b[3]) / 2
                // Framed: brought into the margins wherever it is (a bar above the
                // camera's field is exactly the one the video would lose).
                if (!framed && (cx < 0 || cy < 0 || cx > g.frameW || cy > g.frameH)) continue
                System.arraycopy(b, 0, recMag, mags * 4, 4)
                if (framed) RecordGeometry.framedBox(b, 0, k, g.frameW, g.frameH, recDst, mags * 4)
                mags++
            }
        }
        // Framed: no magnification in place (the room and the windows stay
        // straight); the groups are drawn at their places in the margins.
        var scrimTop = 0f
        var scrimBottom = 0f
        if (framed) {
            for (i in 0 until mags) {
                val o = i * 4
                if (recDst[o + 1] < g.frameH / 2) scrimTop = maxOf(scrimTop, recDst[o + 3] + g.frameH * RecordGeometry.FRAME_MARGIN)
                else scrimBottom = maxOf(scrimBottom, g.frameH - recDst[o + 1] + g.frameH * RecordGeometry.FRAME_MARGIN)
            }
        }
        // The sharp HUD (2026-11-19): a group Dart laid out in the record HUD
        // strip at the video's own density is copied 1:1 (one texel a video
        // px) into its margin box, snapped to whole video px; else it is read
        // from the head-locked layer through the Catmull-Rom filter as before.
        recSharpOn[0] = 0
        recSharpOn[1] = 0
        val vid = r.w / g.frameW
        if (framed) {
            val sharp = mask?.sharp
            for (i in 0 until mags) {
                val o = i * 4
                val sb = RecordGeometry.sharpBox(sharp, barIndex[i] * 4, recMag, o, k, vid) ?: continue
                RecordGeometry.snapDst(recDst, o, sb[2], sb[3], vid, r.h.toFloat(), recSharp, o)
                recSharp[o] = sb[0]
                recSharp[o + 1] = sb[1]
                recSharpOn[i] = 1
            }
            for (i in 0 until mags) if (recSharpOn[i] == 1) recSharpGroups++ else recFilteredGroups++
        }
        GLES30.glUniform4fv(loc("uSharp"), 2, recSharp, 0)
        GLES30.glUniform1iv(loc("uSharpOn"), 2, recSharpOn, 0)
        GLES30.glUniform1f(loc("uVid"), vid)
        GLES30.glUniform2f(loc("uUiPx"), (ui?.width ?: 1).toFloat(), (ui?.height ?: 1).toFloat())
        GLES30.glUniform1i(loc("uFramed"), if (framed) mags else 0)
        GLES30.glUniform4fv(loc("uDst"), 2, recDst, 0)
        GLES30.glUniform2f(loc("uScrim"), scrimTop, scrimBottom)
        GLES30.glUniform2f(loc("uFrame"), g.frameW, g.frameH)
        GLES30.glUniform1f(loc("uRecDpr"), params.dpr)
        recFramedN = if (framed) mags else 0
        if (framed) mags = 0
        val hudK = k
        GLES30.glUniform1i(loc("uMags"), mags)
        GLES30.glUniform4fv(loc("uMag"), 2, recMag, 0)
        GLES30.glUniform1f(loc("uMagK"), k)
        GLES30.glUniform1f(loc("uMagFall"), g.frameH * MAG_FALL)
        // The pointer: the left eye's, moved to the centre view (cursors sit
        // on windows: the world shift; the pinch rings on the hand: none).
        var ov = false
        recOvBox.fill(0f)
        if (overlayNow && overlayOn && ovBox[2] > ovBox[0]) {
            for (k in 0 until 2) {
                val o = k * 4
                recCur[o] = RecordGeometry.fromEye(curEye[o], e0.axisX, g.axisX, wL)
                recCur[o + 1] = g.axisY + (curEye[o + 1] - e0.axisY)
                recCur[o + 2] = curEye[o + 2]
                recCur[o + 3] = curEye[o + 3]
                // Framed: a cursor on a head-locked group goes with the group
                // (it points at the same button in the video).
                var onGroup = false
                if (framed) {
                    val hx = RecordGeometry.fromEye(curEye[o], e0.axisX, g.axisX, g.hudShiftPx(e0.focal, true))
                    for (i in 0 until recFramedN) {
                        val b = i * 4
                        if (hx >= recMag[b] && hx <= recMag[b + 2] && recCur[o + 1] >= recMag[b + 1] && recCur[o + 1] <= recMag[b + 3]) {
                            val sx = RecordGeometry.groupScale(recMag, recDst, b, 0, hudK)
                            val sy = RecordGeometry.groupScale(recMag, recDst, b, 1, hudK)
                            recCur[o] = (recDst[b] + recDst[b + 2]) / 2 + (hx - (recMag[b] + recMag[b + 2]) / 2) * sx
                            recCur[o + 1] = (recDst[b + 1] + recDst[b + 3]) / 2 + (recCur[o + 1] - (recMag[b + 1] + recMag[b + 3]) / 2) * sy
                            onGroup = true
                            break
                        }
                    }
                }
                // A cursor on a window (not moved with a group): from the
                // pose of now into the camera frame's pose the video is drawn in.
                if (!onGroup) {
                    val c = Eye(g.axisX, g.axisY, e0.focal, g.camRect, null)
                    turnBack(sCamT(), c, recCur[o], recCur[o + 1])?.let { px ->
                        recCur[o] = px[0]
                        recCur[o + 1] = px[1]
                    }
                }
                // The ring at its camera point: the video is in the camera's
                // pose, so it is drawn where the camera saw the hand.
                recRing[o + 2] = 0f
                if (ringUv[k * 2] >= 0f) {
                    recRing[o] = ringUv[k * 2] * g.camRect[2] + g.camRect[0]
                    recRing[o + 1] = ringUv[k * 2 + 1] * g.camRect[3] + g.camRect[1]
                    recRing[o + 2] = ringEye[o + 2]
                    recRing[o + 3] = ringEye[o + 3]
                }
            }
            // The left eye's box moved to the centre, widened by the shift.
            val dx = g.axisX - e0.axisX
            val dy = g.axisY - e0.axisY
            val grow = Math.abs(wL) + 2f
            recOvBox[0] = ovBox[0] + dx - grow
            recOvBox[1] = ovBox[1] + dy - 2f
            recOvBox[2] = ovBox[2] + dx + grow
            recOvBox[3] = ovBox[3] + dy + 2f
            // The cursors where they are drawn now (turned into the camera's pose).
            val cr = e0.focal * Math.tan(Math.toRadians(0.12)).toFloat() * 32f + 4f
            for (k in 0 until 2) {
                val o = k * 4
                if (recCur[o + 2] <= 0f) continue
                recOvBox[0] = minOf(recOvBox[0], recCur[o] - cr)
                recOvBox[1] = minOf(recOvBox[1], recCur[o + 1] - cr)
                recOvBox[2] = maxOf(recOvBox[2], recCur[o] + cr)
                recOvBox[3] = maxOf(recOvBox[3], recCur[o + 1] + cr)
            }
            for (k in 0 until 2) {
                val o = k * 4
                val rr = recRing[o + 2]
                if (rr <= 0f) continue
                recOvBox[0] = minOf(recOvBox[0], recRing[o] - rr - 10f)
                recOvBox[1] = minOf(recOvBox[1], recRing[o + 1] - rr - 10f)
                recOvBox[2] = maxOf(recOvBox[2], recRing[o] + rr + 10f)
                recOvBox[3] = maxOf(recOvBox[3], recRing[o + 1] + rr + 10f)
            }
            ov = true
        }
        GLES30.glUniform1i(loc("uOverlay"), if (ov) 1 else 0)
        GLES30.glUniform4fv(loc("uCur"), 2, recCur, 0)
        GLES30.glUniform4fv(loc("uRing"), 2, recRing, 0)
        GLES30.glUniform4fv(loc("uOvBox"), 1, recOvBox, 0)
        drawQuad(prog, 0f, 0f, g.frameW, g.frameH)
    }

    /** The record pass's figures for the stats, and the rate step once a second. */
    private fun recStats(secs: Double): Map<String, Any?> {
        val r = rec
        val out: Map<String, Any?> = if (r == null) {
            mapOf("rec" to "off")
        } else {
            val sc = r.schedule
            mapOf(
                "rec" to "on",
                "rec_ms" to recMs.median(), "rec90_ms" to recMs.p90(), "rec_gpu_ms" to recGpuMs.median(),
                "rec_draw_ms" to recDrawMs.median(), "rec_swap_ms" to recSwapMs.median(), "rec_swap90_ms" to recSwapMs.p90(),
                // Frames into the file, of them new pictures, a second.
                "rec_fps" to Math.round(recFrames / secs * 10) / 10.0,
                "rec_new_fps" to Math.round(r.secFresh / secs * 10) / 10.0,
                "rec_repeats" to r.secRepeats,
                "rec_target_fps" to sc.fps,
                // Slots given up this second (the file then shows the picture
                // before for longer), display frames that waited for the
                // encoder, and how far the file was behind real time.
                "rec_left_out" to (sc.leftOut - r.secLeftOut),
                "rec_deferred" to (sc.deferred - r.secDeferred),
                "rec_lag_ms" to Math.round(r.secLagMs * 10) / 10.0,
                "rec_backlog_drops" to (sc.leftOut - r.secLeftOut),
                "rec_late_drops" to r.lateDrops,
                "rec_frames" to r.frames,
                "rec_fills" to sc.repeats,
                // The Framed groups drawn this second from the record HUD
                // strip (1:1) and from the head-locked layer (filtered).
                "rec_hud_sharp" to recSharpGroups,
                "rec_hud_filtered" to recFilteredGroups,
            )
        }
        recSharpGroups = 0
        recFilteredGroups = 0
        if (r != null) {
            r.lateDrops = 0
            r.secFresh = 0
            r.secRepeats = 0
            r.secLeftOut = r.schedule.leftOut
            r.secDeferred = r.schedule.deferred
            r.secLagMs = 0.0
        }
        recFrames = 0
        recMs.clear()
        recGpuMs.clear()
        recDrawMs.clear()
        recSwapMs.clear()
        return out
    }

    /** Turns the compositor on with [params]; null on success, else why not. */
    fun enter(params: Params): String? {
        wanted = true
        p = params
        if (state != State.OFF) return null
        if (!foreground.visible() || retiring || SystemClock.uptimeMillis() < resumeNotBefore) {
            // Accepted, deferred. A refusal would permanently block the Dart
            // client even though this is a normal lifecycle transition.
            queueStart()
            return null
        }
        cancelQueuedStart()
        val fv = activity.findViewById<FlutterView>(FlutterActivity.FLUTTER_VIEW_ID)
            ?: return fail0("no FlutterView")
        val rs = (0 until fv.childCount).map { fv.getChildAt(it) }.firstOrNull { it is RenderSurface } as RenderSurface?
            ?: return fail0("no render surface in the FlutterView")
        if (fv.width <= 0 || fv.height <= 0) return fail0("FlutterView not laid out")
        screenW = fv.width
        screenH = fv.height
        stripPx = if (params.recordStrip) screenH / RECORD_STRIP_SHARE else 0
        state = State.STARTING
        snapshot = emptyMap()
        // A new start counts its own failures: the count of a session that
        // turned itself off would otherwise end this one on its first frame.
        badStrip = 0
        badStripTotal = 0
        val t = HandlerThread("orion-compositor", android.os.Process.THREAD_PRIORITY_URGENT_DISPLAY).apply { start() }
        thread = t
        val h = Handler(t.looper)
        gl = h
        renderSessions.beginOwner(h)
        // EGL, programs, Flutter's offscreen window: synchronous, so a
        // failure leaves Flutter untouched.
        val latch = CountDownLatch(1)
        var error: String? = null
        h.post {
            try {
                initGl()
                ui = HwImageSource.create(screenW, surfaceH) ?: error("no image reader for Flutter's frame")
            } catch (e: Throwable) {
                error = "${e.javaClass.simpleName}: ${e.message}"
            }
            latch.countDown()
        }
        if (!latch.await(2, TimeUnit.SECONDS)) error = "GL setup timed out"
        val uiSurface = ui?.surface
        if (error != null || uiSurface == null) {
            val why = error ?: "no Flutter surface"
            retiring = true
            renderSessions.endOwner(h)
            // Even a failed/timed-out initialization owns the shared fields
            // until its GL cleanup finishes.
            h.post {
                teardownGl()
                t.quitSafely()
                main.post {
                    retiring = false
                    queueStart()
                }
            }
            gl = null
            thread = null
            state = State.OFF
            return fail0(why)
        }
        // The display surface, over Flutter's.
        val sv = SurfaceView(activity)
        val surfaceTicket = foreground.ticket()
        sv.setZOrderMediaOverlay(true)
        sv.holder.addCallback(object : SurfaceHolder.Callback {
            override fun surfaceCreated(holder: SurfaceHolder) {
                val s = holder.surface
                val request = renderSessions.reserve(h) ?: return
                taggedInputOwner?.takeIf { it.owner.session.owner === h }?.let { retireTaggedInput(it,"surface replaced") }
                h.post {
                    if (foreground.permits(surfaceTicket) && gl === h && renderSessions.isRequest(request)) {
                        attachWindow(s, h, surfaceTicket, request)
                    }
                }
            }

            override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
                val s = holder.surface
                val request = renderSessions.reserve(h) ?: return
                taggedInputOwner?.takeIf { it.owner.session.owner === h }?.let { retireTaggedInput(it,"surface replaced") }
                h.post {
                    if (foreground.permits(surfaceTicket) && gl === h && renderSessions.isRequest(request)) {
                        attachWindow(s, h, surfaceTicket, request)
                    }
                }
            }

            override fun surfaceDestroyed(holder: SurfaceHolder) {
                val request = renderSessions.reserve(h)
                if (request != null) taggedInputOwner?.takeIf { it.owner.session.owner === h }?.let { retireTaggedInput(it,"surface destroyed") }
                // leave() may already have retired this owner. Still fence
                // its GL queue before SurfaceHolder destroys the surface.
                val l = CountDownLatch(1)
                if (!h.post {
                    try {
                        if (gl === h && (if (request != null) renderSessions.isRequest(request)
                                else !renderSessions.owns(h))) {
                            detachWindow()
                        }
                    } finally {
                        l.countDown()
                    }
                }) l.countDown()
                l.await(500, TimeUnit.MILLISECONDS)
            }
        })
        activity.addContentView(sv, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        surfaceView = sv
        // Flutter into the offscreen window, twice the height.
        try {
            rs.pause()
            renderer.swapSurface(uiSurface)
            renderer.surfaceChanged(screenW, surfaceH)
            fv.layoutParams = fv.layoutParams.apply { height = surfaceH }
            fv.requestLayout()
        } catch (e: Throwable) {
            leave("swap to the offscreen surface failed: ${e.message}")
            return lastReason
        }
        flutterView = fv
        renderSurface = rs
        if (params.nativeCamera) cameraHook?.invoke(::cameraSurface)
        state = State.ON
        startedAt = SystemClock.elapsedRealtime()
        lastUiAt = startedAt
        lastReason = "on"
        return null
    }

    private fun fail0(why: String): String {
        wanted = false
        cancelQueuedStart()
        lastReason = why
        return why
    }

    // Only the GL thread observes latch provenance and constructs this owner.
    private fun observedNatural(
        session: RenderSurfaceSessions.Session, params: Params, source: HwImageSource?,
        frames: NativeCameraProjection.Frames?, stamp: NativeCameraProjection.Stamp?, now: Long,
    ): TaggedNaturalPresentation.Owner? {
        if (!ownsRenderSession(session) || p !== params || debugCam != null || rec != null ||
            source == null || source !== cam || frames == null || frames !== cameraProjection ||
            stamp == null || !frames.isCurrent(stamp) || !ProjectionFreshness.fresh(stamp.captureNs, now)) return null
        val basis = stamp.basis
        if (!params.nativeCamera || params.environmentMode != EnvironmentMode.CAMERA ||
            params.requestedProjectionEpoch != basis.epoch || params.acceptedProjectionEpoch != basis.epoch ||
            params.acceptedProjectionRevision != basis.revision || params.retiringProjectionEpoch != 0L ||
            committedProjectionEpoch != basis.epoch || frameProjection !== basis.projection ||
            params.eyes.size != 2 || !params.eyeW.isFinite() || !params.eyeH.isFinite() ||
            !params.dpr.isFinite() || params.eyeW <= 0f || params.eyeH <= 0f || params.dpr <= 0f ||
            winW <= 0 || winH <= 0) return null
        if (params.eyes.any { e -> !e.axisX.isFinite() || !e.axisY.isFinite() ||
            !e.focal.isFinite() || e.focal <= 0f || e.camRect.size != 4 ||
            e.camRect.any { !it.isFinite() } || e.camRect[2] <= 0f || e.camRect[3] <= 0f ||
            (e.lens != null && (e.lens.size != 10 || e.lens.any { !it.isFinite() })) }) return null
        val actualUi = ui ?: return null
        if (!TaggedNaturalPresentation.dimensionsMatch(params.eyeW,params.eyeH,params.dpr,
                winW,winH,actualUi.width,actualUi.height,stripPx)) return null
        return TaggedNaturalPresentation.Owner(session, params, source, frames, basis)
    }

    // Main rechecks volatile source/params and the reserved render session;
    // it never reads or reinterprets the actual GL latch or submits a proof.
    private fun taggedOwnerStillCurrent(owner: TaggedNaturalPresentation.Owner,
        stamp: NativeCameraProjection.Stamp, now: Long): Boolean =
        state == State.ON && renderSessions.isCurrent(owner.session) &&
            foreground.permits(owner.session.lifecycle) && gl === owner.session.owner &&
            ui === owner.session.source && p === owner.params && cam === owner.cameraSource &&
            cameraProjection === owner.camera && debugCam == null && rec == null && owner.valid(stamp,now)

    internal fun taggedNaturalOwner(done: (Map<String, Any>?) -> Unit) {
        val h = gl ?: run { done(null); return }
        val finished = AtomicBoolean()
        val timeout = Runnable { if (finished.compareAndSet(false,true)) done(null) }
        main.postDelayed(timeout,1000L)
        if (!h.post glQuery@{
            if (finished.get()) return@glQuery
            val s = renderSessions.current()
            val params = p
            val source = cam
            val frames = cameraProjection
            val stamp = latchedCameraStamp.current(frames,source)
            val now = SystemClock.elapsedRealtimeNanos()
            val owner = if (s != null && params != null) observedNatural(s,params,source,frames,stamp,now) else null
            main.post {
                if (finished.compareAndSet(false,true)) {
                    main.removeCallbacks(timeout)
                    done(if (owner != null && stamp != null && taggedOwnerStillCurrent(owner,stamp,SystemClock.elapsedRealtimeNanos()))
                        mapOf("session" to owner.session.id, "cameraEpoch" to owner.basis.epoch,
                            "cameraRevision" to owner.basis.revision, "mode" to "natural") else null)
                }
            }
        }) {
            main.removeCallbacks(timeout)
            if (finished.compareAndSet(false,true)) done(null)
        }
    }

    internal fun prepareTaggedNatural(sessionId: Long, generation: Long, cameraEpoch: Long,
        revision: Long, gate: NativeSpatialInputGate, key: NativeSpatialInputGate.Freeze,
        bridgeValid: () -> Boolean, done: (Boolean) -> Unit) {
        val h = gl ?: run { done(false); return }
        if (!gate.drained(key)) { done(false); return }
        val finished = AtomicBoolean()
        val deadline = SystemClock.elapsedRealtimeNanos() + GeometryPresentationGate.STARTUP_NS
        val timeout = Runnable { if (finished.compareAndSet(false,true)) done(false) }
        main.postDelayed(timeout,1500L)
        if (!h.post glPrepare@{
            if (finished.get() || SystemClock.elapsedRealtimeNanos() >= deadline) return@glPrepare
            val s = renderSessions.current()
            val params = p
            val source = cam
            val frames = cameraProjection
            val stamp = latchedCameraStamp.current(frames,source)
            val now = SystemClock.elapsedRealtimeNanos()
            val owner = if (s != null && params != null) observedNatural(s,params,source,frames,stamp,now) else null
            val request = GeometryPresentationGate.Tag(sessionId,generation,cameraEpoch,revision,
                GeometryPresentationGate.Mode.NATURAL)
            var input: TaggedInputOwner? = null
            if (!finished.get() && now < deadline && owner != null && stamp != null && gate.drained(key) &&
                taggedPresentation.prepare(owner,stamp,request,ui?.latched ?: 0L,now,key)) {
                val previous = taggedInputOwner
                if (previous != null) retireTaggedInput(previous,"superseded prepare")
                val candidate = TaggedInputOwner(gate,key,request,owner,GyroHistory.epoch(),bridgeValid)
                taggedDispatchGate = gate
                taggedInputRef.set(candidate)
                if (gate.bindRenderValidity(key, BooleanSupplier { liveTaggedOwner(candidate) })) input = candidate
                else retireTaggedInput(candidate,"render owner binding failed")
            }
            val accepted = input
            main.post {
                val admitted = finished.compareAndSet(false,true)
                if (admitted) main.removeCallbacks(timeout)
                val nowMain = SystemClock.elapsedRealtimeNanos()
                val valid = admitted && nowMain < deadline && accepted != null && stamp != null &&
                    taggedInputOwner === accepted && gate.drained(key) &&
                    taggedOwnerStillCurrent(accepted.owner,stamp,nowMain) &&
                    taggedPresentation.arm(accepted.owner,request,stamp,nowMain)
                if (!valid && accepted != null) retireTaggedInput(accepted,"prepare acknowledgement lost")
                if (admitted) done(valid)
            }
        }) {
            main.removeCallbacks(timeout)
            if (finished.compareAndSet(false,true)) done(false)
        }
    }

    /** The channel provides only identity. All proof values are taken from
     * the bounded native actual-swap broker on its GL owner thread. */
    internal fun settleTaggedNatural(gate: NativeSpatialInputGate, bridge: Long, inputEpoch: Long,
        session: Long, generation: Long, cameraEpoch: Long, revision: Long,
        ordinal: Long, captureNs: Long, poseNs: Long, presentedNs: Long, refreshOnly: Boolean,
        done: (Map<String, Any>?, NativeSpatialInputGate.Permit?) -> Unit) {
        val tag = GeometryPresentationGate.Tag(session,generation,cameraEpoch,revision,GeometryPresentationGate.Mode.NATURAL)
        val h = gl ?: run { done(null,null); return }
        val exact = taggedInputOwner
        if (exact == null || exact.gate !== gate || exact.key.session != bridge ||
            exact.key.epoch != inputEpoch || !exact.tag.same(tag) ||
            (refreshOnly && gate.permitFor(exact.key) == null)) { done(null,null); return }
        val finished = AtomicBoolean()
        val timeout = Runnable {
            if (finished.compareAndSet(false,true)) {
                retireTaggedInput(exact,"thaw or refresh acknowledgement timed out")
                done(null,null)
            }
        }
        main.postDelayed(timeout,500L)
        if (!h.post glSettle@{
            if (finished.get()) return@glSettle
            val now = SystemClock.elapsedRealtimeNanos()
            val s = renderSessions.current()
            val params = p
            val c = cam
            val frames = cameraProjection
            val stamp = latchedCameraStamp.current(frames,c)
            val actual = if (s != null && params != null) observedNatural(s,params,c,frames,stamp,now) else null
            val ack = if (actual != null && stamp != null && ownsTaggedRender(exact,now) && liveTaggedOwner(exact) &&
                (!refreshOnly || gate.permitFor(exact.key) != null))
                taggedPresentation.openOrRefresh(gate,exact.key,actual,tag,ordinal,captureNs,poseNs,presentedNs,now) else null
            main.post {
                val admitted = finished.compareAndSet(false,true)
                if (admitted) main.removeCallbacks(timeout)
                val valid = admitted && ack != null && liveTaggedOwner(exact) &&
                    gate.isCurrentAck(ack,SystemClock.elapsedRealtimeNanos())
                // A newer same-key proof may supersede this response. Reject
                // its old echo without retiring the newer still-live owner.
                if (!valid && ack != null && (!admitted || !liveTaggedOwner(exact) ||
                        !gate.permits(ack.permit,SystemClock.elapsedRealtimeNanos())))
                    retireTaggedInput(exact,"native acknowledgement no longer current")
                if (admitted) {
                    if (valid && ack != null) {
                        val proof = ack.proof
                        done(mapOf(
                            "phase" to if (refreshOnly) "refreshed" else "thawed", "bridgeSession" to exact.key.session,
                            "inputEpoch" to exact.key.epoch, "session" to proof.renderSession,
                            "generation" to proof.generation, "cameraEpoch" to proof.cameraEpoch,
                            "cameraRevision" to proof.revision, "mode" to proof.mode,
                            "latchOrdinal" to proof.ordinal, "captureNs" to proof.captureNs,
                            "uiPoseNs" to proof.uiPoseNs, "presentedNs" to proof.presentedNs,
                            "deadlineNs" to ack.deadlineNs, "webAdmitted" to true,
                            "externalDrained" to true, "externalEnabled" to false,
                        ),ack.permit)
                    } else done(null,null)
                }
            }
        }) {
            main.removeCallbacks(timeout)
            if (finished.compareAndSet(false,true)) done(null,null)
        }
    }

    /** New parameters (the viewer, the scene): applied on the next frame. */
    fun update(params: Params) {
        val before = p
        p = params
        retireTaggedInput(taggedInputOwner,"render parameters changed")
        if (foreground.visible() && state == State.ON && before != null && before.nativeCamera != params.nativeCamera) {
            cameraHook?.invoke(if (params.nativeCamera) ::cameraSurface else null)
        }
    }

    /** Back to Flutter drawing everything itself. */
    fun leave(reason: String, keepWanted: Boolean = false) {
        retireTaggedInput(taggedInputOwner,"renderer left")
        if (!keepWanted) wanted = false
        cancelQueuedStart()
        debugFail = null
        if (debugCam != null) debugCamera(null)
        if (state == State.OFF) return
        lastReason = reason
        // Invalidate queued presentations before switching the Flutter surface.
        renderSessions.endOwner(gl)
        cameraHook?.invoke(null)
        // A recording drawn here goes back to Flutter's path: the encoder's
        // Surface is let go on the GL thread first (one producer at a time).
        rec?.let { r -> gl?.post { releaseRec(r, "the native compositor left: $reason", lost = true) } ?: releaseRecNoGl(r, reason) }
        val fv = flutterView
        val rs = renderSurface
        try {
            if (fv != null) {
                fv.layoutParams = fv.layoutParams.apply { height = ViewGroup.LayoutParams.MATCH_PARENT }
                fv.requestLayout()
            }
            rs?.resume()
            if (screenW > 0 && screenH > 0) renderer.surfaceChanged(screenW, screenH)
        } catch (_: Throwable) {}
        surfaceView?.let { (it.parent as? ViewGroup)?.removeView(it) }
        surfaceView = null
        overlay = null
        flutterView = null
        renderSurface = null
        state = State.OFF
        // The engine has left the offscreen window; free it a moment later.
        // Do not start another GL owner until these shared fields are clear.
        val h = gl
        val t = thread
        retiring = h != null
        h?.postDelayed({
            stopLoop()
            teardownGl()
            t?.quitSafely()
            main.post {
                retiring = false
                queueStart()
            }
        }, 400)
        gl = null
        thread = null
    }

    fun onActivityPause() {
        retireTaggedInput(taggedInputOwner,"activity paused")
        foreground.change(false)
        cancelQueuedStart()
        if (state != State.OFF) leave("activity paused", keepWanted = true)
    }

    fun onActivityResume() {
        if (!foreground.change(true)) return
        // Surface layout must settle on resume. A second pause invalidates
        // this ticket even if the compositor was already OFF.
        resumeNotBefore = SystemClock.uptimeMillis() + 600L
        queueStart()
    }

    fun stats(): Map<String, Any?> = snapshot + mapOf("state" to state.name.lowercase(), "reason" to lastReason, "prio" to priority)

    /** ARCore's thread asks for the passthrough's window at its size. */
    private fun cameraSurface(w: Int, h: Int): Surface? {
        val cur = nextCam ?: cam
        if (cur != null && cur.width == w && cur.height == h) return cur.surface
        val s = HwImageSource.create(w, h) ?: return null
        retireTaggedInput(taggedInputOwner,"camera source changed")
        nextCam = s
        return s.surface
    }

    // ---------------------------------------------------------------- GL thread

    private fun initGl() {
        display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        val v = IntArray(2)
        check(EGL14.eglInitialize(display, v, 0, v, 1)) { "eglInitialize" }
        val attribs = intArrayOf(
            EGL14.EGL_RED_SIZE, 8, EGL14.EGL_GREEN_SIZE, 8, EGL14.EGL_BLUE_SIZE, 8, EGL14.EGL_ALPHA_SIZE, 8,
            EGL14.EGL_RENDERABLE_TYPE, 0x40 /* EGL_OPENGL_ES3_BIT */,
            EGL14.EGL_SURFACE_TYPE, EGL14.EGL_WINDOW_BIT or EGL14.EGL_PBUFFER_BIT,
            EGL14.EGL_NONE,
        )
        val configs = arrayOfNulls<EGLConfig>(1)
        val n = IntArray(1)
        check(EGL14.eglChooseConfig(display, attribs, 0, configs, 0, 1, n, 0) && n[0] > 0) { "eglChooseConfig" }
        config = configs[0]
        // High priority where the driver grants it: the compositor's few
        // draws go ahead of Flutter's and the hand model's GPU work.
        context = EGL14.eglCreateContext(
            display, config, EGL14.EGL_NO_CONTEXT,
            intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 3, EGL_CONTEXT_PRIORITY_LEVEL_IMG, EGL_CONTEXT_PRIORITY_HIGH_IMG, EGL14.EGL_NONE), 0,
        )
        if (context == EGL14.EGL_NO_CONTEXT) {
            context = EGL14.eglCreateContext(display, config, EGL14.EGL_NO_CONTEXT, intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 3, EGL14.EGL_NONE), 0)
        }
        check(context != EGL14.EGL_NO_CONTEXT) { "eglCreateContext" }
        val prio = IntArray(1)
        priority = if (EGL14.eglQueryContext(display, context, EGL_CONTEXT_PRIORITY_LEVEL_IMG, prio, 0)) {
            when (prio[0]) {
                EGL_CONTEXT_PRIORITY_HIGH_IMG -> "high"
                0x3102 -> "medium"
                0x3103 -> "low"
                else -> "0x${Integer.toHexString(prio[0])}"
            }
        } else "default"
        pbuffer = EGL14.eglCreatePbufferSurface(display, config, intArrayOf(EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE), 0)
        check(EGL14.eglMakeCurrent(display, pbuffer, pbuffer, context)) { "eglMakeCurrent" }
        val tex = IntArray(3)
        GLES30.glGenTextures(3, tex, 0)
        uiTex = tex[0]
        camTex = tex[1]
        stripTex = tex[2]
        for (t in intArrayOf(uiTex, camTex)) {
            GLES30.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, t)
            GLES30.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
            GLES30.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
            GLES30.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
            GLES30.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
        }
        // Six-cell read target. V1 ignores the final two pixels.
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, stripTex)
        GLES30.glTexImage2D(GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA8, GeometryStrip.V2_CELLS, 1, 0, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, null)
        val fbo = IntArray(1)
        GLES30.glGenFramebuffers(1, fbo, 0)
        stripFbo = fbo[0]
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, stripFbo)
        GLES30.glFramebufferTexture2D(GLES30.GL_FRAMEBUFFER, GLES30.GL_COLOR_ATTACHMENT0, GLES30.GL_TEXTURE_2D, stripTex, 0)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        eyeProgram = link(VERTEX, EYE_FRAGMENT)
        maskGlsl = try {
            activity.assets.open("shaders/hand_mask.glsl").bufferedReader().use { it.readText() }
        } catch (e: Throwable) {
            null
        }
        maskUpGlsl = try {
            activity.assets.open("shaders/hand_mask_up.glsl").bufferedReader().use { it.readText() }
        } catch (e: Throwable) {
            null
        }
        maskProgram = 0
        passProgram = 0
        maskTex = 0
        maskFbo = 0
        maskW = 0
        maskH = 0
        maskDirty = true
        timerQueries = try {
            (GLES30.glGetString(GLES30.GL_EXTENSIONS) ?: "").contains("GL_EXT_disjoint_timer_query")
        } catch (_: Throwable) {
            false
        }
        queryLive = 0
        queryNext = 0
        if (timerQueries) GLES30.glGenQueries(queries.size, queries, 0)
        stripProgram = link(VERTEX, STRIP_FRAGMENT)
    }

    private fun attachWindow(s: Surface, owner: Handler, lifecycle: Long, request: RenderSurfaceSessions.Request) {
        if (!foreground.permits(lifecycle) || !renderSessions.isRequest(request) || gl !== owner) return
        if (display == EGL14.EGL_NO_DISPLAY) return
        val source = ui ?: return
        detachWindow()
        window = EGL14.eglCreateWindowSurface(display, config, s, intArrayOf(EGL14.EGL_NONE), 0)
        if (window == EGL14.EGL_NO_SURFACE) {
            autoOff("eglCreateWindowSurface failed: 0x${Integer.toHexString(EGL14.eglGetError())}", request)
            return
        }
        if (!EGL14.eglMakeCurrent(display, window, window, context)) {
            autoOff("eglMakeCurrent on new window failed: 0x${Integer.toHexString(EGL14.eglGetError())}", request)
            return
        }
        val w = IntArray(1)
        val h = IntArray(1)
        EGL14.eglQuerySurface(display, window, EGL14.EGL_WIDTH, w, 0)
        EGL14.eglQuerySurface(display, window, EGL14.EGL_HEIGHT, h, 0)
        winW = w[0]
        winH = h[0]
        EGL14.eglSwapInterval(display, 1)
        // A leave may have retired this owner during EGL creation. Don't
        // publish a session or start the loop after it has been retired.
        if (!foreground.permits(lifecycle) || gl !== owner ||
            renderSessions.attach(request, source, window, lifecycle) == null) {
            detachWindow()
            return
        }
        legacyNoticeEpoch = 0L
        lastProjectionNoticeEpoch = 0L
        lastProjectionNoticeAt = 0L
        if (android.os.Build.VERSION.SDK_INT >= 30) {
            try {
                s.setFrameRate(requestedHz, Surface.FRAME_RATE_COMPATIBILITY_DEFAULT)
            } catch (_: Throwable) {}
        }
        // The display's period.
        cadence.reset()
        cadenceReadNs = Long.MIN_VALUE
        lastFrameNs = 0L
        startLoop()
    }

    // The main-thread holder event has already retired the old reservation.
    private fun detachWindow() {
        stopLoop()
        if (window != EGL14.EGL_NO_SURFACE) {
            EGL14.eglMakeCurrent(display, pbuffer, pbuffer, context)
            EGL14.eglDestroySurface(display, window)
            window = EGL14.EGL_NO_SURFACE
        }
    }

    private val frameCallback = object : Choreographer.FrameCallback {
        override fun doFrame(frameTimeNanos: Long) {
            if (!running || !foreground.permits(loopTicket)) {
                stopLoop()
                return
            }
            choreographer?.postFrameCallback(this)
            val request = renderSessions.request() ?: return
            try {
                val target = requestedHz
                if (cadenceTarget != target || cadenceReadNs == Long.MIN_VALUE ||
                    frameTimeNanos - cadenceReadNs >= 1_000_000_000L) {
                    cadenceReadNs = frameTimeNanos
                    cadenceTarget = target
                    val oldPeriod = periodNs
                    periodNs = cadence.update(activity.orionDisplay?.refreshRate ?: 60f, target)
                    if (oldPeriod != periodNs) lastFrameNs = 0L
                }
                if (cadence.shouldDraw(frameTimeNanos)) compose(frameTimeNanos)
            } catch (e: Throwable) {
                autoOff("compose failed: ${e.javaClass.simpleName}: ${e.message}", request)
            }
        }
    }

    private fun startLoop() {
        if (running || !foreground.visible()) return
        val session = renderSessions.current() ?: return
        loopTicket = session.lifecycle
        if (!foreground.permits(loopTicket) || !ownsRenderSession(session)) return
        running = true
        choreographer = Choreographer.getInstance()
        choreographer?.postFrameCallback(frameCallback)
    }

    private fun stopLoop() {
        running = false
        choreographer?.removeFrameCallback(frameCallback)
    }

    private fun teardownGl() {
        val h = gl
        val work = Runnable {
            stopLoop()
            if (display != EGL14.EGL_NO_DISPLAY) {
                EGL14.eglMakeCurrent(display, pbuffer, pbuffer, context)
                ui?.release()
                cam?.release()
                nextCam?.release()
                retiredCam?.release()
                ui = null; cam = null; nextCam = null; retiredCam = null
                EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
                if (window != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(display, window)
                if (pbuffer != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(display, pbuffer)
                if (context != EGL14.EGL_NO_CONTEXT) EGL14.eglDestroyContext(display, context)
                EGL14.eglTerminate(display)
            }
            hands.reset()
            modelMask.reset()
            maskProgram = 0
            passProgram = 0
            // GL context destruction frees the texture.
            environmentTex = 0
            loadedEnvironment = null
            uiSeq = -1L
            uiTagged = false
            uiLegacyVisible = false
            uiGeometryGeneration = 0L
            uiPoseNs = 0L
            uiSourcePose.clear()
            latchedCameraStamp.clear()
            uiPoseWatchdog.reset()
            recProgram = 0
            recLocProg = 0
            recConfig = null
            recQueries.fill(0)
            maskTex = 0
            maskFbo = 0
            maskW = 0
            maskH = 0
            maskDirty = true
            display = EGL14.EGL_NO_DISPLAY
            context = EGL14.EGL_NO_CONTEXT
            window = EGL14.EGL_NO_SURFACE
            pbuffer = EGL14.EGL_NO_SURFACE
        }
        if (h != null && Looper.myLooper() != h.looper) h.post(work) else work.run()
    }

    /**
     * Forces one failure for testing the automatic return to Flutter
     * (`spatial:ncfail stall|strip|egl|throw`): "stall" stops taking Flutter's
     * frames, "strip" reads every pose strip as unreadable, "egl" fails the
     * swap, "throw" throws inside compose. Cleared when the compositor leaves.
     */
    @Volatile var debugFail: String? = null

    private fun autoOff(reason: String, request: RenderSurfaceSessions.Request) {
        if (!running && state != State.ON) return
        if (!renderSessions.isRequest(request)) return
        taggedInputOwner?.takeIf { it.owner.session.request === request }?.let { retireTaggedInput(it,reason) }
        val ticket = foreground.ticket()
        val owner = gl ?: return
        stopLoop()
        main.post {
            if (!foreground.permits(ticket) || state == State.OFF ||
                gl !== owner || !renderSessions.isRequest(request)) return@post
            leave(reason)
            onAutoOff?.invoke(reason)
        }
    }

    // Per frame scratch.
    private val mNow = DoubleArray(9)
    private val mT = DoubleArray(9)
    private val hNow = DoubleArray(9)
    private val hT = DoubleArray(9)
    private val sUi = DoubleArray(9)
    private val sCam = DoubleArray(9)
    private val recCamT = DoubleArray(9)
    private val recUiFromCam = DoubleArray(9)

    /** turnDir with this reads s^T v: with sCam^T it is now -> the camera frame's pose. */
    private fun sCamT(): DoubleArray = recCamT
    private val f9 = FloatArray(9)
    private val ident = doubleArrayOf(1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0)

    // GL thread: actual EGL window, buffer source, handler and lifecycle.
    private fun ownsRenderSession(session: RenderSurfaceSessions.Session): Boolean =
        foreground.permits(session.lifecycle) &&
            renderSessions.matches(session, gl, ui, window, loopTicket)

    private fun compose(frameTimeNanos: Long) {
        val session = renderSessions.current() ?: return
        if (!ownsRenderSession(session)) return
        val params = p ?: return
        if (window == EGL14.EGL_NO_SURFACE) return
        val frameInput = taggedInputOwner
        val t0 = System.nanoTime()
        val realtimeOffset = SystemClock.elapsedRealtimeNanos() - t0
        if (lastFrameNs != 0L && frameTimeNanos - lastFrameNs > periodNs * 3 / 2) misses++
        lastFrameNs = frameTimeNanos
        if (!EGL14.eglMakeCurrent(display, window, window, context)) {
            autoOff("eglMakeCurrent failed: 0x${Integer.toHexString(EGL14.eglGetError())}", session.request)
            return
        }
        // A new passthrough window from ARCore's thread.
        nextCam?.let { n ->
            if (frameInput != null && n !== frameInput.owner.cameraSource) retireTaggedInput(frameInput,"camera surface replaced")
            retiredCam?.release()
            retiredCam = cam
            cam = n
            camNs = 0L
            latchedCameraStamp.clear()
            nextCam = null
        }
        // Latch the newest finished frames.
        val l0 = System.nanoTime()
        val u = ui
        var newUi = false
        val fail = debugFail
        if (fail == "throw") throw IllegalStateException("forced by spatial:ncfail throw")
        if (u != null && fail != "stall" && u.latch(uiTex)) {
            newUi = true
            taggedPresentation.onNewLatch(u.latched)
            uiLatches++
            lastUiAt = SystemClock.elapsedRealtime()
        }
        val c = cam
        var hasCam = false
        var newCam = false
        if (c != null) {
            if (c.latch(camTex)) {
                camLatches++
                camNs = c.timestampNs
                newCam = true
            }
            hasCam = c.latched > 0 && (params.nativeCamera || debugCam != null)
        }
        val owner = cameraProjection
        if (debugCam != null || !hasCam) {
            latchedCameraStamp.clear()
        } else if (newCam) {
            latchedCameraStamp.capture(owner, c, camNs)
        }
        val capturedStamp = if (hasCam && debugCam == null) latchedCameraStamp.current(owner, c) else null
        val capturedProjection = capturedStamp?.basis?.projection
        val arrivalNow = SystemClock.elapsedRealtimeNanos()
        val request = if (debugCam == null) params.requestedProjectionEpoch else 0L
        val handFrame = handProjection?.latestActive { it.owner == null || it.owner.isActive() }
        val cameraEpoch = if (capturedStamp != null && owner?.isCurrent(capturedStamp) == true) capturedStamp.basis.epoch else 0L
        val cameraRevision = if (cameraEpoch > 0L) capturedStamp?.basis?.revision ?: 0L else 0L
        val handEpoch = handFrame?.lens?.takeIf { it.revision == cameraRevision }?.epoch ?: 0L
        val handNs = handFrame?.captureNs ?: 0L
        committedProjectionEpoch = ProjectionFreshness.committed(
            request, params.acceptedProjectionEpoch, params.retiringProjectionEpoch,
            cameraEpoch, camNs, handEpoch, handNs, arrivalNow,
        )
        // A slow/stalled model must not remove fresh same-epoch camera color.
        // Its own occlusion contacts remain gated on a fresh matching sample.
        val maskFrame = if (request == 0L || ProjectionFreshness.matchingHand(request, handEpoch, handNs, arrivalNow)) handFrame else null
        frameProjection = when {
            committedProjectionEpoch > 0L -> capturedProjection
            request > 0L -> null
            else -> capturedProjection?.takeIf { calibration ->
                params.eyes.isNotEmpty() && params.eyes.all { eye ->
                    val eyeTan = (eye.camRect[0] + eye.camRect[2] * 0.5f - eye.axisX) / eye.focal
                    val rect = calibration.rectangle(eye.axisX, eye.axisY, eye.focal, eyeTan)
                    NativeCameraProjection.equivalent(rect, eye.camRect, 2f)
                }
            }
        }
        // Do not display camera with a mismatched hand/view basis while the
        // requested source is changing. Windows and touch layout still render.
        if (request > 0L && committedProjectionEpoch == 0L) hasCam = false
        latchMs.add((System.nanoTime() - l0) / 1e6)
        val displayRotation = activity.orionDisplay?.rotation ?: Surface.ROTATION_90
        // With each new texture, retire the preceding texture's pose even if
        // its replacement strip cannot be decoded. Never reuse a mismatched pose.
        if (newUi) {
            uiPoseNs = 0L
            uiLegacyVisible = false
            uiGeometryGeneration = 0L
        }
        if (newUi && fail == "strip") {
            uiSeq = -1L
            badStrip++
            badStripTotal++
        } else if (newUi) {
            val r0 = System.nanoTime()
            readStrip(params)
            readMs.add((System.nanoTime() - r0) / 1e6)
        }
        if (newUi) uiSourcePose.capture(uiPoseNs, displayRotation, params.rollSign)
        // Rotations: now (the newest sample, or predicted to the display),
        // when Flutter drew, when the camera captured.
        val nowNs = SystemClock.elapsedRealtimeNanos()
        val poseNowMs = SystemClock.elapsedRealtime()
        val currentPose = GyroHistory.currentPose(nowNs, params.predictNs, mNow)
        if (currentPose == null) {
            retireTaggedInput(frameInput,"sensor pose unavailable")
            if (state == State.ON && uiPoseWatchdog.expired(poseNowMs, false)) {
                autoOff("no valid sensor pose for 3 s", session.request)
            }
            return
        }
        val newest = currentPose.timestampNs
        PoseMath.headFromSensor(mNow, displayRotation, params.rollSign, hNow)
        // The photon's age: the sample against the frame's expected time on
        // screen (two periods after this vsync).
        mtpMs.add(((frameTimeNanos + realtimeOffset + 2 * periodNs) - newest) / 1e6)
        // Source rotation belongs to the latched Flutter texture, not to
        // whichever sample happens to be oldest in the moving sensor ring.
        // An unknown source has zero world rays; the head-locked row remains
        // independently sampled by the eye shader.
        val poseValid = uiSourcePose.warp(hNow, displayRotation, params.rollSign, sUi)
        if (poseValid) {
            uiWarpMs.add((newest - uiPoseNs) / 1e6)
            uiWarpDeg.add(PoseMath.angleDeg(sUi))
        }
        if (state == State.ON && uiPoseWatchdog.expired(poseNowMs, poseValid)) {
            autoOff("no valid Flutter source pose for 3 s", session.request)
            return
        }
        val taggedMode = taggedPresentation.tagged()
        var exactCameraPose = false
        if (hasCam && params.environmentMode.showsCamera) {
            var capture = camNs
            if (capture > newest || capture < newest - 500_000_000L) {
                capture = newest - params.camLatencyNs
                camClockFallbacks++
            }
            camCaptureNs = capture
            exactCameraPose = taggedMode && capture == camNs && capturedStamp?.captureNs == capture &&
                GyroHistory.matrixAtCapture(capture, mT) == currentPose.epoch
            if ((!exactCameraPose && !GyroHistory.matrixAt(capture, mT)) ||
                GyroHistory.epoch() != currentPose.epoch) {
                retireTaggedInput(frameInput,"camera pose unavailable")
                return
            }
            PoseMath.headFromSensor(mT, displayRotation, params.rollSign, hT)
            PoseMath.source(hT, hNow, sCam)
            camWarpMs.add((newest - capture) / 1e6)
            camWarpDeg.add(PoseMath.angleDeg(sCam))
        }
        // The hands never take the compositor down: a failure turns the mask
        // off for this start (the eye program draws as before) and says why.
        // Keep latching the real camera for tracking/calibration in VR, but
        // never sample its colors (including the hands' real pixels).
        val cameraVisible = params.environmentMode.showsCamera && hasCam
        val taggedInput = frameInput
        val taggedOwner = if (taggedMode && ownsTaggedRender(taggedInput,nowNs))
            observedNatural(session,params,c,owner,capturedStamp,nowNs) else null
        val taggedDraw = if (taggedMode && taggedOwner != null && capturedStamp != null && u != null)
            taggedPresentation.authorize(taggedOwner,capturedStamp,uiGeometryGeneration,u.latched,uiPoseNs,
                poseValid && exactCameraPose,cameraVisible,uiTagged && uiSeq in 0L..0x7fffffL,nowNs)
            else null
        if (taggedMode && taggedOwner == null) retireTaggedInput(taggedInput,"tagged render owner invalid")
        if (taggedMode && taggedDraw == null) {
            // An ineligible actual upcoming swap retires the previous proof.
            // While still FROZEN, keep waiting for the first matching V2.
            taggedPresentation.invalidateProofs()
            if (taggedInput != null && taggedInput.gate.permitFor(taggedInput.key) != null)
                retireTaggedInput(taggedInput,"ineligible tagged frame")
        }
        val uiVisible = if (taggedMode) taggedDraw != null else
            u != null && u.latched > 0 && uiLegacyVisible && !uiTagged && uiGeometryGeneration == 0L && params.environmentMode.allowsUi(uiSeq)
        selectEnvironment(params.environmentMode)
        var handsOn = false
        var overlayNow = false
        try {
            if (cameraVisible) {
                // The overlay and world hints come from the same immutable Dart
                // message. Expire both together before updating occlusion.
                val freshOverlay = overlay?.takeIf {
                    !taggedMode &&
                    GyroHistory.overlayPose(it.poseNs, nowNs, mT) == currentPose.epoch
                }
                if (freshOverlay != null) {
                    PoseMath.headFromSensor(mT, displayRotation, params.rollSign, hT)
                    PoseMath.source(hT, hNow, sOv)
                }
                handsOn = prepareHands(params, hasCam, newCam, displayRotation, nowNs, cameraRevision, maskFrame, freshOverlay?.worldHints ?: emptyWorldHints)
                // In camera mode the native mask also draws the pointer.
                overlayNow = !taggedMode && maskProgram > 0 && hands.tun.enabled && prepareOverlay(params, freshOverlay)
                if (taggedMode) overlayOn = false
            } else {
                // In VR Dart draws its pointer/skeleton normally; it omits
                // only the camera-based hand occluder.
                overlayOn = false
                maskState = if (params.environmentMode.showsCamera) "no camera" else "virtual environment"
                maskDirty = true
            }
        } catch (e: Throwable) {
            maskProgram = -1
            maskState = "failed: ${e.javaClass.simpleName}: ${e.message?.take(100)}"
            handsOn = false
            overlayNow = false
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
            GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, 0)
        }
        val mask = handsOn || overlayNow
        // GPU time: every frame with the mask, one in 30 without (the base).
        // With a hand it covers the mask pass too, on the frames that run it.
        val q = if (mask || ++baseTimerTick % 30 == 0) beginGpuTimer() else -1
        if (handsOn && (maskDirty || maskTex == 0)) {
            try {
                renderMask(params)
            } catch (e: Throwable) {
                maskProgram = -1
                maskState = "failed: ${e.javaClass.simpleName}: ${e.message?.take(100)}"
                handsOn = false
                GLES30.glDisable(GLES30.GL_SCISSOR_TEST)
                GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
            }
        }
        if (!ownsRenderSession(session) || GyroHistory.epoch() != currentPose.epoch) {
            endGpuTimer(q, mask)
            retireTaggedInput(taggedInput,"render or sensor owner changed")
            return
        }
        drawEyes(params, cameraVisible, uiVisible, mask && maskProgram > 0, handsOn)
        endGpuTimer(q, mask)
        // Main can retire a session while the GPU commands are being built.
        if (!ownsRenderSession(session) || GyroHistory.epoch() != currentPose.epoch ||
            (frameProjection != null && (cameraProjection !== owner || owner?.isCurrent(capturedStamp) != true))) {
            retireTaggedInput(taggedInput,"render or camera owner changed")
            return
        }
        // A tagged ticket must describe exactly the draw that just ran.
        // The current native input drain and session are checked before swap.
        if (taggedDraw != null) {
            val exactNow = SystemClock.elapsedRealtimeNanos()
            val actual = observedNatural(session,params,c,owner,capturedStamp,exactNow)
            if (!ownsTaggedRender(taggedInput,exactNow) ||
                actual == null || capturedStamp == null ||
                !taggedPresentation.canSwap(taggedDraw,actual,capturedStamp,exactNow) ||
                GLES30.glGetError() != GLES30.GL_NO_ERROR) {
                retireTaggedInput(taggedInput,"tagged draw failed pre-swap checks")
                return
            }
        }
        // A synchronous event admitted before retirement may finish on the
        // main thread; do not replace the last displayed tagged scene with an
        // ineligible one until that exact native call has returned.
        if (taggedMode && taggedDraw == null && taggedDispatchGate?.dispatchIdle() == false) return
        val s0 = System.nanoTime()
        if (fail == "egl" || !EGL14.eglSwapBuffers(display, window)) {
            if (taggedMode) retireTaggedInput(taggedInput,"tagged EGL swap failed")
            autoOff("eglSwapBuffers failed: 0x${Integer.toHexString(EGL14.eglGetError())}", session.request)
            return
        }
        val t1 = System.nanoTime()
        swapMs.add((t1 - s0) / 1e6)
        composeMs.add((s0 - t0) / 1e6)
        swaps++
        if (!ownsRenderSession(session) || GyroHistory.epoch() != currentPose.epoch) {
            retireTaggedInput(taggedInput,"render owner changed after swap")
            return
        }
        if (taggedDraw != null && capturedStamp != null) {
            val presentedNs = SystemClock.elapsedRealtimeNanos()
            val actual = observedNatural(session,params,c,owner,capturedStamp,presentedNs)
            if (actual != null && taggedInput != null && ownsTaggedRender(taggedInput,presentedNs) &&
                taggedPresentation.canSwap(taggedDraw,actual,capturedStamp,presentedNs)) {
                val receipt = taggedPresentation.complete(taggedDraw,actual,capturedStamp,true,presentedNs)
                if (receipt == null && !taggedDraw.repeat) retireTaggedInput(taggedInput,"tagged receipt lost after EGL")
                if (receipt != null) main.post {
                    val now = SystemClock.elapsedRealtimeNanos()
                    if (ownsTaggedRender(taggedInput,now) &&
                        GyroHistory.epoch() == currentPose.epoch && taggedOwnerStillCurrent(actual,capturedStamp,now) &&
                        taggedPresentation.receiptCurrent(receipt,actual,now)) {
                        val tag = receipt.draw.tag
                        onTaggedNaturalPresented?.invoke(mapOf(
                            "bridgeSession" to taggedInput.key.session, "inputEpoch" to taggedInput.key.epoch,
                            "session" to tag.session, "generation" to tag.generation,
                            "cameraEpoch" to tag.epoch, "cameraRevision" to tag.revision, "mode" to "natural",
                            "latchOrdinal" to receipt.draw.ordinal, "captureNs" to receipt.draw.stamp.captureNs,
                            "uiPoseNs" to receipt.draw.poseNs, "presentedNs" to receipt.presentedNs,
                            "swapSucceeded" to true, "poseValid" to true, "cameraVisible" to true, "worldUiVisible" to true,
                        ))
                    }
                }
            } else retireTaggedInput(taggedInput,"tagged presentation owner changed")
        }
        val retiring = params.retiringProjectionEpoch
        if (retiring > 0 && request == 0L && params.requestedProjectionEpoch == 0L &&
                retiring != legacyNoticeEpoch) {
            legacyNoticeEpoch = retiring
            main.post {
                val current = p
                if (state == State.ON && renderSessions.isCurrent(session) &&
                        foreground.permits(session.lifecycle) && current?.requestedProjectionEpoch == 0L &&
                        current.retiringProjectionEpoch == retiring) {
                    onLegacyViewportPresented?.invoke(retiring)
                }
            }
        }
        // A successful swap plus exact matching camera latch, not an onFrame
        // or a pending texture. Do not turn this acknowledgement into UI work
        // at display rate. Recheck after the main-thread hop.
        val projection = frameProjection
        if (newCam && projection != null && capturedStamp != null && owner != null &&
                projection === capturedStamp.basis.projection && committedProjectionEpoch == capturedStamp.basis.epoch) {
            val stampedEpoch = capturedStamp.basis.epoch
            if (owner.isCurrent(capturedStamp) && (stampedEpoch != lastProjectionNoticeEpoch
                    || t1 - lastProjectionNoticeAt >= 100_000_000L)) {
                lastProjectionNoticeAt = t1
                lastProjectionNoticeEpoch = stampedEpoch
                main.post {
                    if (state == State.ON && renderSessions.isCurrent(session) &&
                            foreground.permits(session.lifecycle) && cameraProjection === owner &&
                            p?.requestedProjectionEpoch == stampedEpoch && committedProjectionEpoch == stampedEpoch &&
                            owner.isCurrent(capturedStamp)) {
                        onProjectionPresented?.invoke(capturedStamp)
                    }
                }
            }
        }
        // The recording's view, after the display has its frame, so the
        // encoder never delays the wearer's picture.
        rec?.let { r -> recordFrame(r, params, frameTimeNanos, cameraVisible, uiVisible, handsOn && maskProgram > 0, overlayNow) }
        // Watchdog.
        val nowMs = SystemClock.elapsedRealtime()
        // Flutter's frames paused (a web page loading on a hot phone held it
        // for more than 3 s, session of 2026-11-19 03:57): the compositor
        // goes on with the last frame it has, the camera and the head live.
        // Leaving here handed a running recording to Flutter's path at 1 fps
        // (15 frames in the last 17 s of that file). While a recording runs
        // it never leaves for a pause; without one, only after 10 s.
        val uiGap = nowMs - lastUiAt
        if (uiGap > 3000 && nowMs - startedAt > 3000) {
            if (rec == null && uiGap > 10000) {
                autoOff("no Flutter frame on the offscreen surface for 10 s", session.request)
                return
            }
            if (nowMs - stallLoggedAt > 5000) {
                stallLoggedAt = nowMs
            }
        }
        if (badStrip > 90) {
            autoOff("the pose strip of Flutter's frames is unreadable (90 frames in a row)", session.request)
            return
        }
        if (statAt == 0L) statAt = nowMs
        if (nowMs - statAt >= 1000) publish(nowMs)
    }

    private fun publish(nowMs: Long) {
        val secs = (nowMs - statAt) / 1000.0
        val u = ui
        val c = cam
        snapshot = mapOf(
            "fps" to Math.round(swaps / secs * 10) / 10.0,
            "target_hz" to 1e9 / periodNs,
            "miss" to misses,
            "ui_fps" to Math.round(uiLatches / secs * 10) / 10.0,
            "cam_fps" to Math.round(camLatches / secs * 10) / 10.0,
            "ms" to composeMs.median(), "ms90" to composeMs.p90(),
            "latch_ms" to latchMs.median(), "read_ms" to readMs.median(), "read90_ms" to readMs.p90(),
            "swap_ms" to swapMs.median(), "swap90_ms" to swapMs.p90(),
            "ui_warp_ms" to uiWarpMs.median(), "ui_warp_deg" to uiWarpDeg.median(),
            "cam_warp_ms" to camWarpMs.median(), "cam_warp_deg" to camWarpDeg.median(),
            "mtp_ms" to mtpMs.median(),
            "ui_waited" to u?.waited, "ui_replaced" to u?.replaced,
            "cam_waited" to c?.waited, "cam_replaced" to c?.replaced,
            "bad_strip" to badStripTotal, "cam_clock_fallbacks" to camClockFallbacks,
            "win" to "${winW}x$winH",
            "hand_mask" to maskState,
            "hand_n" to handN.median(),
            "hand_cov" to handCov.median(),
            "hand_conf" to handConf.median(),
            "hand_age_ms" to handAge.median(),
            "hand_lead_ms" to handLead.median(),
            "hand_q" to quality,
            // The mask pass: pixels shaded per second, passes per second, and
            // its resolution divisor; the colour
            // model's CPU time per update (sample draw or read-back).
            "hand_mask_px" to Math.round(maskPxSum / secs),
            "hand_mask_hz" to Math.round(maskPasses / secs * 10) / 10.0,
            "hand_mask_scale" to hands.tun.scale,
            "colour_ms" to colourMs.median(),
            "gpu_ms" to gpuAll.median(),
            "gpu_hands_ms" to gpuHands.median(),
            "gpu_base_ms" to gpuBase.median(),
            "hand_mask_ms" to run {
                val a = gpuHands.median()
                val b = gpuBase.median() ?: baseGpuMs
                if (a == null || b == null) null else Math.round(maxOf(0.0, a - b) * 100) / 100.0
            },
        ) + recStats(secs)
        gpuBase.median()?.let { baseGpuMs = it }
        swaps = 0; misses = 0; uiLatches = 0; camLatches = 0
        maskPxSum = 0L; maskPasses = 0
        for (s in listOf(composeMs, latchMs, readMs, swapMs, uiWarpMs, uiWarpDeg, camWarpMs, camWarpDeg, mtpMs, handN, handCov, handConf, handAge, handLead, gpuAll, gpuHands, gpuBase, colourMs)) s.clear()
        statAt = nowMs
    }

    /**
     * Reads the four legacy or six tagged cells of 4 x 4 logical px from
     * the bottom left of the actual latched Flutter texture. V2 is decoded
     * but not visible until the presentation transaction is integrated.
     */
    private fun readStrip(params: Params) {
        // Do not carry a previous frame's camera-free marker across a
        // failed read of the new texture.
        uiSeq = -1L
        val u = ui ?: return
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, stripFbo)
        GLES30.glViewport(0, 0, GeometryStrip.V2_CELLS, 1)
        GLES30.glUseProgram(stripProgram)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, uiTex)
        GLES30.glUniform1i(GLES30.glGetUniformLocation(stripProgram, "uUi"), 0)
        val cells = FloatArray(GeometryStrip.V2_CELLS * 2)
        for (i in 0 until GeometryStrip.V2_CELLS) {
            val xPx = (STRIP_CELL * i + STRIP_CELL / 2) * params.dpr
            val yPx = (2 * params.eyeH - STRIP_CELL / 2) * params.dpr
            cells[i * 2] = xPx / u.width
            val v = yPx / u.height
            cells[i * 2 + 1] = if (params.flipUi) 1 - v else v
        }
        GLES30.glUniform2fv(GLES30.glGetUniformLocation(stripProgram, "uCell"), GeometryStrip.V2_CELLS, cells, 0)
        drawQuad(stripProgram, 0f, 0f, GeometryStrip.V2_CELLS.toFloat(), 1f)
        // A failed read must not decode bytes left by the preceding latch.
        stripPixels.clear()
        for (i in 0 until GeometryStrip.V2_CELLS * 4) stripPixels.put(i, 0.toByte())
        GLES30.glReadPixels(0, 0, GeometryStrip.V2_CELLS, 1, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, stripPixels)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        fun cell(i: Int): Int {
            val r = stripPixels.get(i * 4).toInt() and 0xff
            val g = stripPixels.get(i * 4 + 1).toInt() and 0xff
            val b = stripPixels.get(i * 4 + 2).toInt() and 0xff
            return (r shl 16) or (g shl 8) or b
        }
        val rgb = IntArray(GeometryStrip.V2_CELLS) { cell(it) }
        val decoded = GeometryStrip.decode(rgb, true)
        if (decoded == null) {
            // Keep a previous V2 blocked if the next strip is corrupt.
            uiTagged = uiTagged || GeometryStrip.isTagged(rgb)
            badStrip++
            badStripTotal++
            return
        }
        badStrip = 0
        uiTagged = decoded.generation > 0L
        uiLegacyVisible = GeometryStrip.allowsLegacyUi(decoded)
        uiSeq = decoded.sequence.toLong()
        uiGeometryGeneration = decoded.generation
        uiPoseNs = decoded.poseUs * 1000
    }

    private val quad: FloatBuffer = ByteBuffer.allocateDirect(4 * 4 * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()

    /** A quad over the viewport: NDC corners with the eye px [x0, y0] to [x1, y1] (top left to bottom right). */
    private fun drawQuad(program: Int, x0: Float, y0: Float, x1: Float, y1: Float) {
        quad.clear()
        quad.put(floatArrayOf(-1f, 1f, x0, y0, 1f, 1f, x1, y0, -1f, -1f, x0, y1, 1f, -1f, x1, y1))
        quad.position(0)
        val aPos = GLES30.glGetAttribLocation(program, "aPos")
        // -1 when the program does not read it (the strip's shader samples
        // fixed cells, so the compiler drops aP): enabling -1 is a GL error.
        val aP = GLES30.glGetAttribLocation(program, "aP")
        GLES30.glEnableVertexAttribArray(aPos)
        GLES30.glVertexAttribPointer(aPos, 2, GLES30.GL_FLOAT, false, 16, quad)
        quad.position(2)
        if (aP >= 0) {
            GLES30.glEnableVertexAttribArray(aP)
            GLES30.glVertexAttribPointer(aP, 2, GLES30.GL_FLOAT, false, 16, quad)
        }
        GLES30.glDrawArrays(GLES30.GL_TRIANGLE_STRIP, 0, 4)
        GLES30.glDisableVertexAttribArray(aPos)
        if (aP >= 0) GLES30.glDisableVertexAttribArray(aP)
    }

    private fun mat3(s: DoubleArray): FloatArray {
        // Row major in, column major out.
        for (r in 0 until 3) for (c in 0 until 3) f9[c * 3 + r] = s[r * 3 + c].toFloat()
        return f9
    }

    private fun projectionRect(eye: Eye): FloatArray {
        val eyeTan = (eye.camRect[0] + eye.camRect[2] * 0.5f - eye.axisX) / eye.focal
        return frameProjection?.rectangle(eye.axisX, eye.axisY, eye.focal, eyeTan) ?: eye.camRect
    }

    private fun selectEnvironment(mode: EnvironmentMode) {
        if (loadedEnvironment == mode) return
        loadedEnvironment = mode
        if (environmentTex != 0) {
            GLES30.glDeleteTextures(1, intArrayOf(environmentTex), 0)
            environmentTex = 0
        }
        val asset = mode.asset ?: return
        val tex = IntArray(1)
        try {
            val max = IntArray(1)
            GLES30.glGetIntegerv(GLES30.GL_MAX_TEXTURE_SIZE, max, 0)
            val limit = minOf(4096, max[0])
            check(limit > 0) { "no panorama texture capacity" }
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            activity.assets.open(asset).use { BitmapFactory.decodeStream(it, null, bounds) }
            check(bounds.outWidth > 0 && bounds.outWidth == 2 * bounds.outHeight) { "expected 2:1 panorama" }
            var sample = 1
            while (bounds.outWidth / sample > limit) sample *= 2
            val opts = BitmapFactory.Options().apply { inSampleSize = sample }
            val bitmap = activity.assets.open(asset).use { BitmapFactory.decodeStream(it, null, opts) }
                ?: error("panorama decode failed")
            try {
                check(bitmap.width <= limit && bitmap.height <= limit) { "panorama too large" }
                GLES30.glActiveTexture(GLES30.GL_TEXTURE3)
                GLES30.glGenTextures(1, tex, 0)
                check(tex[0] != 0) { "panorama texture allocation failed" }
                GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, tex[0])
                GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
                GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
                GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_REPEAT)
                GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
                GLUtils.texImage2D(GLES30.GL_TEXTURE_2D, 0, bitmap, 0)
                check(GLES30.glGetError() == GLES30.GL_NO_ERROR) { "panorama upload failed" }
                environmentTex = tex[0]
            } finally {
                bitmap.recycle()
            }
        } catch (e: Throwable) {
            // Fail closed to the neutral virtual backdrop, not to passthrough.
            if (tex[0] != 0) GLES30.glDeleteTextures(1, tex, 0)
            android.util.Log.w("OrionCompositor", "Could not load panorama $asset", e)
        }
    }

    private fun bindEnvironment(prog: Int, mode: EnvironmentMode) {
        fun loc(n: String) = GLES30.glGetUniformLocation(prog, n)
        val ready = environmentTex != 0 && loadedEnvironment == mode
        GLES30.glActiveTexture(GLES30.GL_TEXTURE3)
        // An existing complete 2D texture is bound even in camera mode, so
        // no sampler alias or incomplete texture is introduced.
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, if (ready) environmentTex else stripTex)
        GLES30.glUniform1i(loc("uEnvironment"), 3)
        GLES30.glUniform1i(loc("uEnvironmentState"), if (mode.showsCamera) 0 else if (ready) 2 else 1)
        GLES30.glUniformMatrix3fv(loc("uWorldFromHead"), 1, false, mat3(hNow), 0)
    }

    private fun drawEyes(params: Params, hasCam: Boolean, hasUi: Boolean, handsOn: Boolean = false, handsDrawn: Boolean = false) {
        val prog = if (handsOn) maskProgram else eyeProgram
        GLES30.glUseProgram(prog)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, camTex)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE1)
        GLES30.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, uiTex)
        fun loc(n: String) = GLES30.glGetUniformLocation(prog, n)
        GLES30.glUniform1i(loc("uCam"), 0)
        GLES30.glUniform1i(loc("uUi"), 1)
        GLES30.glUniform2f(loc("uEye"), params.eyeW, params.eyeH)
        GLES30.glUniform2f(loc("uUiSize"), params.eyeW * params.eyes.size, uiHeight(params))
        GLES30.glUniform1i(loc("uHasCam"), if (hasCam && params.environmentMode.showsCamera) 1 else 0)
        GLES30.glUniform1i(loc("uHasUi"), if (hasUi) 1 else 0)
        GLES30.glUniform1i(loc("uFlipCam"), if (params.flipCam) 1 else 0)
        GLES30.glUniform1i(loc("uFlipUi"), if (params.flipUi) 1 else 0)
        GLES30.glUniformMatrix3fv(loc("uSCam"), 1, false, mat3(sCam), 0)
        GLES30.glUniformMatrix3fv(loc("uSUi"), 1, false, mat3(sUi), 0)
        bindEnvironment(prog, params.environmentMode)
        if (handsOn) setEyeMaskUniforms(prog, params, handsDrawn)
        val matchedProjection = frameProjection
        val eyePx = winW / params.eyes.size
        for ((i, e) in params.eyes.withIndex()) {
            if (handsOn) setOverlayUniforms(prog, i)
            GLES30.glViewport(i * eyePx, 0, eyePx, winH)
            GLES30.glUniform1f(loc("uEyeX0"), params.eyeW * i)
            GLES30.glUniform2f(loc("uAxis"), e.axisX, e.axisY)
            GLES30.glUniform1f(loc("uF"), e.focal)
            GLES30.glUniform4f(loc("uCamRect"), e.camRect[0], e.camRect[1], e.camRect[2], e.camRect[3])
            val eyeTan = (e.camRect[0] + e.camRect[2] * 0.5f - e.axisX) / e.focal
            val useCalibrated = matchedProjection != null && eyeTan.isFinite() && e.focal > 0f
            GLES30.glUniform1i(loc("uHasCamCal"), if (useCalibrated) 1 else 0)
            if (matchedProjection != null && useCalibrated) {
                GLES30.glUniform4f(loc("uCamCal"), matchedProjection.xSlope, matchedProjection.ySlope,
                    matchedProjection.xCenter, matchedProjection.yCenter)
                GLES30.glUniform1f(loc("uCamEyeTan"), eyeTan)
            }
            val lens = e.lens
            GLES30.glUniform1i(loc("uLens"), if (lens != null) 1 else 0)
            if (lens != null) {
                GLES30.glUniform2f(loc("uLensAxis"), lens[0], lens[1])
                GLES30.glUniform1f(loc("uLensPx"), lens[2])
                GLES30.glUniform1f(loc("uScale"), lens[3])
                GLES30.glUniform1f(loc("uK1"), lens[4])
                GLES30.glUniform1f(loc("uK2"), lens[5])
                GLES30.glUniform4f(loc("uBand"), lens[6], lens[7], lens[8], lens[9])
            }
            // The pose strip sits in the left eye's head-locked layer, bottom left.
            if (i == 0) {
                GLES30.glUniform4f(loc("uStrip"), 0f, params.eyeH - STRIP_CELL - 1, STRIP_CELL * uiStripCells + 1, params.eyeH)
            } else {
                GLES30.glUniform4f(loc("uStrip"), -10f, -10f, -10f, -10f)
            }
            drawQuad(prog, 0f, 0f, params.eyeW, params.eyeH)
        }
    }

    // ---------------------------------------------------------------- the debug camera

    /**
     * A still picture as the camera (`spatial:ncfakecam <file>`), for a
     * device without ARCore's camera (the emulator): the picture drawn into
     * the camera slot 30 times a second, and the hands in the same name's.
     * json (`{"hands": [[u0, v0, ... u20, v20], ...]}`, the passthrough's
     * normalised frame) posted to the hand feed with each frame. Never used
     * by the app itself.
     */
    @Volatile private var debugCam: HwImageSource? = null
    private var debugThread: HandlerThread? = null
    val debugCameraOn: Boolean get() = debugCam != null

    fun debugCamera(path: String?): String {
        retireTaggedInput(taggedInputOwner,"debug camera changed")
        debugThread?.quitSafely()
        debugThread = null
        val old = debugCam
        debugCam = null
        if (old != null) gl?.post { if (cam === old) cam = null; old.release() }
        if (path == null) return "debug camera off"
        if (!foreground.visible()) return "activity paused"
        val bmp = android.graphics.BitmapFactory.decodeFile(path) ?: return "no picture at $path"
        val hands = ArrayList<FloatArray>()
        try {
            val f = java.io.File(path.substringBeforeLast('.') + ".json")
            if (f.exists()) {
                val a = org.json.JSONObject(f.readText()).getJSONArray("hands")
                for (i in 0 until a.length()) {
                    val h = a.getJSONArray(i)
                    hands.add(FloatArray(h.length()) { h.getDouble(it).toFloat() })
                }
            }
        } catch (_: Throwable) {}
        val src = HwImageSource.create(bmp.width, bmp.height) ?: return "no image reader"
        val surface = src.surface ?: return "no surface"
        debugCam = src
        nextCam = src
        val t = HandlerThread("orion-debug-cam").apply { start() }
        debugThread = t
        val h = Handler(t.looper)
        val tick = object : Runnable {
            override fun run() {
                if (debugCam !== src || state != State.ON || !surface.isValid) return
                try {
                    val c = surface.lockHardwareCanvas()
                    c.drawBitmap(bmp, 0f, 0f, null)
                    surface.unlockCanvasAndPost(c)
                    if (hands.isNotEmpty()) HandFeed.post(SystemClock.elapsedRealtimeNanos(), hands)
                } catch (_: Throwable) {}
                h.postDelayed(this, 33)
            }
        }
        h.post(tick)
        return "debug camera ${bmp.width}x${bmp.height} with ${hands.size} hands"
    }

    // ---------------------------------------------------------------- the hands in front

    private var camCaptureNs = 0L
    private var baseTimerTick = 0
    private var framesSinceSample = 0
    private var quality = 0
    private var timerQueries = false
    private val queries = IntArray(4)
    private val queryHands = BooleanArray(4)
    private var queryNext = 0
    private var queryLive = 0
    private val sOv = DoubleArray(9)
    private val curEye = FloatArray(16)
    private val ringEye = FloatArray(16)
    private var overlayOn = false
    private val pinchUv = FloatArray(2)
    private val nativePinch = FloatArray(2)

    /**
     * The mask program: the eye shader with the hand mask and the pointer
     * drawn in front of the hands. No source or a build failure: not tried
     * again this start, and the eye program draws as before.
     */
    private fun buildMask() {
        val src = maskGlsl
        val up = maskUpGlsl
        if (src == null || up == null) {
            maskProgram = -1
            maskState = "no shader"
            return
        }
        maskProgram = try {
            passProgram = link(VERTEX, PASS_HEAD + src + PASS_MAIN)
            link(VERTEX, EYE_MASK_HEAD + up + EYE_OVERLAY + EYE_MASK_MAIN).also { maskState = "on" }
        } catch (e: Throwable) {
            maskState = "failed: ${e.message?.take(120)}"
            passProgram = 0
            -1
        }
    }

    /**
     * The mask pass: the hands' alpha (one channel
     * each, before fade and world factor) and the camera's luminance, in the
     * camera picture's uv at 1/[HandOcclusion.Tun.scale] of its resolution,
     * shaded only inside the hands' box (scissor). Runs when a new camera
     * frame is latched or a new hand frame came in; every display frame in
     * between reuses it, and both eyes read the same texture.
     */
    private fun renderMask(params: Params) {
        val c = cam ?: return
        val t = hands.tun
        val scale = t.scale.coerceIn(1, 8)
        val w = maxOf(16, (if (c.width > 0) c.width else 1920) / scale)
        val h = maxOf(16, (if (c.height > 0) c.height else 1080) / scale)
        if (maskTex == 0 || w != maskW || h != maskH) {
            if (maskTex == 0) {
                val ids = IntArray(1)
                GLES30.glGenTextures(1, ids, 0)
                maskTex = ids[0]
                GLES30.glGenFramebuffers(1, ids, 0)
                maskFbo = ids[0]
            }
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, maskTex)
            GLES30.glTexImage2D(GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA8, w, h, 0, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, null)
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, maskFbo)
            GLES30.glFramebufferTexture2D(GLES30.GL_FRAMEBUFFER, GLES30.GL_COLOR_ATTACHMENT0, GLES30.GL_TEXTURE_2D, maskTex, 0)
            maskW = w
            maskH = h
        }
        val e0 = params.eyes[0]
        val aspect = e0.camRect[2] / e0.camRect[3]
        HandOcclusion.unionBoxUv(hands.uBox, hands.active, aspect, maskBoxUv)
        val r = HandOcclusion.scissorPx(maskBoxUv, w, h)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, maskFbo)
        GLES30.glViewport(0, 0, w, h)
        GLES30.glDisable(GLES30.GL_SCISSOR_TEST)
        GLES30.glClearColor(0f, 0f, 0f, 0f)
        GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT)
        if (r[2] > 0 && r[3] > 0) {
            GLES30.glEnable(GLES30.GL_SCISSOR_TEST)
            GLES30.glScissor(r[0], r[1], r[2], r[3])
            // "New hand outline": the model's program when on, else the capsules' own.
            val prog = modelMask.choose(passProgram, maskGlsl)
            GLES30.glUseProgram(prog)
            GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
            GLES30.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, camTex)
            GLES30.glUniform1i(GLES30.glGetUniformLocation(prog, "uCam"), 0)
            GLES30.glUniform1i(GLES30.glGetUniformLocation(prog, "uFlipCam"), if (params.flipCam) 1 else 0)
            GLES30.glUniform2f(GLES30.glGetUniformLocation(prog, "uPassSize"), w.toFloat(), h.toFloat())
            setMaskUniforms(prog, params)
            if (prog != passProgram) modelMask.bind(prog, aspect, hands.uP, hands.active)
            drawQuad(prog, 0f, 0f, 1f, 1f)
            GLES30.glDisable(GLES30.GL_SCISSOR_TEST)
            maskPxSum += r[2].toLong() * r[3]
        }
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        maskPasses++
        maskDirty = false
    }

    /** Moves the hands to the shown camera frame and fills the mask's uniforms; true when a hand is drawn. */
    private val emptyWorldHints = FloatArray(0)
    private fun prepareHands(params: Params, hasCam: Boolean, newCam: Boolean, displayRotation: Int, nowNs: Long,
        cameraRevision: Long, frameSnapshot: HandFeed.Frame?, worldHints: FloatArray): Boolean {
        val t = hands.tun
        if (!t.enabled) {
            maskState = "off"
            overlayOn = false
            return false
        }
        if (!hasCam || params.eyes.isEmpty()) {
            if (maskProgram >= 0) maskState = "no camera"
            overlayOn = false
            return false
        }
        if (maskProgram == 0) buildMask()
        if (maskProgram < 0) {
            overlayOn = false
            return false
        }
        val e = params.eyes[0]
        val calibrated = projectionRect(e)
        val map = HandOcclusion.Map(e.axisX, e.axisY, e.focal, calibrated[0], calibrated[1],
            calibrated[2], calibrated[3], e.camRect[2] / e.camRect[3])
        framesSinceSample++
        val c0 = System.nanoTime()
        // The read-back is taken only once its fence has passed (never waited on).
        if (framesSinceSample >= 2 && hands.collectSamples()) colourMs.add((System.nanoTime() - c0) / 1e6)
        hands.prepare(camCaptureNs, map, displayRotation, params.rollSign, nowNs, committedProjectionEpoch, if (committedProjectionEpoch > 0L) cameraRevision else 0L, frameSnapshot, worldHints)
        maskState = "on"
        // The mask is redrawn only when its inputs changed: a new camera frame
        // (the hands are carried to it), a new hand frame or other hands, or
        // new tunables. Fade and world factor are the eye's uniforms.
        if (newCam || hands.version != maskVersion || hands.tun !== maskTun) {
            maskDirty = true
            maskVersion = hands.version
            maskTun = hands.tun
        }
        if (hands.active == 0) {
            overlayOn = false
            return false
        }
        // The colour model at the hand rate: a sample draw only for a new hand
        // frame (and on a new camera frame, so the colour is the one shown).
        if (newCam && framesSinceSample >= 2) {
            val s0 = System.nanoTime()
            if (hands.drawSamples(camTex, params.flipCam, e.camRect[2] / e.camRect[3]) { prog -> drawQuad(prog, 0f, 0f, 1f, 1f) }) {
                colourMs.add((System.nanoTime() - s0) / 1e6)
                framesSinceSample = 0
            }
        }
        handN.add(hands.active.toDouble())
        handCov.add(hands.coverage.toDouble())
        handConf.add(hands.confidence.toDouble())
        handAge.add(hands.ageMs.toDouble())
        handLead.add(hands.leadMs.toDouble())
        return true
    }

    /** The pointer and pinch ring for each eye, in eye px at the newest rotation; true when there is any. */
    private fun prepareOverlay(params: Params, ov: Overlay?): Boolean {
        curEye.fill(0f)
        ringEye.fill(0f)
        ringUv.fill(-1f)
        overlayOn = false
        ovBox.fill(0f)
        if (ov == null || params.eyes.isEmpty()) return false
        // How far a cursor's drawing reaches from its centre: the press flash
        // ring at its widest (30 units and its width) and the shade.
        val unit = (params.eyes[0].focal * Math.tan(Math.toRadians(0.12))).toFloat()
        val curReach = 31f * unit + 6f
        // Hit cursors: drawn by Dart at its frame's pose, turned to now like the world layer.
        for (eye in 0 until minOf(2, params.eyes.size)) {
            val e = params.eyes[eye]
            for (k in 0 until 2) {
                val o = (eye * 2 + k) * 4
                if (o + 3 >= ov.cursors.size || ov.cursors[o + 2] <= 0f) continue
                val px = turnBack(sOv, e, ov.cursors[o], ov.cursors[o + 1]) ?: continue
                curEye[o] = px[0]
                curEye[o + 1] = px[1]
                curEye[o + 2] = ov.cursors[o + 2]
                curEye[o + 3] = ov.cursors[o + 3]
                growOvBox(eye, px[0], px[1], curReach)
                overlayOn = true
            }
        }
        // Pinch rings: Dart's, each at the nearest native hand's own pinch
        // point in the shown camera frame (where its mask is), else at
        // Dart's own point.
        val rings = ov.rings
        val e0 = params.eyes[0]
        val aspect = e0.camRect[2] / e0.camRect[3]
        for (h in 0 until minOf(2, rings.size / 4)) {
            val radius = rings[h * 4 + 2]
            val pinching = rings[h * 4 + 3]
            if (radius <= 0f) continue
            pinchUv[0] = rings[h * 4]
            pinchUv[1] = rings[h * 4 + 1]
            var best = 0.2f * 0.2f
            val du0 = pinchUv[0]
            val dv0 = pinchUv[1]
            for (k in 0 until hands.active) {
                hands.pinchPoint(k, aspect, nativePinch)
                val du = nativePinch[0] - du0
                val dv = nativePinch[1] - dv0
                if (du * du + dv * dv < best) {
                    best = du * du + dv * dv
                    pinchUv[0] = nativePinch[0]
                    pinchUv[1] = nativePinch[1]
                }
            }
            // The camera point, for the recording's centre view.
            ringUv[h * 2] = pinchUv[0]
            ringUv[h * 2 + 1] = pinchUv[1]
            for (eye in 0 until minOf(2, params.eyes.size)) {
                val e = params.eyes[eye]
                // Camera uv to the direction at capture, turned to now.
                val calibrated = projectionRect(e)
                val ex = (pinchUv[0] * calibrated[2] + calibrated[0] - e.axisX) / e.focal
                val ey = -(pinchUv[1] * calibrated[3] + calibrated[1] - e.axisY) / e.focal
                val px = turnDir(sCam, e, ex.toDouble(), ey.toDouble()) ?: continue
                val o = (eye * 2 + h) * 4
                ringEye[o] = px[0]
                ringEye[o + 1] = px[1]
                ringEye[o + 2] = radius
                ringEye[o + 3] = pinching
                growOvBox(eye, px[0], px[1], radius + 10f)
                overlayOn = true
            }
        }
        return overlayOn
    }

    /** The eye px box the pointer draws in (x0, y0, x1, y1 per eye): the overlay is shaded only there. */
    private val ovBox = FloatArray(8)

    /** Each pinch ring's camera uv (-1: none), for the recording's view. */
    private val ringUv = FloatArray(4)

    private fun growOvBox(eye: Int, x: Float, y: Float, r: Float) {
        val o = eye * 4
        if (ovBox[o + 2] <= ovBox[o]) {
            ovBox[o] = x - r; ovBox[o + 1] = y - r; ovBox[o + 2] = x + r; ovBox[o + 3] = y + r
        } else {
            ovBox[o] = minOf(ovBox[o], x - r); ovBox[o + 1] = minOf(ovBox[o + 1], y - r)
            ovBox[o + 2] = maxOf(ovBox[o + 2], x + r); ovBox[o + 3] = maxOf(ovBox[o + 3], y + r)
        }
    }

    /** Eye px drawn at the pose of [s]'s T to eye px now (e_T = S e_now, so e_now = S^T e_T). */
    private fun turnBack(s: DoubleArray, e: Eye, px: Float, py: Float): FloatArray? =
        turnDir(s, e, ((px - e.axisX) / e.focal).toDouble(), (-(py - e.axisY) / e.focal).toDouble())

    private fun turnDir(s: DoubleArray, e: Eye, x: Double, y: Double): FloatArray? {
        val nx = s[0] * x + s[3] * y + s[6]
        val ny = s[1] * x + s[4] * y + s[7]
        val nz = s[2] * x + s[5] * y + s[8]
        if (nz < 0.05) return null
        return floatArrayOf((e.axisX + e.focal * nx / nz).toFloat(), (e.axisY - e.focal * ny / nz).toFloat())
    }

    private fun setMaskUniforms(prog: Int, params: Params) {
        fun loc(n: String) = GLES30.glGetUniformLocation(prog, n)
        val t = hands.tun
        val e0 = params.eyes[0]
        val aspect = e0.camRect[2] / e0.camRect[3]
        val c = cam
        val texW = (c?.width ?: 1920).toFloat()
        val texH = (c?.height ?: 1080).toFloat()
        val q = if (t.quality >= 0) t.quality else quality
        val k = if (q >= 2) hands.uK.copyOf().also { it[3] = 0f; it[7] = 0f } else hands.uK
        GLES30.glUniform2fv(loc("uHandP"), 42, hands.uP, 0)
        GLES30.glUniform4fv(loc("uHandBox"), 2, hands.uBox, 0)
        GLES30.glUniform4fv(loc("uHandK"), 2, k, 0)
        GLES30.glUniform4fv(loc("uHandS"), 2, hands.uS, 0)
        GLES30.glUniform4fv(loc("uHandT"), 2, hands.uT, 0)
        GLES30.glUniform4f(loc("uMaskA"), t.width, t.dilation, t.slope, t.bias)
        GLES30.glUniform4f(loc("uMaskB"), t.gain, t.clampLogit, t.stepPx / texW, t.stepPx / texH)
        GLES30.glUniform4f(loc("uMaskC"), aspect, t.lumLo, t.lumHi, t.core)
        GLES30.glUniform4f(loc("uMaskD"), t.sigma, if (t.forearm) 1f else 0f, if (q >= 1) 1f else 0f, 0f)
    }

    /** The eye program's side of the mask: the pass's texture, the hands' box, fade and world factor (these move at the display rate). */
    private fun setEyeMaskUniforms(prog: Int, params: Params, handsDrawn: Boolean) {
        fun loc(n: String) = GLES30.glGetUniformLocation(prog, n)
        val t = hands.tun
        val e0 = params.eyes[0]
        GLES30.glActiveTexture(GLES30.GL_TEXTURE2)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, maskTex)
        GLES30.glUniform1i(loc("uMask"), 2)
        GLES30.glUniform2f(loc("uMaskSize"), maxOf(1, maskW).toFloat(), maxOf(1, maskH).toFloat())
        if (handsDrawn && maskTex != 0) {
            GLES30.glUniform4f(loc("uMaskBox"), maskBoxUv[0], maskBoxUv[1], maskBoxUv[2], maskBoxUv[3])
        } else {
            GLES30.glUniform4f(loc("uMaskBox"), -1f, -1f, -1f, -1f)
        }
        val k = hands.uK
        GLES30.glUniform4f(loc("uHandMix"), k[1], k[5], k[2], k[6])
        GLES30.glUniform2f(loc("uMaskEdge"), if (t.edge) 1f else 0f, t.sigma)
        // Ring and cursor sizes in angles in the headset, as in Flutter mode:
        // one unit is 0.12 degrees.
        GLES30.glUniform1f(loc("uUnit"), (e0.focal * Math.tan(Math.toRadians(0.12))).toFloat())
    }

    private fun setOverlayUniforms(prog: Int, eye: Int) {
        val o = eye * 8
        GLES30.glUniform1i(GLES30.glGetUniformLocation(prog, "uOverlay"), if (overlayOn) 1 else 0)
        GLES30.glUniform4fv(GLES30.glGetUniformLocation(prog, "uCur"), 2, curEye, o)
        GLES30.glUniform4fv(GLES30.glGetUniformLocation(prog, "uRing"), 2, ringEye, o)
        GLES30.glUniform4fv(GLES30.glGetUniformLocation(prog, "uOvBox"), 1, ovBox, eye * 4)
    }

    /** GPU time of the eye pass (EXT_disjoint_timer_query) where the driver has it; never waits for a result. */
    private fun beginGpuTimer(): Int {
        if (!timerQueries) return -1
        for (k in queries.indices) {
            if (queryLive and (1 shl k) == 0) continue
            val avail = IntArray(1)
            GLES30.glGetQueryObjectuiv(queries[k], GLES30.GL_QUERY_RESULT_AVAILABLE, avail, 0)
            if (avail[0] == 0) continue
            val ns = IntArray(1)
            GLES30.glGetQueryObjectuiv(queries[k], GLES30.GL_QUERY_RESULT, ns, 0)
            queryLive = queryLive and (1 shl k).inv()
            val disjoint = IntArray(1)
            GLES30.glGetIntegerv(GL_GPU_DISJOINT_EXT, disjoint, 0)
            if (disjoint[0] != 0) continue
            val ms = (ns[0].toLong() and 0xffffffffL) / 1e6
            gpuAll.add(ms)
            if (queryHands[k]) {
                gpuHands.add(ms)
                autoQuality(ms)
            } else {
                gpuBase.add(ms)
            }
        }
        val k = queryNext
        if (queryLive and (1 shl k) != 0) return -1
        queryNext = (queryNext + 1) % queries.size
        GLES30.glBeginQuery(GL_TIME_ELAPSED_EXT, queries[k])
        return k
    }

    private fun endGpuTimer(k: Int, handsOn: Boolean) {
        if (k < 0) return
        GLES30.glEndQuery(GL_TIME_ELAPSED_EXT)
        queryHands[k] = handsOn
        queryLive = queryLive or (1 shl k)
    }

    // The automatic quality step: when the eye pass with hands runs over the
    // budget for a second, the mask drops its four neighbour taps (step 1),
    // then the colour (step 2, the shape alone); back up after 3 s well under.
    private var overSince = 0L
    private var underSince = 0L

    private fun autoQuality(ms: Double) {
        val budget = hands.tun.budgetMs
        val now = SystemClock.elapsedRealtime()
        if (ms > budget) {
            underSince = 0
            if (overSince == 0L) overSince = now
            if (now - overSince > 1000 && quality < 2) {
                quality++
                overSince = now
            }
        } else if (ms < budget * 0.6) {
            overSince = 0
            if (underSince == 0L) underSince = now
            if (now - underSince > 3000 && quality > 0) {
                quality--
                underSince = now
            }
        } else {
            overSince = 0
            underSince = 0
        }
    }

    private fun link(vs: String, fs: String): Int {
        fun compile(type: Int, src: String): Int {
            val s = GLES30.glCreateShader(type)
            GLES30.glShaderSource(s, src)
            GLES30.glCompileShader(s)
            val ok = IntArray(1)
            GLES30.glGetShaderiv(s, GLES30.GL_COMPILE_STATUS, ok, 0)
            check(ok[0] != 0) { "shader: ${GLES30.glGetShaderInfoLog(s)}" }
            return s
        }
        val prog = GLES30.glCreateProgram()
        GLES30.glAttachShader(prog, compile(GLES30.GL_VERTEX_SHADER, vs))
        GLES30.glAttachShader(prog, compile(GLES30.GL_FRAGMENT_SHADER, fs))
        GLES30.glLinkProgram(prog)
        val ok = IntArray(1)
        GLES30.glGetProgramiv(prog, GLES30.GL_LINK_STATUS, ok, 0)
        check(ok[0] != 0) { "link: ${GLES30.glGetProgramInfoLog(prog)}" }
        return prog
    }

    companion object {
        private const val TAG = "OrionCompositor"
        private const val EGL_CONTEXT_PRIORITY_LEVEL_IMG = 0x3100
        private const val EGL_CONTEXT_PRIORITY_HIGH_IMG = 0x3101
        private const val GL_TIME_ELAPSED_EXT = 0x88BF
        private const val GL_GPU_DISJOINT_EXT = 0x8FBB
        private const val EGL_RECORDABLE_ANDROID = 0x3142

        /** Privacy plates the record pass takes at once (more: the whole picture is covered). */
        const val PLATES = 6

        /** The HUD magnification's fall-off, a share of the frame's height. */
        const val MAG_FALL = 0.06f

        /** The record HUD strip is the screen's height over this (360 px on a 1080 px screen). */
        const val RECORD_STRIP_SHARE = 3

        /** Compiles and links a program (the compositor's own helper, for HandOcclusion's sampler). */
        fun linkProgram(vs: String, fs: String): Int {
            fun compile(type: Int, src: String): Int {
                val sh = GLES30.glCreateShader(type)
                GLES30.glShaderSource(sh, src)
                GLES30.glCompileShader(sh)
                val ok = IntArray(1)
                GLES30.glGetShaderiv(sh, GLES30.GL_COMPILE_STATUS, ok, 0)
                check(ok[0] != 0) { "shader: ${GLES30.glGetShaderInfoLog(sh)}" }
                return sh
            }
            val prog = GLES30.glCreateProgram()
            GLES30.glAttachShader(prog, compile(GLES30.GL_VERTEX_SHADER, vs))
            GLES30.glAttachShader(prog, compile(GLES30.GL_FRAGMENT_SHADER, fs))
            GLES30.glLinkProgram(prog)
            val ok = IntArray(1)
            GLES30.glGetProgramiv(prog, GLES30.GL_LINK_STATUS, ok, 0)
            check(ok[0] != 0) { "link: ${GLES30.glGetProgramInfoLog(prog)}" }
            return prog
        }

        /** The pose strip cell size (logical px). */
        const val STRIP_CELL = 4f

        const val VERTEX = """#version 300 es
in vec2 aPos;
in vec2 aP;
out vec2 vP;
void main() {
  vP = aP;
  gl_Position = vec4(aPos, 0.0, 1.0);
}
"""

        private const val STRIP_FRAGMENT = """#version 300 es
#extension GL_OES_EGL_image_external_essl3 : require
precision highp float;
uniform samplerExternalOES uUi;
uniform vec2 uCell[6];
in vec2 vP;
out vec4 o;
void main() {
  int i = int(gl_FragCoord.x);
  o = texture(uUi, uCell[i]);
}
"""

        // A monoscopic 360-degree photo at infinity, stationary in world
        // coordinates. The same angular ray is used by both eyes; no fake
        // depth, camera FOV restriction, or change to the lens calibration.
        private const val ENVIRONMENT_GLSL = """
uniform sampler2D uEnvironment;
uniform int uEnvironmentState; // 0 camera, 1 neutral VR, 2 panorama loaded
uniform mat3 uWorldFromHead;
vec3 environmentColor(vec3 e) {
  if (uEnvironmentState == 0) return vec3(0.0);
  if (uEnvironmentState != 2) return vec3(0.055, 0.075, 0.09);
  vec3 d = normalize(uWorldFromHead * e);
  float longitude = dot(d.xz, d.xz) > 1e-10 ? atan(d.x, d.z) : 0.0;
  vec2 uv = vec2(0.5 + longitude / 6.28318530718, 0.5 - asin(clamp(d.y, -1.0, 1.0)) / 3.14159265359);
  return texture(uEnvironment, uv).rgb;
}
"""

        // The eye: the lens pass of shaders/lens.frag (screen px to the
        // undistorted drawing's px), then the camera turned from its capture
        // rotation, the world layer from Flutter's, the head-locked layer
        // as it is; premultiplied over.
        private const val EYE_FRAGMENT = """#version 300 es
#extension GL_OES_EGL_image_external_essl3 : require
precision highp float;
uniform samplerExternalOES uCam;
uniform samplerExternalOES uUi;
uniform vec2 uEye;
uniform int uLens;
uniform vec2 uLensAxis;
uniform float uLensPx;
uniform float uScale;
uniform float uK1;
uniform float uK2;
uniform vec4 uBand;
uniform vec2 uAxis;
uniform float uF;
uniform vec4 uCamRect;
uniform int uHasCamCal;
uniform vec4 uCamCal;
uniform float uCamEyeTan;
uniform mat3 uSCam;
uniform mat3 uSUi;
uniform int uHasCam;
uniform int uHasUi;
uniform int uFlipCam;
uniform int uFlipUi;
uniform vec2 uUiSize;
uniform float uEyeX0;
uniform vec4 uStrip;
in vec2 vP;
out vec4 o;
vec2 proj(vec3 e) { return vec2(uAxis.x + uF * e.x / e.z, uAxis.y - uF * e.y / e.z); }
vec2 uiUv(vec2 px) { vec2 uv = px / uUiSize; return uFlipUi == 1 ? vec2(uv.x, 1.0 - uv.y) : uv; }
""" + ENVIRONMENT_GLSL + """
void main() {
  vec2 s = vP;
  if (uLens == 1) {
    if (vP.x < uBand.x || vP.x > uBand.z || vP.y < uBand.y || vP.y > uBand.w) { o = vec4(0.0, 0.0, 0.0, 1.0); return; }
    vec2 d = vP - uLensAxis;
    float r2 = dot(d, d) / (uLensPx * uLensPx);
    float f = uScale * (1.0 + uK1 * r2 + uK2 * r2 * r2);
    s = uLensAxis + d * f;
  }
  // Camera rays and the finite UI texture have independent bounds. The
  // optical band above still applies; the real camera must pass its own
  // source-UV and forward-ray tests. Retain the old camera-mode UI boundary
  // so expanding camera coverage cannot expand the interactive UI region.
  bool inEye = s.x >= 0.0 && s.y >= 0.0 && s.x <= uEye.x && s.y <= uEye.y;
  bool uiRegion = uLens != 1 || inEye || uEnvironmentState != 0;
  vec3 e = vec3((s.x - uAxis.x) / uF, -(s.y - uAxis.y) / uF, 1.0);
  vec3 c = environmentColor(e);
  if (uEnvironmentState == 0 && uHasCam == 1) {
    vec3 ec = uSCam * e;
    if (ec.z > 0.01) {
      vec2 uv = uHasCamCal == 1
          ? uCamCal.zw + uCamCal.xy * vec2(ec.x / ec.z - uCamEyeTan, -ec.y / ec.z)
          : (proj(ec) - uCamRect.xy) / uCamRect.zw;
      if (uv.x >= 0.0 && uv.y >= 0.0 && uv.x <= 1.0 && uv.y <= 1.0) {
        c = texture(uCam, uFlipCam == 1 ? vec2(uv.x, 1.0 - uv.y) : uv).rgb;
      }
    }
  }
  if (uHasUi == 1 && uiRegion) {
    vec3 ew = uSUi * e;
    if (ew.z > 0.01) {
      vec2 pw = proj(ew);
      if (pw.x >= 0.0 && pw.y >= 0.0 && pw.x < uEye.x && pw.y < uEye.y) {
        vec4 w = texture(uUi, uiUv(vec2(uEyeX0 + pw.x, pw.y)));
        c = w.rgb + c * (1.0 - w.a);
      }
    }
    if ((uEnvironmentState == 0 || (inEye && s.x < uEye.x && s.y < uEye.y)) &&
        !(s.x >= uStrip.x && s.x <= uStrip.z && s.y >= uStrip.y && s.y <= uStrip.w)) {
      vec4 h = texture(uUi, uiUv(vec2(uEyeX0 + s.x, uEye.y + s.y)));
      c = h.rgb + c * (1.0 - h.a);
    }
  }
  o = vec4(c, 1.0);
}
"""

        // The eye with the hands in front:
        // the eye shader above, plus the mask pass's texture upsampled by
        // assets/shaders/hand_mask_up.glsl (between EYE_MASK_HEAD and
        // EYE_MASK_MAIN) and the pointer drawn in front of the hands. Where the mask says hand, the camera's pixel
        // replaces the windows (only for a hand nearer than the window) and
        // the head-locked bars: final = mix(ui over camera, camera, alpha).
        private const val EYE_MASK_HEAD = """#version 300 es
#extension GL_OES_EGL_image_external_essl3 : require
precision highp float;
uniform samplerExternalOES uCam;
uniform samplerExternalOES uUi;
uniform vec2 uEye;
uniform int uLens;
uniform vec2 uLensAxis;
uniform float uLensPx;
uniform float uScale;
uniform float uK1;
uniform float uK2;
uniform vec4 uBand;
uniform vec2 uAxis;
uniform float uF;
uniform vec4 uCamRect;
uniform int uHasCamCal;
uniform vec4 uCamCal;
uniform float uCamEyeTan;
uniform mat3 uSCam;
uniform mat3 uSUi;
uniform int uHasCam;
uniform int uHasUi;
uniform int uFlipCam;
uniform int uFlipUi;
uniform vec2 uUiSize;
uniform float uEyeX0;
uniform vec4 uStrip;
uniform int uOverlay;
uniform vec4 uCur[2];
uniform vec4 uRing[2];
uniform vec4 uOvBox;
uniform float uUnit;
in vec2 vP;
out vec4 o;
vec2 proj(vec3 e) { return vec2(uAxis.x + uF * e.x / e.z, uAxis.y - uF * e.y / e.z); }
vec2 uiUv(vec2 px) { vec2 uv = px / uUiSize; return uFlipUi == 1 ? vec2(uv.x, 1.0 - uv.y) : uv; }
vec3 hmCam(vec2 uv) { return texture(uCam, uFlipCam == 1 ? vec2(uv.x, 1.0 - uv.y) : uv).rgb; }
""" + ENVIRONMENT_GLSL

        // The mask pass: the camera picture's uv at
        // the mask texture's size; hand_mask.glsl between PASS_HEAD and
        // PASS_MAIN. r, g: the alpha of hand 0 and 1; b: the camera's
        // luminance over the texel (the upsample's edge guide).
        private const val PASS_HEAD = """#version 300 es
#extension GL_OES_EGL_image_external_essl3 : require
precision highp float;
uniform samplerExternalOES uCam;
uniform int uFlipCam;
uniform vec2 uPassSize;
out vec4 o;
vec3 hmCam(vec2 uv) { return texture(uCam, uFlipCam == 1 ? vec2(uv.x, 1.0 - uv.y) : uv).rgb; }
"""

        private const val PASS_MAIN = """
void main() {
  vec2 uv = gl_FragCoord.xy / uPassSize;
  bool haveC = false;
  vec3 yc0 = vec3(0.0);
  float a0 = handAlpha(uv, 0, haveC, yc0);
  float a1 = handAlpha(uv, 1, haveC, yc0);
  vec2 d = 0.25 / uPassSize;
  vec3 W = vec3(0.299, 0.587, 0.114);
  float l = 0.25 * (dot(hmCam(uv + vec2(-d.x, -d.y)), W) + dot(hmCam(uv + vec2(d.x, -d.y)), W)
                  + dot(hmCam(uv + vec2(-d.x, d.y)), W) + dot(hmCam(uv + vec2(d.x, d.y)), W));
  o = vec4(a0, a1, l, 1.0);
}
"""

        private const val EYE_OVERLAY = """
const vec3 OV_CYAN = vec3(0.659, 0.800, 0.847);
const vec3 OV_WHITE = vec3(0.957, 0.957, 0.961);
float ovRing(vec2 p, vec2 c, float r, float w, float aa) { return clamp(0.5 - (abs(length(p - c) - r) - 0.5 * w) / aa, 0.0, 1.0); }
float ovDisc(vec2 p, vec2 c, float r, float aa) { return clamp(0.5 - (length(p - c) - r) / aa, 0.0, 1.0); }
// The pinch ring and the hit cursor as Flutter mode's hand painter draws
// them (eye_view.dart), in eye px.
vec3 overlay(vec3 col, vec2 s, float aa) {
  for (int i = 0; i < 2; i++) {
    vec4 r = uRing[i];
    if (r.z > 0.0) {
      float d = length(s - r.xy);
      col = mix(col, OV_CYAN, 0.25 * (1.0 - smoothstep(r.z - 6.0, r.z + 6.0, d)));
      col = mix(col, r.w > 0.5 ? OV_CYAN : OV_WHITE, ovRing(s, r.xy, r.z, r.w > 0.5 ? 2.5 : 1.5, aa));
    }
    vec4 c = uCur[i];
    if (c.z > 0.0) {
      float d = length(s - c.xy);
      col = mix(col, vec3(0.0), 0.333 * (1.0 - smoothstep(9.0 * uUnit - 3.0, 9.0 * uUnit + 3.0, d)));
      if (c.z > 1.5) {
        col = mix(col, OV_CYAN, ovDisc(s, c.xy, 6.0 * uUnit, aa));
        col = mix(col, OV_WHITE, ovRing(s, c.xy, 6.0 * uUnit, 1.5, aa));
      } else {
        col = mix(col, OV_WHITE, 0.95 * ovRing(s, c.xy, 8.0 * uUnit, 2.2, aa));
      }
      if (c.w >= 0.0 && c.w < 1.0) {
        float t = c.w;
        col = mix(col, OV_CYAN, 0.9 * (1.0 - t) * ovRing(s, c.xy, (8.0 + 22.0 * t) * uUnit, 3.0 * (1.0 - t) + 1.0, aa));
      }
    }
  }
  return col;
}
"""

        private const val EYE_MASK_MAIN = """
void main() {
  vec2 s = vP;
  if (uLens == 1) {
    if (vP.x < uBand.x || vP.x > uBand.z || vP.y < uBand.y || vP.y > uBand.w) { o = vec4(0.0, 0.0, 0.0, 1.0); return; }
    vec2 d = vP - uLensAxis;
    float r2 = dot(d, d) / (uLensPx * uLensPx);
    float f = uScale * (1.0 + uK1 * r2 + uK2 * r2 * r2);
    s = uLensAxis + d * f;
  }
  // Camera rays and the finite UI texture have independent bounds. The
  // optical band above still applies; the real camera must pass its own
  // source-UV and forward-ray tests. Retain the old camera-mode UI boundary
  // so expanding camera coverage cannot expand the interactive UI region.
  bool inEye = s.x >= 0.0 && s.y >= 0.0 && s.x <= uEye.x && s.y <= uEye.y;
  bool uiRegion = uLens != 1 || inEye || uEnvironmentState != 0;
  vec3 e = vec3((s.x - uAxis.x) / uF, -(s.y - uAxis.y) / uF, 1.0);
  vec3 cam = environmentColor(e);
  float hand = 0.0;
  float handWorld = 0.0;
  if (uEnvironmentState == 0 && uHasCam == 1) {
    vec3 ec = uSCam * e;
    if (ec.z > 0.01) {
      vec2 uv = uHasCamCal == 1
          ? uCamCal.zw + uCamCal.xy * vec2(ec.x / ec.z - uCamEyeTan, -ec.y / ec.z)
          : (proj(ec) - uCamRect.xy) / uCamRect.zw;
      if (uv.x >= 0.0 && uv.y >= 0.0 && uv.x <= 1.0 && uv.y <= 1.0) {
        cam = hmCam(uv);
        // No extra mask work outside the previous UI region.
        if (uiRegion) {
          vec2 hm = handMaskUp(uv, dot(cam, vec3(0.299, 0.587, 0.114)));
          hand = hm.x;
          handWorld = hm.y;
        }
      }
    }
  }
  vec3 c = cam;
  if (uHasUi == 1 && uiRegion) {
    vec3 ew = uSUi * e;
    if (ew.z > 0.01) {
      vec2 pw = proj(ew);
      if (pw.x >= 0.0 && pw.y >= 0.0 && pw.x < uEye.x && pw.y < uEye.y) {
        vec4 w = texture(uUi, uiUv(vec2(uEyeX0 + pw.x, pw.y)));
        c = w.rgb + c * (1.0 - w.a);
      }
    }
    // The hand in front of the windows it is nearer than.
    c = mix(c, cam, handWorld);
    if ((uEnvironmentState == 0 || (inEye && s.x < uEye.x && s.y < uEye.y)) &&
        !(s.x >= uStrip.x && s.x <= uStrip.z && s.y >= uStrip.y && s.y <= uStrip.w)) {
      vec4 h = texture(uUi, uiUv(vec2(uEyeX0 + s.x, uEye.y + s.y)));
      // And in front of the head-locked bars.
      c = mix(h.rgb + c * (1.0 - h.a), c, hand);
    }
  }
  // The pointer only inside its own box (the derivative outside the branch).
  float aa = max(fwidth(s.x), 1e-3);
  if (uOverlay == 1 && uiRegion && (uEnvironmentState == 0 || inEye) &&
      s.x >= uOvBox.x && s.y >= uOvBox.y && s.x <= uOvBox.z && s.y <= uOvBox.w) c = overlay(c, s, aa);
  o = vec4(c, 1.0);
}
"""

        // The recording's centre view: EYE_MASK_HEAD + REC_HEAD + hand_mask_up.glsl (or
        // NO_MASK_UP) + EYE_OVERLAY + REC_MAIN. vP is the centre frame's
        // logical px (CentreEyeScene); a direction from the centre eye
        // reads the camera at its true field of view, the left eye's world
        // layer at that direction shifted by half the lens distance at the
        // windows' depth (the right eye's where the left one's layer ends),
        // the head-locked layer the same way at the HUD plane, without the
        // pose strip and the debug HUD's box; then the hands, the pointer
        // and last the privacy plates.
        private const val REC_HEAD = """
uniform vec2 uRecAxis;
uniform vec4 uRecCam;
uniform vec2 uAxisL;
uniform vec2 uAxisR;
uniform int uTwoEyes;
uniform vec2 uWShift;
uniform vec2 uHShift;
uniform vec4 uHudCut[2];
uniform int uPlates;
uniform vec4 uPlate[12];
uniform int uCover;
uniform int uMags;
uniform vec4 uMag[2];
uniform float uMagK;
uniform float uMagFall;
uniform int uFramed;
uniform vec4 uDst[2];
uniform vec2 uScrim;
uniform vec2 uFrame;
uniform float uRecDpr;
uniform vec4 uSharp[2];
uniform int uSharpOn[2];
uniform float uVid;
uniform vec2 uUiPx;
"""

        private const val NO_MASK_UP = """
uniform sampler2D uMask;
uniform vec2 uMaskSize;
uniform vec4 uMaskBox;
uniform vec4 uHandMix;
uniform vec2 uMaskEdge;
vec2 handMaskUp(vec2 uv, float lum) { return vec2(0.0); }
"""

        private const val REC_MAIN = """
// The head-locked layer read for a group shown bigger in the margins of the
// video (Framed): a Catmull-Rom filter from nine bilinear taps (premultiplied
// alpha), so text and icons upscaled 1.25 to 2.5 times keep their edges; the
// plain bilinear read blurred them (my "terribly low quality" HUD).
vec4 uiSharp(vec2 lp) {
  // In the layer's texels (logical px times the pixel ratio), back to logical for uiUv.
  float k = max(uRecDpr, 1.0);
  vec2 t = lp * k - 0.5;
  vec2 f0 = floor(t);
  vec2 f = t - f0;
  vec2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f));
  vec2 w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
  vec2 w2 = f * (0.5 + f * (2.0 - 1.5 * f));
  vec2 w3 = f * f * (-0.5 + 0.5 * f);
  vec2 w12 = w1 + w2;
  vec2 o12 = w2 / w12;
  vec2 p0 = f0 - 0.5;
  vec2 p3 = f0 + 2.5;
  vec2 p12 = f0 + 0.5 + o12;
  vec4 c = vec4(0.0);
  c += texture(uUi, uiUv(vec2(p0.x, p0.y) / k)) * w0.x * w0.y;
  c += texture(uUi, uiUv(vec2(p12.x, p0.y) / k)) * w12.x * w0.y;
  c += texture(uUi, uiUv(vec2(p3.x, p0.y) / k)) * w3.x * w0.y;
  c += texture(uUi, uiUv(vec2(p0.x, p12.y) / k)) * w0.x * w12.y;
  c += texture(uUi, uiUv(vec2(p12.x, p12.y) / k)) * w12.x * w12.y;
  c += texture(uUi, uiUv(vec2(p3.x, p12.y) / k)) * w3.x * w12.y;
  c += texture(uUi, uiUv(vec2(p0.x, p3.y) / k)) * w0.x * w3.y;
  c += texture(uUi, uiUv(vec2(p12.x, p3.y) / k)) * w12.x * w3.y;
  c += texture(uUi, uiUv(vec2(p3.x, p3.y) / k)) * w3.x * w3.y;
  c = clamp(c, 0.0, 1.0);
  return vec4(min(c.rgb, vec3(c.a)), c.a);
}
bool inEye(vec2 p) { return p.x >= 0.0 && p.y >= 0.0 && p.x < uEye.x && p.y < uEye.y; }
bool inBox(vec2 p, vec4 r) { return p.x >= r.x && p.y >= r.y && p.x <= r.z && p.y <= r.w; }
float side(vec2 a, vec2 b, vec2 p) { vec2 u = b - a; vec2 v = p - a; return u.x * v.y - u.y * v.x; }
bool inQuad(vec2 p, vec4 ab, vec4 cd) {
  float s1 = side(ab.xy, ab.zw, p);
  float s2 = side(ab.zw, cd.xy, p);
  float s3 = side(cd.xy, cd.zw, p);
  float s4 = side(cd.zw, ab.xy, p);
  return (s1 >= 0.0 && s2 >= 0.0 && s3 >= 0.0 && s4 >= 0.0) || (s1 <= 0.0 && s2 <= 0.0 && s3 <= 0.0 && s4 <= 0.0);
}
// The head-locked controls uMagK times bigger about their centres, falling
// off to none around them (RecordGeometry.magnify, which the tests run).
vec2 magnify(vec2 p) {
  vec2 d = vec2(0.0);
  float c = 1.0 - 1.0 / uMagK;
  for (int i = 0; i < 2; i++) {
    if (i >= uMags) break;
    vec4 b = uMag[i];
    vec2 ctr = 0.5 * (b.xy + b.zw);
    vec2 pl = 0.5 * (b.zw - b.xy) * uMagK;
    vec2 q = abs(p - ctr);
    vec2 w = vec2(1.0) - smoothstep(pl, pl + vec2(uMagFall), q);
    d += (p - ctr) * c * w.x * w.y;
  }
  return p - d;
}
void main() {
  vec2 s = uMags > 0 ? magnify(vP) : vP;
  vec3 e = vec3((s.x - uRecAxis.x) / uF, -(s.y - uRecAxis.y) / uF, 1.0);
  vec3 cam = environmentColor(e);
  float hand = 0.0;
  float handWorld = 0.0;
  if (uEnvironmentState == 0 && uHasCam == 1) {
    vec3 ec = uSCam * e;
    if (ec.z > 0.01) {
      vec2 pc = vec2(uRecAxis.x + uF * ec.x / ec.z, uRecAxis.y - uF * ec.y / ec.z);
      vec2 uv = (pc - uRecCam.xy) / uRecCam.zw;
      // The frame is the camera's picture (drawn from its pose): a sample a
      // hair outside its edge takes the edge, never black.
      if (uv.x >= -0.03 && uv.y >= -0.03 && uv.x <= 1.03 && uv.y <= 1.03) {
        uv = clamp(uv, vec2(0.0005), vec2(0.9995));
        cam = hmCam(uv);
        vec2 hm = handMaskUp(uv, dot(cam, vec3(0.299, 0.587, 0.114)));
        hand = hm.x;
        handWorld = hm.y;
      }
    }
  }
  vec3 c = cam;
  bool hidden = uCover == 1;
  if (uHasUi == 1) {
    vec3 ew = uSUi * e;
    if (ew.z > 0.01) {
      vec2 t = vec2(uF * ew.x / ew.z, -uF * ew.y / ew.z);
      vec2 pl = uAxisL + t + vec2(uWShift.x, 0.0);
      for (int i = 0; i < 6; i++) {
        if (i >= uPlates) break;
        if (inQuad(pl, uPlate[2 * i], uPlate[2 * i + 1])) hidden = true;
      }
      // The left eye's layer, and past its right edge the right eye's; over
      // the last 12 px before that edge the two are cross-faded, so a
      // window not at the depth both are shifted for shows a soft seam, not
      // a torn, doubled edge.
      vec2 pr = uAxisR + t + vec2(uWShift.y, 0.0);
      bool hasL = inEye(pl);
      bool hasR = uTwoEyes == 1 && inEye(pr);
      float bl = hasL ? (hasR ? 1.0 - smoothstep(uEye.x - 12.0, uEye.x - 0.5, pl.x) : 1.0) : 0.0;
      // The right eye's layer only where it shows (past the left one's edge
      // and in the 12 px seam): one texture read less over nearly the whole
      // frame (2026-11-19).
      vec4 w = vec4(0.0);
      if (bl > 0.0) w = texture(uUi, uiUv(pl));
      if (bl < 1.0 && hasR) w = mix(texture(uUi, uiUv(vec2(uEye.x + pr.x, pr.y))), w, bl);
      c = w.rgb + c * (1.0 - w.a);
    }
    // The hand in front of the windows it is nearer than.
    c = mix(c, cam, handWorld);
    vec2 t0 = vec2(uF * e.x, -uF * e.y);
    vec2 hl = uAxisL + t0 + vec2(uHShift.x, 0.0);
    vec4 h = vec4(0.0);
    // Framed: the groups are not drawn where the wearer sees them.
    bool moved = false;
    for (int i = 0; i < 2; i++) {
      if (i >= uFramed) break;
      // A wide margin: the boxes are last frame's layout, and a group that
      // grows this frame (the capsule's caption line coming or going, the
      // pill's "hot" label) showed a sliver of its edge for a frame or two
      // where the wearer sees it: the thin dark bar flashing at one place
      // in my file of 2026-11-19 16:13 (45 times in a minute).
      if (inBox(s, uMag[i] + vec4(-48.0, -48.0, 48.0, 48.0))) moved = true;
    }
    if (moved) {
    } else if (inEye(hl)) {
      if (!inBox(hl, uStrip) && !inBox(hl, uHudCut[0])) h = texture(uUi, uiUv(vec2(hl.x, uEye.y + hl.y)));
    } else if (uTwoEyes == 1) {
      vec2 hr = uAxisR + t0 + vec2(uHShift.y, 0.0);
      if (inEye(hr) && !inBox(hr, uHudCut[1])) h = texture(uUi, uiUv(vec2(uEye.x + hr.x, uEye.y + hr.y)));
    }
    // And in front of the head-locked bars.
    c = mix(h.rgb + c * (1.0 - h.a), c, hand);
    if (uFramed > 0) {
      // A soft shade in the margins, so the bars read clean
      // over whatever is behind them; then each group at its place there.
      if (uScrim.x > 0.0 && s.y < uScrim.x) c *= mix(0.5, 1.0, smoothstep(0.0, 1.0, s.y / uScrim.x));
      if (uScrim.y > 0.0 && s.y > uFrame.y - uScrim.y) c *= mix(0.5, 1.0, smoothstep(0.0, 1.0, (uFrame.y - s.y) / uScrim.y));
      for (int i = 0; i < 2; i++) {
        if (i >= uFramed) break;
        vec4 d = uDst[i];
        if (!inBox(s, d)) continue;
        vec4 g = vec4(0.0);
        bool has = false;
        if (uSharpOn[i] == 1) {
          // The record HUD strip: this video px's own texel, no filter.
          vec2 v = floor(s * uVid);
          vec2 tx = floor(uSharp[i].xy + (v - uSharp[i].zw)) + 0.5;
          vec2 uv = tx / uUiPx;
          g = texture(uUi, uFlipUi == 1 ? vec2(uv.x, 1.0 - uv.y) : uv);
          has = true;
        } else {
          vec2 q = 0.5 * (uMag[i].xy + uMag[i].zw) + (s - 0.5 * (d.xy + d.zw)) / uMagK;
          vec2 hq = uAxisL + (q - uRecAxis) + vec2(uHShift.x, 0.0);
          has = inEye(hq) && !inBox(hq, uStrip) && !inBox(hq, uHudCut[0]);
          if (has) g = uiSharp(vec2(hq.x, uEye.y + hq.y));
        }
        if (has) {
          // A denser glass than in the headset: what is behind a bar is dimmed
          // to a third, so nothing reads through the bars or the controls.
          float dense = 1.0 - 0.65 * smoothstep(0.0, 0.12, g.a);
          c = mix(g.rgb + c * (1.0 - g.a) * dense, c, hand);
        }
      }
    }
  }
  float aa = max(fwidth(s.x), 1e-3);
  if (uOverlay == 1 && inBox(s, uOvBox)) c = overlay(c, s, aa);
  // Last, over the hands and the pointer: what must not be in the video.
  if (hidden) c = vec3(0.110, 0.110, 0.118);
  o = vec4(c, 1.0);
}
"""

    }
}
