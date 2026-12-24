package dev.orion.vision

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.zip.Inflater

/**
 * The hand models' crops, prior, letterbox and decoders against the release's Python codecs
 * (tools/hand_models/export_fixtures.py, cv2 on a synthetic 640 x 480 picture of a hand).
 */
class HandCropsParityTest {
    private fun res(name: String) = javaClass.classLoader!!.getResource("handmodels/$name")!!
    private fun json(name: String) = JSONObject(res(name).readText())
    private fun arr(a: JSONArray) = DoubleArray(a.length()) { a.getDouble(it) }
    private fun floats(name: String): FloatArray {
        val b = ByteBuffer.wrap(res(name).readBytes()).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
        return FloatArray(b.remaining()).also { b.get(it) }
    }

    /** ARGB pixels of an 8-bit RGB PNG as cv2 writes it (no javax.imageio on the unit tests' classpath). */
    private fun png(name: String): Triple<IntArray, Int, Int> {
        val b = res(name).readBytes()
        val bb = ByteBuffer.wrap(b)
        var pos = 8
        var w = 0; var h = 0
        val idat = java.io.ByteArrayOutputStream()
        while (pos < b.size) {
            val len = bb.getInt(pos)
            val type = String(b, pos + 4, 4, Charsets.US_ASCII)
            if (type == "IHDR") {
                w = bb.getInt(pos + 8); h = bb.getInt(pos + 12)
                assertEquals("8-bit", 8, b[pos + 16].toInt())
                assertEquals("RGB", 2, b[pos + 17].toInt())
            }
            if (type == "IDAT") idat.write(b, pos + 8, len)
            pos += 12 + len
        }
        val inf = Inflater().apply { setInput(idat.toByteArray()) }
        val stride = w * 3
        val raw = ByteArray((stride + 1) * h)
        var got = 0
        while (got < raw.size && !inf.finished()) got += inf.inflate(raw, got, raw.size - got)
        val cur = IntArray(stride)
        val prev = IntArray(stride)
        val px = IntArray(w * h)
        for (y in 0 until h) {
            val f = raw[y * (stride + 1)].toInt()
            for (i in 0 until stride) {
                val x = raw[y * (stride + 1) + 1 + i].toInt() and 255
                val a = if (i >= 3) cur[i - 3] else 0
                val up = prev[i]
                val c = if (i >= 3) prev[i - 3] else 0
                cur[i] = (x + when (f) {
                    0 -> 0
                    1 -> a
                    2 -> up
                    3 -> (a + up) / 2
                    else -> { val p = a + up - c; val pa = Math.abs(p - a); val pb = Math.abs(p - up); val pc = Math.abs(p - c); if (pa <= pb && pa <= pc) a else if (pb <= pc) up else c }
                }) and 255
            }
            for (x in 0 until w) px[y * w + x] = (0xff shl 24) or (cur[x * 3] shl 16) or (cur[x * 3 + 1] shl 8) or cur[x * 3 + 2]
            System.arraycopy(cur, 0, prev, 0, stride)
        }
        return Triple(px, w, h)
    }

    private val picture: HandCrops.Picture by lazy { val (px, w, h) = png("hand_640x480.png"); HandCrops.Picture(px, w, h) }

    /** The fixture's picture, for the model tests. */
    fun pictureForTests(): HandCrops.Picture = picture

    /** A reference crop's R, G, B planes. */
    fun cropForTests(name: String): Array<FloatArray> {
        val (px, _, _) = png(name)
        return Array(3) { c -> FloatArray(px.size) { i -> ((px[i] shr (16 - 8 * c)) and 255).toFloat() } }
    }

    private fun kp(): DoubleArray {
        val a = json("mask_fixture.json").getJSONArray("kp")
        return DoubleArray(42) { a.getJSONArray(it / 2).getDouble(it % 2) }
    }

    /** Largest 8-bit difference of RGB planes against a PNG crop, and the share of values more than 1 apart. */
    private fun compare(rgb: Array<FloatArray>, name: String): Pair<Int, Double> {
        val (px, _, _) = png(name)
        var worst = 0
        var over = 0
        for (i in px.indices) for (c in 0 until 3) {
            val want = (px[i] shr (16 - 8 * c)) and 255
            val d = Math.abs(rgb[c][i].toInt() - want)
            worst = maxOf(worst, d)
            if (d > 1) over++
        }
        return Pair(worst, over.toDouble() / (px.size * 3))
    }

    @Test
    fun landmarkCropsMatchWarpAffine() {
        val lm = json("lm_fixture.json")
        val c = arr(lm.getJSONArray("centre"))
        val side = lm.getDouble("side")
        for ((out, file) in listOf(224 to "lm_mp2_crop.png", 256 to "lm_r2_crop.png")) {
            val a = HandCrops.affine(c[0], c[1], side, out)
            val rgb = Array(3) { FloatArray(out * out) }
            HandCrops.crop(picture, a, out, rgb)
            val (worst, share) = compare(rgb, file)
            println("crop $out: max 8-bit difference $worst, share over 1: $share")
            assertTrue("$file: $worst", worst <= 2)
            assertTrue("$file: $share", share < 0.01)
        }
    }

