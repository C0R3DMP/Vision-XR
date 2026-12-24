package dev.orion.vision

import android.app.Activity
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Matrix
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import android.view.Surface
import com.google.ar.core.ArCoreApk
import com.google.ar.core.CameraConfig
import com.google.ar.core.CameraConfigFilter
import com.google.ar.core.Config
import com.google.ar.core.Coordinates2d
import com.google.ar.core.Frame
import com.google.ar.core.Session
import com.google.ar.core.TrackingFailureReason
import com.google.ar.core.TrackingState
import com.google.ar.core.exceptions.NotYetAvailableException
import io.flutter.plugin.common.EventChannel
import io.flutter.view.TextureRegistry
import java.util.EnumSet
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * The camera through ARCore: ARCore owns the back camera
 * and gives, from the same frames, the 6DoF camera pose, the GPU texture
 * for the passthrough and the CPU image for the hands, all stamped with the
 * frame's capture time.
 *
 * Threads: every Session call runs on one GL thread (the EGL context ARCore
 * writes the camera texture into is current there). Per frame: update,
 * draw the texture into Flutter's surface, send the pose, and when the
 * hands want a frame copy the CPU image's planes (converted to RGBA on the
 * analysis thread).
 *
 * Failures (ARCore missing, a refused session, no frame for 3 s) call
 * [onFailure]; the camera module then falls back to CameraX.
 */
