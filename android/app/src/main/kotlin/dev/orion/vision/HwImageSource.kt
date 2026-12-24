package dev.orion.vision

import android.view.Surface

/**
 * A GPU image source for the native compositor: an AImageReader window a
 * producer renders into (Flutter's engine, the passthrough draw), whose
 * newest image is bound to a GL external texture only once the producer's
 * GPU work on it is done, so the compositor never waits on another GPU
 * client (hw_image_source_jni.cc). All calls but [surface] on the GL thread
 * with the compositor's context current.
 */
class HwImageSource private constructor(private var handle: Long, val width: Int, val height: Int) {
    /** The window the producer renders into. */
    val surface: Surface? = nSurface(handle)

    private val out = LongArray(4)

    /** The bound image's timestamp (the producer's presentation time, ns). */
    val timestampNs: Long get() = out[0]
    val latched: Long get() = out[1]
    val replaced: Long get() = out[2]
    val waited: Long get() = out[3]

    /** Binds the newest finished image to [tex]; true when a new one was bound. */
    fun latch(tex: Int): Boolean = handle != 0L && nLatch(handle, tex, out) == 1

    fun release() {
        if (handle != 0L) nRelease(handle)
        handle = 0L
    }

    companion object {
        init {
            System.loadLibrary("orion_compositor")
        }

        fun create(width: Int, height: Int, maxImages: Int = 4): HwImageSource? {
            val h = nCreate(width, height, maxImages)
            return if (h == 0L) null else HwImageSource(h, width, height)
        }

        @JvmStatic private external fun nCreate(w: Int, h: Int, maxImages: Int): Long
        @JvmStatic private external fun nSurface(handle: Long): Surface?
        @JvmStatic private external fun nLatch(handle: Long, tex: Int, out: LongArray): Int
        @JvmStatic private external fun nRelease(handle: Long)
    }
}
