package dev.orion.vision

import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLExt
import android.opengl.EGLSurface
import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.view.Surface
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer

/**
 * The passthrough's GL side for ARCore: an EGL context of its own (on the
 * caller's thread), the external OES texture ARCore writes the camera image
 * into, and one draw of that texture into Flutter's surface per camera
 * frame.
 *
 * The draw resamples once, with four taps per output pixel (a box over the
 * output pixel's footprint in the texture), so a 1920 px camera image
 * drawn into a smaller surface is averaged rather than skipped; the
 * surface is sized to what the eye shows (Dart says how wide), so Flutter
 * then draws it about one to one and the lens pass is the only other
 * resample.
 */
class PassthroughRenderer {
    private var display: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var context: EGLContext = EGL14.EGL_NO_CONTEXT
    private var config: EGLConfig? = null
    private var pbuffer: EGLSurface = EGL14.EGL_NO_SURFACE
    private var window: EGLSurface = EGL14.EGL_NO_SURFACE
    private var program = 0
    private var aPos = 0
    private var aUv = 0
    private var uTex = 0
    private var uStepX = 0
    private var uStepY = 0
    private var uTaps = 0

    /** The OES texture ARCore draws the camera image into. */
    var oesTexture = 0
        private set

    var surfaceWidth = 0
        private set
    var surfaceHeight = 0
        private set

    /** Four taps per pixel (true) or one bilinear tap (false: the switch if it costs too much). */
    @Volatile var supersample = true

    private val ndc: FloatBuffer = floatBuffer(floatArrayOf(-1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f))
    private val uv: FloatBuffer = floatBuffer(FloatArray(8))

    /** Sets up EGL and the texture on this thread (the GL thread). */
    fun init() {
        display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        val version = IntArray(2)
        check(EGL14.eglInitialize(display, version, 0, version, 1)) { "eglInitialize" }
        val attribs = intArrayOf(
            EGL14.EGL_RED_SIZE, 8, EGL14.EGL_GREEN_SIZE, 8, EGL14.EGL_BLUE_SIZE, 8, EGL14.EGL_ALPHA_SIZE, 8,
            EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
            EGL14.EGL_SURFACE_TYPE, EGL14.EGL_WINDOW_BIT or EGL14.EGL_PBUFFER_BIT,
            EGL14.EGL_NONE,
        )
        val configs = arrayOfNulls<EGLConfig>(1)
        val n = IntArray(1)
        check(EGL14.eglChooseConfig(display, attribs, 0, configs, 0, 1, n, 0) && n[0] > 0) { "eglChooseConfig" }
        config = configs[0]
        context = EGL14.eglCreateContext(display, config, EGL14.EGL_NO_CONTEXT, intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE), 0)
        check(context != EGL14.EGL_NO_CONTEXT) { "eglCreateContext" }
        pbuffer = EGL14.eglCreatePbufferSurface(display, config, intArrayOf(EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE), 0)
        check(EGL14.eglMakeCurrent(display, pbuffer, pbuffer, context)) { "eglMakeCurrent" }