class ArCamera(
    private val activity: Activity,
    private val textures: TextureRegistry,
    private val hands: HandsModule?,
    private val status: (Map<String, Any?>) -> Unit,
    private val onFailure: (String) -> Unit,
    private val projectionFrames: NativeCameraProjection.Frames,
    private val foreground: CameraForeground,
) {
    private val main = Handler(Looper.getMainLooper())
    // Display priority (2026-11-17): ARCore's update, the passthrough draw
    // and the pose must never wait behind the hands or the UI.
    private val glThread = HandlerThread("orion-arcore", android.os.Process.THREAD_PRIORITY_DISPLAY).apply { start() }
    private val gl = Handler(glThread.looper)
    /**
     * The hands' input is built here. Foreground priority, so the scheduler
     * keeps it off the slow cores while the render threads are busy; its
     * thread id joins the camera's performance hint session (PerfHints).
     */
    private val analysis = Executors.newSingleThreadExecutor { r ->
        Thread({
            // Default priority (2026-11-17): above it, the prep took CPU
            // from ARCore's own tracking threads on the hot phone.
            analysisTid = android.os.Process.myTid()
            r.run()
        }, "orion-hands-prep")
    }
    @Volatile var analysisTid = 0
        private set
    private var hinted = false
    private val renderer = PassthroughRenderer()
    private val arProjection = FloatArray(16)
    private var projectionBasis: NativeCameraProjection.Basis? = null
    private var projectionEpoch = 0L
    private var sentCalibrationEpoch = 0L
    private var intrinsicsEpoch = 0L
    private var projectionSurfaceIsNative = false

    private var session: Session? = null
    private var configs: List<CameraConfig> = emptyList()
    private var active: CameraConfig? = null
    private var producer: TextureRegistry.SurfaceProducer? = null
    @Volatile private var running = false
    private val startTicket = java.util.concurrent.atomic.AtomicLong()
    @Volatile private var paused = false
    // Work from a paused or replaced ARCore session must not publish after a
    // newer source starts. Allocate lazily on a running foreground frame.
    private val handOwnerLock = Any()
    private var handOwner: CameraFrameOwner? = null

    private fun runningHandOwner(): CameraFrameOwner? = synchronized(handOwnerLock) {
        if (!running || paused || !foreground.visible()) null
        else handOwner ?: CameraFrameOwner().also { handOwner = it }
    }

    private fun invalidateHandOwner() = synchronized(handOwnerLock) {
        handOwner?.invalidate()
        handOwner = null
    }

    private var glReady = false

    /** The pose stream to Dart (orion/spatial). */
    @Volatile var poseSink: EventChannel.EventSink? = null

    // Sizes: the texture ARCore fills, the CPU image, and the surface drawn to.
    private var texW = 0
    private var texH = 0
    private var outW = 0
    private var outH = 0
    @Volatile private var wantOutW = 0
    private var displayRotation = Surface.ROTATION_90
    private var uprightRotation = 0
    private var sensorOrientation = 90

    // Numbers for the HUD, the metrics row and the log.
    @Volatile var fps = 0.0
        private set
    @Volatile var renderMs = 0.0
        private set
    @Volatile var updateMs = 0.0
        private set
    @Volatile var cpuMs = 0.0
        private set
    @Volatile var frames = 0L
        private set
    private var fpsFrames = 0
    private var fpsAt = 0L
    private var seq = 0L
    private var lastTs = 0L
    private val updateRetry = ArUpdateRetry()
    @Volatile private var lastFrameAt = 0L
    @Volatile private var firstFrameSeen = false
    @Volatile var trackingState = "stopped"
        private set
    @Volatile var failure = "none"
        private set
    private var clockOffsetNs: Long? = null

    /** Intrinsics of the upright CPU image (the hands) with the passthrough's under "view". */
    @Volatile var intrinsics: Map<String, Any?>? = null
        private set

    val isRunning: Boolean get() = running

    /**
     * Whether ARCore can run, and its camera configs: {available, reason,
     * configs: [{index, imageW, imageH, textureW, textureH, fpsMin, fpsMax,
     * cameraId, depth}]}. Creates the session (paused). Main thread.
     */
    fun listConfigs(): Map<String, Any?> {
        val availability = try {
            ArCoreApk.getInstance().checkAvailability(activity)
        } catch (e: Throwable) {
            return mapOf("available" to false, "reason" to "availability check failed: ${e.message}")
        }
        // The first answer can be "still checking": Dart asks again.
        if (availability.isTransient) {
            return mapOf("available" to false, "transient" to true, "reason" to "arcore ${availability.name.lowercase()}")
        }
        // Unsupported, not installed or too old: CameraX. An unknown answer
        // (timed out, an error) still tries the session, which says for sure.
        if (availability.isUnsupported || availability == ArCoreApk.Availability.SUPPORTED_NOT_INSTALLED ||
            availability == ArCoreApk.Availability.SUPPORTED_APK_TOO_OLD
        ) {
            return mapOf("available" to false, "reason" to "arcore ${availability.name.lowercase()}")
        }
        return try {
            val s = session ?: Session(activity).also { session = it }
            val filter = CameraConfigFilter(s)
                .setFacingDirection(CameraConfig.FacingDirection.BACK)
                .setTargetFps(EnumSet.of(CameraConfig.TargetFps.TARGET_FPS_30, CameraConfig.TargetFps.TARGET_FPS_60))
            configs = s.getSupportedCameraConfigs(filter)
            mapOf(
                "available" to true,
                "configs" to configs.mapIndexed { i, c ->
                    mapOf(
                        "index" to i,
                        "imageW" to c.imageSize.width, "imageH" to c.imageSize.height,
                        "textureW" to c.textureSize.width, "textureH" to c.textureSize.height,
                        "fpsMin" to c.fpsRange.lower, "fpsMax" to c.fpsRange.upper,
                        "cameraId" to c.cameraId,
                        "depth" to (c.depthSensorUsage == CameraConfig.DepthSensorUsage.REQUIRE_AND_USE),
                    )
                },
            )
        } catch (e: Throwable) {
            closeSession()
            mapOf("available" to false, "reason" to "session refused: ${e.javaClass.simpleName}: ${e.message}")
        }
    }

    /**
     * Starts the session with config [index], auto focus or fixed, the
     * surface [outWidth] px wide (0: the texture's width). Answers on the
     * main thread with {textureId, width, height, texture, image, ...} or
     * throws through [done]'s error.
     */
    fun start(index: Int, autoFocus: Boolean, outWidth: Int, done: (Map<String, Any?>?, String?) -> Unit) {
        val s = session
        val c = configs.getOrNull(index)
        if (s == null || c == null) {
            done(null, "no session or no config $index")
            return
        }
        val ticket = startTicket.incrementAndGet()
        invalidateHandOwner()
        active = c
        texW = c.textureSize.width
        texH = c.textureSize.height
        wantOutW = outWidth
        displayRotation = activity.orionDisplay?.rotation ?: Surface.ROTATION_90
        sensorOrientation = readSensorOrientation(c.cameraId)
        val displayDeg = when (displayRotation) {
            Surface.ROTATION_90 -> 90
            Surface.ROTATION_180 -> 180
            Surface.ROTATION_270 -> 270
            else -> 0
        }
        uprightRotation = ((sensorOrientation - displayDeg) % 360 + 360) % 360
        val p = producer ?: textures.createSurfaceProducer().also { producer = it }
        p.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
            override fun onSurfaceAvailable() {
                gl.post { attachSurface() }
            }

            override fun onSurfaceCleanup() {
                // The surface goes away when this returns: detach first.
                val latch = CountDownLatch(1)
                gl.post {
                    renderer.setSurface(null, 0, 0)
                    latch.countDown()
                }
                latch.await(300, TimeUnit.MILLISECONDS)
            }
        })
        gl.post {
            if (ticket != startTicket.get()) {
                main.post { done(null, "camera start cancelled") }
                return@post
            }
            updateRetry.reset()
            lastTs = 0L
            try {
                if (!glReady) {
                    renderer.init()
                    glReady = true
                }
                val cfg = Config(s)
                cfg.focusMode = if (autoFocus) Config.FocusMode.AUTO else Config.FocusMode.FIXED
                // update() returns at once; the loop waits a few ms when the
                // frame is not new (a blocking update could hold the camera
                // through a stop).
                cfg.updateMode = Config.UpdateMode.LATEST_CAMERA_IMAGE
                cfg.planeFindingMode = Config.PlaneFindingMode.DISABLED
                cfg.lightEstimationMode = Config.LightEstimationMode.DISABLED
                cfg.depthMode = Config.DepthMode.DISABLED
                cfg.instantPlacementMode = Config.InstantPlacementMode.DISABLED
                cfg.cloudAnchorMode = Config.CloudAnchorMode.DISABLED
                s.configure(cfg)
                s.cameraConfig = c
                s.setCameraTextureName(renderer.oesTexture)
                s.setDisplayGeometry(displayRotation, landscapeW(), landscapeH())
                sizeOutput()
                attachSurface()
                // Configuration and surface setup may block in the vendor layer.
                // An explicit stop that arrived there must not open the camera.
                if (ticket != startTicket.get()) {
                    main.post { done(null, "camera start cancelled") }
                    return@post
                }
                paused = true
                running = true
                resumeForeground(s, startupTicket = ticket)
                if (ticket != startTicket.get()) {
                    running = false
                    if (!paused) {
                        paused = true
                        s.pause()
                    }
                    main.post { done(null, "camera start cancelled") }
                    return@post
                }
                lastFrameAt = SystemClock.elapsedRealtime()
                firstFrameSeen = false
                if (!paused) gl.post(loop)
                main.postDelayed(watchdog, 3000)
                val info = describe()
                main.post { done(info, null) }
            } catch (e: Throwable) {
                running = false
                main.post { done(null, "${e.javaClass.simpleName}: ${e.message}") }
            }
        }
    }

    private fun landscapeW() = maxOf(texW, texH)
    private fun landscapeH() = minOf(texW, texH)

    /** The surface: the texture's shape, [wantOutW] wide (never wider than the texture). */
    private fun sizeOutput() {
        val w = if (wantOutW in 64 until landscapeW()) wantOutW else landscapeW()
        outW = w
        outH = Math.round(w.toDouble() * landscapeH() / landscapeW()).toInt()
        renderer.supersample = outW < landscapeW() * 0.95
    }

    private fun attachSurface() {
        projectionEpoch = projectionFrames.reset()
        projectionBasis = null
        projectionSurfaceIsNative = false
        val target = nativeTarget
        if (target != null) {
            // The native compositor's window.
            val s = target(outW, outH)
            if (s != null) {
                renderer.setSurface(s, outW, outH)
                projectionSurfaceIsNative = renderer.hasSurface
                return
            }
        }
        val p = producer ?: return
        p.setSize(outW, outH)
        renderer.setSurface(p.surface, outW, outH)
    }

    /** The native compositor's window provider (w, h) -> Surface, or null for Flutter's texture. */
    @Volatile private var nativeTarget: ((Int, Int) -> Surface?)? = null
    @Volatile var colorVisible = true
    private val colorCadence = HiddenCameraCadence()

    /** Draws the passthrough into the native compositor's window (or back into Flutter's texture with null). */
    fun setNativeTarget(target: ((Int, Int) -> Surface?)?) {
        gl.post {
            nativeTarget = target
            if (running) attachSurface()
        }
    }

    /** Dart says how wide the passthrough is drawn (physical px); the surface follows. */
    fun setOutputWidth(px: Int) {
        wantOutW = px
        gl.post {
            val before = outW
            sizeOutput()
            if (outW != before && running) {
                attachSurface()
                main.post { status(mapOf("event" to "preview", "width" to outW, "height" to outH)) }
            }
        }
    }

    fun describe(): Map<String, Any?> = mapOf(
        "mode" to "arcore",
        "textureId" to producer?.id(),
        "width" to outW,
        "height" to outH,
        "texture" to listOf(landscapeW(), landscapeH()),
        "image" to active?.let { listOf(maxOf(it.imageSize.width, it.imageSize.height), minOf(it.imageSize.width, it.imageSize.height)) },
        "fpsRange" to active?.let { listOf(it.fpsRange.lower, it.fpsRange.upper) },
        "cameraId" to active?.cameraId,
        "sensorOrientation" to sensorOrientation,
        "uprightRotation" to uprightRotation,
        "supersample" to renderer.supersample,
    )

    @Volatile private var textureBounds: List<Float>? = null
    fun stats(): Map<String, Any?> = mapOf(
        "cameraId" to active?.cameraId, "uvBounds" to textureBounds,
        "rotation" to uprightRotation, "view" to intrinsics?.get("view"),
        "mode" to "arcore", "fps" to fps, "frames" to frames, "renderMs" to renderMs, "updateMs" to updateMs,
        "cpuMs" to cpuMs, "tracking" to trackingState, "failure" to failure,
        "updateErrors" to updateRetry.total, "consecutiveUpdateErrors" to updateRetry.consecutive,
        "lastUpdateError" to updateRetry.lastError,
        "slowSwaps" to renderer.slowSwaps, "swapAsync" to PassthroughRenderer.swapAsync,
        "clock" to lastClockChoice, "clockProbe" to clockProbe, "native" to (nativeTarget != null),
        "width" to outW, "height" to outH, "texture" to listOf(landscapeW(), landscapeH()),
    )

    private val watchdog = object : Runnable {
        override fun run() {
            if (!running) return
            // The first frame after a start or a resume may take long on a
            // hot phone under the app's start (in one test: the 3 s
            // rule fired before any frame, and the whole session ran on
            // CameraX with the recording on Flutter's path at 3 fps).
            val limit = if (firstFrameSeen) 4000L else 15000L
            if (!paused && !updateRetry.terminal && SystemClock.elapsedRealtime() - lastFrameAt > limit) {
                onFailure("no arcore frame for ${limit / 1000} s")
                return
            }
            main.postDelayed(this, 1000)
        }
    }

    private val loop = object : Runnable {
        override fun run() {
            if (!running || paused || !foreground.visible()) return
            val s = session ?: return
            val owner = startTicket.get()
            val ticket = foreground.ticket()
            if (updateRetry.terminal) return
            fun ownsLoop() = running && !paused &&
                owner == startTicket.get() && foreground.permits(ticket)
            try {
                val expectedEpoch = projectionEpoch
                val t0 = System.nanoTime()
                val frame = s.update()
                val t1 = System.nanoTime()
                // A vendor update may return after the old owner paused.
                if (!ownsLoop() || expectedEpoch != projectionFrames.generation()) return
                updateMs = updateMs * 0.9 + (t1 - t0) / 1e6 * 0.1
                if (frame.timestamp != 0L && frame.timestamp != lastTs) {
                    lastTs = frame.timestamp
                    onFrame(frame, expectedEpoch, ::ownsLoop)
                    updateRetry.processedFrame()
                    // The camera's hint session (PerfHints): this frame's work
                    // on the GL thread, once the prep thread exists too.
                    val hints = PerfHints.forActivity(activity)
                    if (hints != null) {
                        if (!hinted) {
                            // ARCore's GL thread only: the hands' prep is not
                            // boosted over ARCore's own tracking.
                            hints.startCamera(intArrayOf(glThread.threadId))
                            hinted = true
                        }
                        hints.reportCamera(System.nanoTime() - t0)
                    }
                } else {
                    // Avoid polling a 30 fps camera 250 times a second.
                    if (ownsLoop()) gl.postDelayed(this, if ((active?.fpsRange?.upper ?: 30) <= 30) 8L else 4L)
                    return
                }
            } catch (e: Throwable) {
                if (!ownsLoop()) return
                val kind = e.javaClass.simpleName
                val fatal = e is com.google.ar.core.exceptions.CameraNotAvailableException ||
                    e is com.google.ar.core.exceptions.FatalException || e is Error
                val delay = updateRetry.failure(kind, fatal)
                if (updateRetry.consecutive == 1 || delay < 0) {
                    android.util.Log.w(TAG, "ARCore frame processing failed ($kind), retry=$delay", e)
                }
                if (delay < 0) {
                    invalidateHandOwner()
                    // Do not set running=false: pause/stop must still retire the session.
                    val count = updateRetry.consecutive
                    main.post {
                        if (ownsLoop()) onFailure("update: $kind after $count failures")
                    }
                } else {
                    gl.postDelayed(this, delay)
                }
                return
            }
            if (ownsLoop()) gl.post(this)
        }
    }

    private fun onFrame(frame: Frame, expectedEpoch: Long, ownsLoop: () -> Boolean) {
        if (!ownsLoop() || expectedEpoch != projectionFrames.generation()) return
        val arrivedNs = SystemClock.elapsedRealtimeNanos()
        lastFrameAt = SystemClock.elapsedRealtime()
        firstFrameSeen = true
        frames++
        fpsFrames++
        val now = SystemClock.elapsedRealtime()
        if (fpsAt == 0L) fpsAt = now
        if (now - fpsAt >= 1000) {
            fps = fpsFrames * 1000.0 / (now - fpsAt)
            fpsFrames = 0
            fpsAt = now
        }
        val captureNs = captureTime(frame, arrivedNs)

        // The passthrough: ARCore's texture coordinates for the quad (they
        // carry the rotation to the display), drawn into Flutter's surface.
        val viewportChanged = frame.hasDisplayGeometryChanged() || seq == 0L
        if (viewportChanged) {
            val nextEpoch = projectionFrames.resetIfCurrent(expectedEpoch)
            if (nextEpoch == 0L) return
            projectionEpoch = nextEpoch
            projectionBasis = null
        }
        if (projectionBasis == null) {
            projectionBasis = try {
                frame.camera.getProjectionMatrix(arProjection, 0, 0.1f, 100f)
                NativeCameraProjection.fromGl(arProjection)?.let { projection ->
                    projectionFrames.bind(projectionEpoch, projection, displayRotation,
                        outW, outH, active?.cameraId)
                }
            } catch (_: RuntimeException) {
                null
            }
        }
        val basis = projectionBasis
        val frameEpoch = projectionEpoch
        if (!ownsLoop() || frameEpoch != projectionFrames.generation()) return
        if (viewportChanged) {
            val out = FloatArray(8)
            frame.transformCoordinates2d(Coordinates2d.OPENGL_NORMALIZED_DEVICE_COORDINATES, renderer.ndcCorners(), Coordinates2d.TEXTURE_NORMALIZED, out)
            renderer.setUv(out)
            val xs = listOf(out[0], out[2], out[4], out[6])
            val ys = listOf(out[1], out[3], out[5], out[7])
            textureBounds = listOf(xs.min(), ys.min(), xs.max(), ys.max())
        }
        val r0 = System.nanoTime()
        // In virtual environments retain fresh calibration/epoch samples but
        // don't submit full-rate invisible camera color. Never skip pose or
        // CPU hand inputs; the first frame after a new projection is forced.
        val drawColor = colorCadence.shouldDraw(colorVisible, arrivedNs, projectionEpoch)
        val stamp = if (drawColor && projectionSurfaceIsNative && basis != null) {
            projectionFrames.publish(basis, captureNs)
        } else null
        if (!ownsLoop() || frameEpoch != projectionFrames.generation()) {
            projectionFrames.discard(stamp)
            return
        }
        // A repeated capture timestamp cannot identify a different native
        // color buffer. Retain the prior valid frame and continue pose/hands.
        val submitColor = drawColor && (!projectionSurfaceIsNative || basis == null || stamp != null)
        if (submitColor && renderer.draw(captureNs)) {
            val projection = basis?.projection
            if (basis != null && projection != null && captureNs > 0L &&
                sentCalibrationEpoch != basis.epoch && projectionFrames.isCurrentBasis(basis)) {
                sentCalibrationEpoch = basis.epoch
                val packet = mapOf(
                    "event" to "cameraCalibration",
                    "source" to "arcore-rear-upright",
                    "epoch" to basis.epoch.toString(),
                    "revision" to basis.revision.toString(),
                    "captureNs" to captureNs.toString(),
                    "rotation" to basis.rotation.toString(),
                    "width" to basis.width.toString(),
                    "height" to basis.height.toString(),
                    "cameraId" to basis.cameraId,
                    "xSlope" to projection.xSlope.toDouble(),
                    "ySlope" to projection.ySlope.toDouble(),
                    "xCenter" to projection.xCenter.toDouble(),
                    "yCenter" to projection.yCenter.toDouble(),
                )
                main.post {
                    if (projectionFrames.isCurrentBasis(basis) && ownsLoop()) status(packet)
                }
            }
            drawFailedSince = 0L
        } else if (submitColor && !paused) {
            projectionFrames.discard(stamp)
            // Frames come but none reaches the screen (no surface, a refused
            // EGL surface): after 3 s CameraX takes over rather than a black room.
            val nowMs = SystemClock.elapsedRealtime()
            if (drawFailedSince == 0L) drawFailedSince = nowMs
            if (nowMs - drawFailedSince > 3000) {
                drawFailedSince = 0L
                main.post { if (ownsLoop() && frameEpoch == projectionFrames.generation()) onFailure("passthrough surface: nothing drawn for 3 s") }
            }
        }
        renderMs = renderMs * 0.9 + (System.nanoTime() - r0) / 1e6 * 0.1
        seq++

        // The pose of this very frame.
        val camera = frame.camera
        val state = camera.trackingState
        trackingState = when (state) {
            TrackingState.TRACKING -> "tracking"
            TrackingState.PAUSED -> "paused"
            else -> "stopped"
        }
        failure = failureName(camera.trackingFailureReason)
        val payload = HashMap<String, Any?>()
        payload["t"] = captureNs
        payload["seq"] = seq
        payload["tracking"] = trackingState
        payload["failure"] = failure
        if (state == TrackingState.TRACKING) {
            val m = FloatArray(16)
            camera.displayOrientedPose.toMatrix(m, 0)
            payload["pose"] = DoubleArray(16) { m[it].toDouble() }
        }
        if (seq == 1L || seq % 30 == 0L || intrinsicsEpoch != projectionEpoch) updateIntrinsics(frame, frameEpoch, ownsLoop)
        main.post { if (ownsLoop() && frameEpoch == projectionFrames.generation()) poseSink?.success(payload) }

        // The hands: the CPU image of the same frame.
        // One hand frame in conversion at a time (wantsFrame stays true until
        // the model takes the frame, so frames could queue up otherwise).
        if (converting || !ownsLoop() || frameEpoch != projectionFrames.generation()) return
        val wanted = hands?.wantsFrame() == true
        if (!wanted) return
        val frameOwner = runningHandOwner() ?: return
        val c0 = System.nanoTime()
        // One conversion at a time (converting), so one set of plane buffers
        // is reused: the copy is a few memcpys, no allocation.
        val copy = try {
            frame.acquireCameraImage().use { planes.fill(it) }
        } catch (e: NotYetAvailableException) {
            return
        } catch (e: Throwable) {
            return
        }
        cpuMs = cpuMs * 0.9 + (System.nanoTime() - c0) / 1e6 * 0.1
        val tsMs = frame.timestamp / 1_000_000L
        val submittedOrientation = CaptureOrientation.of(uprightRotation)
        // Sample CPU and texture intrinsics from this same frame. The
        // periodic diagnostics cache is only a legacy fallback, never a
        // claim of exact calibrated hand provenance.
        val exactLens = try {
            frameIntrinsics(frame, submittedOrientation, basis)
        } catch (_: Exception) {
            null
        }
        val frameLens = exactLens?.second ?: intrinsics
        // Keep exact producer basis and CPU lens on the inference submission.
        // The active hand mapper keeps using the historical view until Dart
        // and native rendering complete the same-basis acknowledgement.
        val handBasis = if (exactLens != null) {
            basis?.takeIf { projectionFrames.isCurrentBasis(it) }?.let { b ->
                val c = b.projection
                val inputK = exactLens.first
                mapOf(
                    "source" to "arcore-rear-upright",
                    "epoch" to b.epoch.toString(),
                    "revision" to b.revision.toString(),
                    "captureNs" to captureNs.toString(),
                    "width" to b.width.toString(),
                    "height" to b.height.toString(),
                    "rotation" to b.rotation.toString(),
                    "xSlope" to c.xSlope.toDouble(),
                    "ySlope" to c.ySlope.toDouble(),
                    "xCenter" to c.xCenter.toDouble(),
                    "yCenter" to c.yCenter.toDouble(),
                    "imageK" to inputK,
                )
            }
        } else null
        converting = true
        analysis.execute {
            val startNs = SystemClock.elapsedRealtimeNanos()
            try {
                hands?.detectYuv(copy, submittedOrientation.degrees, tsMs, captureNs, arrivedNs, startNs, handBasis, frameOwner, frameLens)
            } catch (_: Throwable) {} finally {
                converting = false
            }
        }
    }

    @Volatile private var converting = false
    private val planes = YuvCopy()
    private var drawFailedSince = 0L

    /**
     * The intrinsics of the upright CPU image, with the passthrough
     * texture's under "view": both are ARCore's unrotated (sensor) figures
     * turned upright the same way the pictures are.
     */
    private fun frameIntrinsics(frame: Frame, orientation: CaptureOrientation,
        basis: NativeCameraProjection.Basis?): Pair<Map<String, Any?>, Map<String, Any?>> {
        val cpu = frame.camera.imageIntrinsics
        val texture = frame.camera.textureIntrinsics
        val image = upright(cpu.focalLength, cpu.principalPoint, cpu.imageDimensions, orientation)
        val view = upright(texture.focalLength, texture.principalPoint, texture.imageDimensions, orientation)
        val lens = image + mapOf("view" to view, "source" to "arcore", "cameraId" to active?.cameraId,
            "rotation" to orientation.degrees, "projectionInputEpoch" to (basis?.epoch ?: projectionEpoch).toString(),
            "projectionInputRevision" to basis?.revision?.toString())
        return Pair(image, lens)
    }

    private fun updateIntrinsics(frame: Frame, frameEpoch: Long, ownsLoop: () -> Boolean) {
        try {
            val (image, map) = frameIntrinsics(frame, CaptureOrientation.of(uprightRotation), projectionBasis)
            val view = map["view"] as? Map<*, *> ?: return
            val changed = intrinsics == null || intrinsics!!["fx"] != image["fx"] || (intrinsics!!["view"] as Map<*, *>?)?.get("fx") != view["fx"]
            if (!ownsLoop() || frameEpoch != projectionFrames.generation()) return
            intrinsicsEpoch = frameEpoch
            intrinsics = map
            hands?.intrinsics = map
            if (changed) {
                main.post {
                    if (ownsLoop() && frameEpoch == projectionFrames.generation()) {
                        status(mapOf("event" to "intrinsics", "role" to "passthrough") +
                            view.entries.associate { it.key.toString() to it.value } + mapOf("source" to "arcore"))
                    }
                }
            }
        } catch (_: Throwable) {}
    }

    private fun upright(
        f: FloatArray, c: FloatArray, dims: IntArray,
        orientation: CaptureOrientation = CaptureOrientation.of(uprightRotation),
    ): Map<String, Any?> {
        val o = orientation.intrinsics(f, c, dims)
        return mapOf(
            "fx" to o[0], "fy" to o[1], "cx" to o[2], "cy" to o[3], "width" to o[4], "height" to o[5],
            "hfovDeg" to Math.toDegrees(2 * Math.atan(o[4] / 2 / o[0])),
            "vfovDeg" to Math.toDegrees(2 * Math.atan(o[5] / 2 / o[1])),
        )
    }

    /** The frame's timestamp on the elapsedRealtime clock (the sensors' and the hands'). */
    private fun toRealtime(ts: Long, arrivedNs: Long): Long {
        val off = clockOffsetNs ?: run {
            val age = arrivedNs - ts
            val o = if (age in 0L..1_000_000_000L) 0L else SystemClock.elapsedRealtimeNanos() - System.nanoTime()
            clockOffsetNs = o
            o
        }
        return ts + off
    }

    /**
     * The capture time on the sensor clock (elapsedRealtimeNanos). ARCore's
     * Frame.getTimestamp has no defined time base; the Android camera's
     * timestamp (SENSOR_TIMESTAMP) is on elapsedRealtime when the camera's
     * TIMESTAMP_SOURCE is REALTIME. `camClock` auto (default) takes the
     * camera's when its source is REALTIME and its age at arrival is 0 to
     * 500 ms, else ARCore's as before; `android` and `arcore` force one.
     * Logged once at the start and every 30 s (tag OrionArCore, "clock").
     */
    private fun captureTime(frame: Frame, arrivedNs: Long): Long {
        val ar = toRealtime(frame.timestamp, arrivedNs)
        val android = try {
            frame.androidCameraTimestamp
        } catch (e: Throwable) {
            0L
        }
        val source = timestampSource
        val androidOk = android > 0 && arrivedNs - android in 0L..500_000_000L
        val use = when (camClock) {
            "android" -> android > 0
            "arcore" -> false
            else -> source == "realtime" && androidOk
        }
        lastClockChoice = if (use) "android" else "arcore"
        if (seq == 0L || SystemClock.elapsedRealtime() - clockLoggedAt > 30_000) {
            clockLoggedAt = SystemClock.elapsedRealtime()
            val probe = mapOf(
                "arcore_ts" to frame.timestamp, "android_ts" to android, "arrived" to arrivedNs,
                "elapsed" to SystemClock.elapsedRealtimeNanos(), "nano" to System.nanoTime(),
                "source" to source, "arcore_age_ms" to (arrivedNs - frame.timestamp) / 1e6,
                "android_age_ms" to (if (android > 0) (arrivedNs - android) / 1e6 else null),
                "arcore_minus_android_ms" to (if (android > 0) (frame.timestamp - android) / 1e6 else null),
                "clock_offset_ns" to clockOffsetNs, "mode" to camClock, "used" to lastClockChoice,
            )
            clockProbe = probe
        }
        return if (use) android else ar
    }

    @Volatile var camClock = "auto"
    @Volatile var clockProbe: Map<String, Any?> = emptyMap()
        private set
    @Volatile private var lastClockChoice = "arcore"
    private var clockLoggedAt = 0L
    private val timestampSource: String by lazy {
        try {
            val cm = activity.getSystemService(Context.CAMERA_SERVICE) as CameraManager
            val id = active?.cameraId ?: "0"
            when (cm.getCameraCharacteristics(id).get(CameraCharacteristics.SENSOR_INFO_TIMESTAMP_SOURCE)) {
                CameraCharacteristics.SENSOR_INFO_TIMESTAMP_SOURCE_REALTIME -> "realtime"
                CameraCharacteristics.SENSOR_INFO_TIMESTAMP_SOURCE_UNKNOWN -> "unknown"
                else -> "other"
            }
        } catch (e: Throwable) {
            "error"
        }
    }

    private fun failureName(r: TrackingFailureReason?): String = when (r) {
        TrackingFailureReason.NONE, null -> "none"
        TrackingFailureReason.BAD_STATE -> "bad_state"
        TrackingFailureReason.INSUFFICIENT_LIGHT -> "insufficient_light"
        TrackingFailureReason.EXCESSIVE_MOTION -> "excessive_motion"
        TrackingFailureReason.INSUFFICIENT_FEATURES -> "insufficient_features"
        TrackingFailureReason.CAMERA_UNAVAILABLE -> "camera_unavailable"
        else -> r.name.lowercase()
    }

    private fun readSensorOrientation(cameraId: String): Int = try {
        val cm = activity.getSystemService(Context.CAMERA_SERVICE) as CameraManager
        cm.getCameraCharacteristics(cameraId).get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
    } catch (e: Throwable) {
        90
    }

    /** The activity paused: the camera is released (waits up to 500 ms). */
    fun pause() {
        if (!running || paused) return
        paused = true
        invalidateHandOwner()
        projectionFrames.reset()
        val latch = CountDownLatch(1)
        gl.post {
            try {
                session?.pause()
            } catch (_: Throwable) {}
            latch.countDown()
        }
        latch.await(500, TimeUnit.MILLISECONDS)
    }

    private fun resumeForeground(s: Session, ticket: Long = foreground.ticket(), startupTicket: Long? = null) {
        fun stillOwnsStart() = startupTicket == null || startupTicket == startTicket.get()
        if (!running || !foreground.permits(ticket) || !stillOwnsStart()) return
        s.resume()
        // A pause during a vendor call cannot leave the session running or
        // post a frame loop. Do not let a stopped session publish a frame.
        paused = false
        if (!running || !foreground.permits(ticket) || !stillOwnsStart()) {
            paused = true
            s.pause()
        }
    }

    fun resume() {
        if (!running) return
        val ticket = foreground.ticket()
        gl.post {
            if (!running || !paused || !foreground.permits(ticket)) return@post
            val s = session ?: return@post
            try {
                projectionEpoch = projectionFrames.reset()
                projectionBasis = null
                resumeForeground(s, ticket)
                if (!paused) {
                    updateRetry.processedFrame()
                    lastFrameAt = SystemClock.elapsedRealtime()
                    firstFrameSeen = false
                    gl.removeCallbacks(loop)
                    gl.post(loop)
                }
            } catch (e: Throwable) {
                main.post {
                    if (running && foreground.permits(ticket)) {
                        onFailure("resume: ${e.javaClass.simpleName}: ${e.message}")
                    }
                }
            }
        }
    }

    /** Stops the camera; the session is closed (a new start lists again). */
    fun stop() {
        startTicket.incrementAndGet()
        running = false
        invalidateHandOwner()
        projectionFrames.reset()
        main.removeCallbacks(watchdog)
        val latch = CountDownLatch(1)
        gl.post {
            running = false
            gl.removeCallbacks(loop)
            try {
                session?.pause()
            } catch (_: Throwable) {}
            closeSession()
            renderer.setSurface(null, 0, 0)
            latch.countDown()
        }
        latch.await(1000, TimeUnit.MILLISECONDS)
        producer?.release()
        producer = null
        trackingState = "stopped"
    }

    private fun closeSession() {
        try {
            session?.close()
        } catch (_: Throwable) {}
        session = null
        configs = emptyList()
    }

    fun dispose() {
        stop()
        gl.post {
            renderer.release()
            glReady = false
        }
        glThread.quitSafely()
        analysis.shutdown()
    }

    companion object {
        private const val TAG = "OrionArCore"
    }
}

