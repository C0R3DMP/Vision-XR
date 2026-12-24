package dev.orion.vision

import android.graphics.Bitmap
import android.graphics.Color

/**
 * The hand model's input from ARCore's CPU image: the planes go through [HandInputKernel] once,
 * straight into the picture's place in a pooled bitmap whose black border
 * was drawn when it was made. No per-frame bitmap is allocated.
 *
 * Each input geometry (plain, padded) has its own ring of three bitmaps: one
 * frame is in the model at a time and its slot is freed by its result, so a
 * bitmap is written again only after the two frames after it came back.
 *
 * Used on the analysis thread only.
 */
class HandInputBuilder {
    private val kernel = HandInputKernel()
    private var pixels = IntArray(0)
    private val rings = LinkedHashMap<String, Ring>()

    private class Ring(val bitmaps: Array<Bitmap?>) {
        var next = 0
    }

    /**
     * The input for [yuv] turned upright by [rotation], [pad] of its size in
     * black on every side, at most [maxSide] px on its longest side (0: no
     * cap). Returns the bitmap and [modelW, modelH, padL, padT, scale].
     */
    fun build(yuv: YuvCopy, rotation: Int, pad: Double, maxSide: Int): Pair<Bitmap, DoubleArray> {
        val uw = HandInputKernel.uprightWidth(yuv.width, yuv.height, rotation)
        val uh = HandInputKernel.uprightHeight(yuv.width, yuv.height, rotation)
        val g = HandInputKernel.geometry(uw, uh, pad, maxSide)
        val mw = g[0].toInt()
        val mh = g[1].toInt()
        val pl = g[2].toInt()
        val pt = g[3].toInt()
        val iw = g[5].toInt()
        val ih = g[6].toInt()
        val key = "$mw:$mh:$pl:$pt:$iw:$ih"
        val ring = rings.getOrPut(key) {
            // A geometry change (a new pad or size) drops the oldest rings.
            while (rings.size >= 4) rings.remove(rings.keys.first())
            Ring(arrayOfNulls(3))
        }
        val slot = ring.next
        ring.next = (slot + 1) % ring.bitmaps.size
        val bmp = ring.bitmaps[slot] ?: Bitmap.createBitmap(mw, mh, Bitmap.Config.ARGB_8888).also {
            it.eraseColor(Color.BLACK)
            ring.bitmaps[slot] = it
        }
        if (pixels.size < iw * ih) pixels = IntArray(iw * ih)
        kernel.convert(yuv.y, yuv.yRow, yuv.u, yuv.v, yuv.uvRow, yuv.uvPixel, yuv.width, yuv.height, rotation, pixels, 0, iw, iw, ih)
        bmp.setPixels(pixels, 0, iw, pl, pt, iw, ih)
        return Pair(bmp, doubleArrayOf(g[0], g[1], g[2], g[3], g[4]))
    }

    /** A new upright bitmap of the whole picture (the assistant's camera look). */
    fun upright(yuv: YuvCopy, rotation: Int): Bitmap {
        val uw = HandInputKernel.uprightWidth(yuv.width, yuv.height, rotation)
        val uh = HandInputKernel.uprightHeight(yuv.width, yuv.height, rotation)
        val px = IntArray(uw * uh)
        kernel.convert(yuv.y, yuv.yRow, yuv.u, yuv.v, yuv.uvRow, yuv.uvPixel, yuv.width, yuv.height, rotation, px, 0, uw, uw, uh)
        return Bitmap.createBitmap(px, uw, uh, Bitmap.Config.ARGB_8888)
    }
}