        val tex = IntArray(1)
        GLES20.glGenTextures(1, tex, 0)
        oesTexture = tex[0]
        GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, oesTexture)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)

        program = link(VERTEX, FRAGMENT)
        aPos = GLES20.glGetAttribLocation(program, "aPos")
        aUv = GLES20.glGetAttribLocation(program, "aUv")
        uTex = GLES20.glGetUniformLocation(program, "uTex")
        uStepX = GLES20.glGetUniformLocation(program, "uStepX")
        uStepY = GLES20.glGetUniformLocation(program, "uStepY")
        uTaps = GLES20.glGetUniformLocation(program, "uTaps")
    }

    /** Points the draws at [surface] (Flutter's), [w] x [h] px; null detaches. */
    fun setSurface(surface: Surface?, w: Int, h: Int) {
        if (window != EGL14.EGL_NO_SURFACE) {
            EGL14.eglMakeCurrent(display, pbuffer, pbuffer, context)
            EGL14.eglDestroySurface(display, window)
            window = EGL14.EGL_NO_SURFACE
        }
        surfaceWidth = w
        surfaceHeight = h
        if (surface == null || !surface.isValid) return
        window = EGL14.eglCreateWindowSurface(display, config, surface, intArrayOf(EGL14.EGL_NONE), 0)
        if (window == EGL14.EGL_NO_SURFACE) {
        } else if (swapAsync && EGL14.eglMakeCurrent(display, window, window, context)) {
            // Never wait for Flutter to take the last frame: with the default
            // swap interval the swap blocks while Flutter's raster is behind
            // (a slow frame, a recording), which held ARCore's thread for
            // 400 ms at a time (in one test: 10 "no arcore frame"
            // losses). Interval 0 lets the newest camera frame replace one
            // Flutter has not drawn yet.
            val ok = EGL14.eglSwapInterval(display, 0)
            EGL14.eglMakeCurrent(display, pbuffer, pbuffer, context)
        }
    }

    val hasSurface: Boolean get() = window != EGL14.EGL_NO_SURFACE

    /** The full screen quad's corners in NDC, for ARCore's transform to texture coordinates. */
    fun ndcCorners(): FloatArray = floatArrayOf(-1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f)

    /** Sets the texture coordinates of the four corners (ARCore's transform). */
    fun setUv(corners: FloatArray) {
        uv.position(0)
        uv.put(corners)
        uv.position(0)
    }

    /**
     * Draws the OES texture over the whole surface and hands it to Flutter,
     * stamped [timestampNs]. Returns false when there is no surface.
     */
    fun draw(timestampNs: Long): Boolean {
        val t0 = System.nanoTime()
        try {
            return drawFrame(timestampNs)
        } finally {
            val ms = (System.nanoTime() - t0) / 1e6
            if (ms > 50) slowSwaps++
        }
    }

    /** Draws that took over 50 ms (a swap that waited on Flutter). */
    @Volatile var slowSwaps = 0L
        private set

    private fun drawFrame(timestampNs: Long): Boolean {
        if (window == EGL14.EGL_NO_SURFACE) return false
        if (!EGL14.eglMakeCurrent(display, window, window, context)) return false
        GLES20.glViewport(0, 0, surfaceWidth, surfaceHeight)
        GLES20.glUseProgram(program)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, oesTexture)
        GLES20.glUniform1i(uTex, 0)
        // One output pixel's step in texture coordinates along x and y: the
        // corners are bottom left, bottom right, top left, top right.
        val u = FloatArray(8)
        uv.position(0)
        uv.get(u)
        uv.position(0)
        val w = surfaceWidth.coerceAtLeast(1).toFloat()
        val h = surfaceHeight.coerceAtLeast(1).toFloat()
        GLES20.glUniform2f(uStepX, (u[2] - u[0]) / w, (u[3] - u[1]) / w)
        GLES20.glUniform2f(uStepY, (u[4] - u[0]) / h, (u[5] - u[1]) / h)
        GLES20.glUniform1f(uTaps, if (supersample) 1f else 0f)
        GLES20.glEnableVertexAttribArray(aPos)
        GLES20.glVertexAttribPointer(aPos, 2, GLES20.GL_FLOAT, false, 0, ndc)
        GLES20.glEnableVertexAttribArray(aUv)
        GLES20.glVertexAttribPointer(aUv, 2, GLES20.GL_FLOAT, false, 0, uv)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
        GLES20.glDisableVertexAttribArray(aPos)
        GLES20.glDisableVertexAttribArray(aUv)
        EGLExt.eglPresentationTimeANDROID(display, window, timestampNs)
        val ok = EGL14.eglSwapBuffers(display, window)
        // Back to the pbuffer: ARCore's update needs a current context.
        EGL14.eglMakeCurrent(display, pbuffer, pbuffer, context)
        return ok
    }

    fun release() {
        try {
            if (display != EGL14.EGL_NO_DISPLAY) {
                EGL14.eglMakeCurrent(display, pbuffer, pbuffer, context)
                if (oesTexture != 0) GLES20.glDeleteTextures(1, intArrayOf(oesTexture), 0)
                if (program != 0) GLES20.glDeleteProgram(program)
                EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
                if (window != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(display, window)
                if (pbuffer != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(display, pbuffer)
                if (context != EGL14.EGL_NO_CONTEXT) EGL14.eglDestroyContext(display, context)
                EGL14.eglTerminate(display)
            }
        } catch (_: Throwable) {}
        display = EGL14.EGL_NO_DISPLAY
        context = EGL14.EGL_NO_CONTEXT
        window = EGL14.EGL_NO_SURFACE
        pbuffer = EGL14.EGL_NO_SURFACE
        oesTexture = 0
        program = 0
    }

    private fun link(vs: String, fs: String): Int {
        fun compile(type: Int, src: String): Int {
            val s = GLES20.glCreateShader(type)
            GLES20.glShaderSource(s, src)
            GLES20.glCompileShader(s)
            val ok = IntArray(1)
            GLES20.glGetShaderiv(s, GLES20.GL_COMPILE_STATUS, ok, 0)
            check(ok[0] != 0) { "shader: ${GLES20.glGetShaderInfoLog(s)}" }
            return s
        }
        val p = GLES20.glCreateProgram()
        GLES20.glAttachShader(p, compile(GLES20.GL_VERTEX_SHADER, vs))
        GLES20.glAttachShader(p, compile(GLES20.GL_FRAGMENT_SHADER, fs))
        GLES20.glLinkProgram(p)
        val ok = IntArray(1)
        GLES20.glGetProgramiv(p, GLES20.GL_LINK_STATUS, ok, 0)
        check(ok[0] != 0) { "link: ${GLES20.glGetProgramInfoLog(p)}" }
        return p
    }

    companion object {
        /** eglSwapInterval 0 on the passthrough surface (spatial:set swapAsync). */
        @Volatile var swapAsync = true

        private const val TAG = "OrionPassthrough"

        private fun floatBuffer(v: FloatArray): FloatBuffer =
            ByteBuffer.allocateDirect(v.size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer().apply {
                put(v)
                position(0)
            }

        private const val VERTEX = """
            attribute vec2 aPos;
            attribute vec2 aUv;
            varying vec2 vUv;
            void main() {
                vUv = aUv;
                gl_Position = vec4(aPos, 0.0, 1.0);
            }
        """

        // Four taps at the quarter points of the output pixel's footprint.
        private const val FRAGMENT = """
            #extension GL_OES_EGL_image_external : require
            precision mediump float;
            uniform samplerExternalOES uTex;
            uniform vec2 uStepX;
            uniform vec2 uStepY;
            uniform float uTaps;
            varying vec2 vUv;
            void main() {
                if (uTaps < 0.5) {
                    gl_FragColor = texture2D(uTex, vUv);
                    return;
                }
                vec2 a = uStepX * 0.25;
                vec2 b = uStepY * 0.25;
                vec4 c = texture2D(uTex, vUv - a - b) + texture2D(uTex, vUv + a - b)
                       + texture2D(uTex, vUv - a + b) + texture2D(uTex, vUv + a + b);
                gl_FragColor = c * 0.25;
            }
        """
    }
}