/**
 * A YUV_420_888 image's planes copied out (so ARCore's image goes back at
 * once). The arrays are kept and refilled frame after frame. [toBitmap] is
 * the old conversion (an upright ARGB bitmap), kept behind `hands:set
 * handsFastPrep=false`.
 */
class YuvCopy {
    var width = 0
        private set
    var height = 0
        private set
    var y = ByteArray(0)
        private set
    var yRow = 0
        private set
    var u = ByteArray(0)
        private set
    var v = ByteArray(0)
        private set
    var uvRow = 0
        private set
    var uvPixel = 0
        private set

    fun fill(image: android.media.Image): YuvCopy {
        width = image.width
        height = image.height
        val py = image.planes[0]
        val pu = image.planes[1]
        val pv = image.planes[2]
        y = copy(py, y)
        u = copy(pu, u)
        v = copy(pv, v)
        yRow = py.rowStride
        uvRow = pu.rowStride
        uvPixel = pu.pixelStride
        return this
    }

    private fun copy(p: android.media.Image.Plane, into: ByteArray): ByteArray {
        val b = p.buffer
        b.rewind()
        val n = b.remaining()
        val out = if (into.size >= n) into else ByteArray(n)
        b.get(out, 0, n)
        return out
    }

    fun toBitmap(rotation: Int): Bitmap {
        val px = IntArray(width * height)
        for (j in 0 until height) {
            val yo = j * yRow
            val uvo = (j shr 1) * uvRow
            for (i in 0 until width) {
                val yy = (y[yo + i].toInt() and 0xff) - 16
                val k = uvo + (i shr 1) * uvPixel
                val uu = (u[k].toInt() and 0xff) - 128
                val vv = (v[k].toInt() and 0xff) - 128
                val c = if (yy < 0) 0 else 1192 * yy
                var r = (c + 1634 * vv) shr 10
                var g = (c - 833 * vv - 400 * uu) shr 10
                var b = (c + 2066 * uu) shr 10
                r = if (r < 0) 0 else if (r > 255) 255 else r
                g = if (g < 0) 0 else if (g > 255) 255 else g
                b = if (b < 0) 0 else if (b > 255) 255 else b
                px[j * width + i] = (0xff shl 24) or (r shl 16) or (g shl 8) or b
            }
        }
        val bmp = Bitmap.createBitmap(px, width, height, Bitmap.Config.ARGB_8888)
        if (rotation == 0) return bmp
        val m = Matrix().apply { postRotate(rotation.toFloat()) }
        return Bitmap.createBitmap(bmp, 0, 0, width, height, m, false)
    }

    companion object {
        fun of(image: android.media.Image): YuvCopy = YuvCopy().fill(image)
    }
}