    @Test
    fun aPaddedScaledInputGivesTheSameCrop() {
        // The same picture inside a padded input at scale 1 (black around it): the crop must not change.
        val (px, w, h) = png("hand_640x480.png")
        val pad = 40
        val big = IntArray((w + 2 * pad) * (h + 2 * pad)) { 0xff000000.toInt() }
        for (y in 0 until h) System.arraycopy(px, y * w, big, (y + pad) * (w + 2 * pad) + pad, w)
        val padded = HandCrops.Picture(big, w + 2 * pad, h + 2 * pad, 1.0, pad.toDouble(), pad.toDouble())
        val a = HandCrops.affine(330.0, 250.0, 300.0, 128)
        val r1 = Array(3) { FloatArray(128 * 128) }
        val r2 = Array(3) { FloatArray(128 * 128) }
        HandCrops.crop(picture, a, 128, r1)
        HandCrops.crop(padded, a, 128, r2)
        for (c in 0 until 3) for (i in 0 until 128 * 128) assertEquals(r1[c][i], r2[c][i], 0f)
        assertEquals(640.0, padded.picW, 1e-9)
    }

    @Test
    fun maskInputAndPriorMatchTheCodec() {
        val want = floats("mask_input.bin")
        val (x, m) = HandCrops.maskInput(picture, kp(), 1.6)
        val fm = json("mask_fixture.json").getJSONArray("M")
        assertEquals(fm.getJSONArray(0).getDouble(0), m[0], 1e-5)
        assertEquals(fm.getJSONArray(0).getDouble(2), m[1], 1e-3)
        assertEquals(fm.getJSONArray(1).getDouble(2), m[2], 1e-3)
        val n = 128 * 128
        var worst = 0.0
        for (i in 0 until 3 * n) worst = maxOf(worst, Math.abs(x[i] - want[i]).toDouble())
        // One 8-bit level is 1 / 255 / 0.25 = 0.0157.
        val levels = worst * 255 * 0.25
        var inter = 0; var union = 0
        for (i in 0 until n) {
            val a = x[3 * n + i] > 0.5f
            val b = want[3 * n + i] > 0.5f
            if (a && b) inter++
            if (a || b) union++
        }
        val iou = inter.toDouble() / union
        println("mask input: RGB max ${"%.2f".format(levels)} levels, prior IoU ${"%.4f".format(iou)} ($union px)")
        assertTrue("RGB $levels levels", levels <= 2.01)
        assertTrue("prior IoU $iou", iou > 0.97)
    }

    @Test
    fun letterboxAndDetectorDecodeMatchTheCodec() {
        val (planes, k) = HandCrops.letterbox(picture)
        assertEquals(0.5, k, 1e-12)
        val (px, _, _) = png("det_letterbox.png")
        var worst = 0
        for (i in px.indices) {
            // The planes are B, G, R; the PNG's ARGB.
            worst = maxOf(worst, Math.abs(planes[0][i].toInt() - (px[i] and 255)))
            worst = maxOf(worst, Math.abs(planes[1][i].toInt() - ((px[i] shr 8) and 255)))
            worst = maxOf(worst, Math.abs(planes[2][i].toInt() - ((px[i] shr 16) and 255)))
        }
        println("letterbox: max 8-bit difference $worst")
        assertTrue("letterbox $worst", worst <= 1)
        val det = json("det_fixture.json")
        val cls = floats("det_cls.bin")
        val reg = floats("det_reg.bin")
        for (th in listOf("0.5", "0.05")) {
            val got = HandCrops.detDecode(cls, reg, det.getDouble("k"), th.toDouble())
            val want = det.getJSONArray("boxes_$th")
            val scores = det.getJSONArray("scores_$th")
            assertEquals("boxes at $th", want.length(), got.size)
            for (i in got.indices) {
                for (c in 0 until 4) assertEquals("box $i at $th", want.getJSONArray(i).getDouble(c), got[i][c], 0.01)
                assertEquals(scores.getDouble(i), got[i][4], 1e-4)
            }
        }
    }

    @Test
    fun simccDecodeAndHand3dMatchTheCodec() {
        val lm = json("lm_fixture.json")
        val (crop, _) = HandCrops.simcc(floats("lm_r2_simcc_x.bin"), floats("lm_r2_simcc_y.bin"))
        val mr = lm.getJSONArray("r2_M")
        val a = doubleArrayOf(mr.getJSONArray(0).getDouble(0), mr.getJSONArray(0).getDouble(2), mr.getJSONArray(1).getDouble(2))
        val pts = HandCrops.back(crop, 2, a)
        val want = lm.getJSONObject("r2").getJSONObject("int8")
        val wp = want.getJSONArray("image_pts")
        for (j in 0 until 21) for (c in 0 until 2) assertEquals("joint $j", wp.getJSONArray(j).getDouble(c), pts[j * 2 + c], 0.01)
        val depth = lm.getJSONObject("r2_raw_int8").getJSONArray("depth").let { d -> FloatArray(21) { (d.getDouble(it) / 10).toFloat() } }
        val w3 = HandCrops.hand3d(pts, depth, 490.0, 490.0, 320.0, 240.0)
        val h3 = want.getJSONArray("hand_3d")
        for (j in 0 until 21) for (c in 0 until 3) assertEquals("3D joint $j", h3.getJSONArray(j).getDouble(c), w3[j * 3 + c], 1e-3)
    }

    @Test
    fun mp2PointsGoBackThroughTheAffine() {
        val lm = json("lm_fixture.json").getJSONObject("mp2")
        val m = lm.getJSONArray("M")
        val a = doubleArrayOf(m.getJSONArray(0).getDouble(0), m.getJSONArray(0).getDouble(2), m.getJSONArray(1).getDouble(2))
        val o = lm.getJSONArray("out_landmarks")
        val raw = FloatArray(63) { o.getJSONArray(it / 3).getDouble(it % 3).toFloat() }
        val pts = HandCrops.back(raw, 3, a)
        val want = lm.getJSONArray("image_pts")
        for (j in 0 until 21) for (c in 0 until 2) assertEquals(want.getJSONArray(j).getDouble(c), pts[j * 2 + c], 0.01)
    }
}
