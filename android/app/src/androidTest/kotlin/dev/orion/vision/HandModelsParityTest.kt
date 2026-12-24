package dev.orion.vision

import android.graphics.BitmapFactory
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * The hand models in the APK, run by ONNX Runtime on the device (the x86_64 emulator has its CPU build), against the
 * Python reference outputs (tools/hand_models/export_fixtures.py): the pinch classifier over whole sequences through
 * PinchTrack, the two mask models, the detector and lm-mp2 on the Kotlin-built inputs. Prints the ms of each.
 *
 * adb shell am instrument -w -e class dev.orion.vision.HandModelsParityTest dev.orion.vision.test/androidx.test.runner.AndroidJUnitRunner
 */
@RunWith(AndroidJUnit4::class)
class HandModelsParityTest {
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val runtime = HandModelRuntime(inst.targetContext)

    private fun bytes(name: String) = inst.context.assets.open("handmodels/$name").use { it.readBytes() }
    private fun json(name: String) = JSONObject(String(bytes(name)))
    private fun arr(a: JSONArray) = DoubleArray(a.length()) { a.getDouble(it) }
    private fun floats(name: String): FloatArray {
        val b = ByteBuffer.wrap(bytes(name)).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
        return FloatArray(b.remaining()).also { b.get(it) }
    }

    private val picture: HandCrops.Picture by lazy {
        val opts = BitmapFactory.Options().apply { inScaled = false }
        val bmp = BitmapFactory.decodeByteArray(bytes("hand_640x480.png").let { it }, 0, bytes("hand_640x480.png").size, opts)
        val px = IntArray(bmp.width * bmp.height)
        bmp.getPixels(px, 0, bmp.width, 0, 0, bmp.width, bmp.height)
        HandCrops.Picture(px, bmp.width, bmp.height)
    }

    private fun kp(): DoubleArray {
        val a = json("mask_fixture.json").getJSONArray("kp")
        return DoubleArray(42) { a.getJSONArray(it / 2).getDouble(it % 2) }
    }

    private fun median(v: List<Double>) = v.sorted()[v.size / 2]

    @Test
    fun pinchClassifierMatchesOverWholeSequences() {
        val fx = json("pinch_fixture.json")
        val m = runtime.open("pinch_v2.onnx", 1)
        assertNotNull(m)
        val spec = JSONObject(inst.targetContext.assets.open("handmodels/pinch_v2.json").bufferedReader().readText())
        val mu = arr(spec.getJSONArray("mu")).map { it.toFloat() }.toFloatArray()
        val sd = arr(spec.getJSONArray("sd")).map { it.toFloat() }.toFloatArray()
        val cs = fx.getJSONArray("cases")
        var worst = 0.0
        var presses = 0
        val ms = ArrayList<Double>()
        for (ci in 0 until cs.length()) {
            val c = cs.getJSONObject(ci)
            val t = arr(c.getJSONArray("t"))
            val p2 = c.getJSONArray("P2"); val p3 = c.getJSONArray("P3")
            val want = arr(c.getJSONArray("p_v2"))
            val got = ArrayList<Double>()
            val track = PinchTrack(mu, sd, PinchHysteresis(spec.getDouble("on"), spec.getDouble("off"))) { rows, n ->
                val t0 = SystemClock.elapsedRealtimeNanos()
                val l = runtime.run(m!!, rows, longArrayOf(1, n.toLong(), 90))["logits"]!!
                ms.add((SystemClock.elapsedRealtimeNanos() - t0) / 1e6)
                FloatArray(n) { l[it * 2] }
            }
            var pressN = 0
            var gridBefore = 0
            val r = Resampler30()
            for (i in 0 until t.size) {
                val a2 = arr(p2.getJSONArray(i)); val a3 = arr(p3.getJSONArray(i))
                val newRows = r.push(Resampler30.Sample(t[i], a2, a3)).size
                track.push(t[i], a2, a3, 640.0, 480.0)
                if (newRows > 0) {
                    gridBefore += newRows
                    worst = maxOf(worst, Math.abs(track.p - want[gridBefore - 1]))
                    got.add(track.p)
                }
                if (track.pressedNow) pressN++
            }
            assertEquals("${c.getString("name")} presses", c.getJSONArray("press_v2").length(), pressN)
            presses += pressN
        }
        println("HANDS6 pinch-v2: max |p - reference| $worst over ${cs.length()} sequences, $presses presses as the reference, ${"%.3f".format(median(ms))} ms a run")
        assertTrue("p differs by $worst", worst < 1e-3)
    }

    @Test
    fun maskModelsMatch() {
        val (x, _) = HandCrops.maskInput(picture, kp(), 1.6)
        for ((tag, asset) in listOf("v2" to "mask_v2w8.onnx", "v1" to "mask_v1_int8.onnx")) {
            val m = runtime.open(asset, 2)
            assertNotNull(m)
            val want = floats("mask_logits_$tag.bin")
            val ms = ArrayList<Double>()
            var out = FloatArray(0)
            repeat(12) {
                val t0 = SystemClock.elapsedRealtimeNanos()
                out = runtime.run(m!!, x, longArrayOf(1, 4, 128, 128))["logits"]!!
                ms.add((SystemClock.elapsedRealtimeNanos() - t0) / 1e6)
            }
            var inter = 0; var union = 0; var worst = 0.0
            for (i in out.indices) {
                val a = out[i] > 0; val b = want[i] > 0
                if (a && b) inter++
                if (a || b) union++
                worst = maxOf(worst, Math.abs(out[i] - want[i]).toDouble())
            }
            val iou = inter.toDouble() / maxOf(union, 1)
            println("HANDS6 mask $tag: IoU with the reference ${"%.4f".format(iou)} ($union px), max logit difference ${"%.3f".format(worst)}, ${"%.2f".format(median(ms))} ms (2 threads)")
            assertTrue("mask $tag IoU $iou", iou > 0.97)
        }
    }

    @Test
    fun detectorMatches() {
        val m = runtime.open("det_r1.onnx", 2)
        assertNotNull(m)
        val (planes, k) = HandCrops.letterbox(picture)
        val x = HandCrops.detInput(planes)
        val ms = ArrayList<Double>()
        var o: Map<String, FloatArray> = emptyMap()
        repeat(8) {
            val t0 = SystemClock.elapsedRealtimeNanos()
            o = runtime.run(m!!, x, longArrayOf(1, 3, 320, 320))
            ms.add((SystemClock.elapsedRealtimeNanos() - t0) / 1e6)
        }
        val cls = floats("det_cls.bin")
        var worst = 0.0
        for (i in cls.indices) worst = maxOf(worst, Math.abs(o["cls"]!![i] - cls[i]).toDouble())
        val boxes = HandCrops.detDecode(o["cls"]!!, o["reg"]!!, k, 0.05)
        val want = json("det_fixture.json").getJSONArray("boxes_0.05")
        println("HANDS6 det-r1: max cls logit difference ${"%.4f".format(worst)}, ${boxes.size} boxes at 0.05 (reference ${want.length()}), ${"%.2f".format(median(ms))} ms (2 threads)")
        assertTrue(worst < 0.05)
        assertEquals(want.length(), boxes.size)
    }

    @Test
    fun lmMp2Matches() {
        val m = runtime.open("lm_mp2.onnx", 2)
        assertNotNull(m)
        val lm = json("lm_fixture.json")
        val c = arr(lm.getJSONArray("centre"))
        val a = HandCrops.affine(c[0], c[1], lm.getDouble("side"), 224)
        val x = HandCrops.mp2Input(picture, a)
        val ms = ArrayList<Double>()
        var o: Map<String, FloatArray> = emptyMap()
        repeat(8) {
            val t0 = SystemClock.elapsedRealtimeNanos()
            o = runtime.run(m!!, x, longArrayOf(1, 3, 224, 224))
            ms.add((SystemClock.elapsedRealtimeNanos() - t0) / 1e6)
        }
        val want = lm.getJSONObject("mp2").getJSONArray("out_landmarks")
        var worst = 0.0
        for (j in 0 until 21) for (k in 0 until 2) worst = maxOf(worst, Math.abs(o["landmarks"]!![j * 3 + k] - want.getJSONArray(j).getDouble(k)))
        val pres = o["presence"]!![0]
        println("HANDS6 lm-mp2: max point difference ${"%.3f".format(worst)} px of 224, presence $pres (reference ${lm.getJSONObject("mp2").getDouble("presence")}), ${"%.2f".format(median(ms))} ms (2 threads)")
        assertTrue(worst < 1.0)
    }

    @Test
    fun aMissingModelFallsBackWithAReason() {
        val why = StringBuilder()
        val m = runtime.open("no_such_model.onnx", 1, false, why)
        assertTrue(m == null)
        assertTrue(why.toString(), why.contains("not in this build"))
        // The NPU asked of the CPU build: refused with the reason, the CPU session used.
        val why2 = StringBuilder()
        val n = runtime.open("pinch_v2.onnx", 1, true, why2)
        assertNotNull(n)
        if (!runtime.qnnBuild) assertTrue(why2.toString(), why2.contains("no QNN runtime"))
        println("HANDS6 npu on this build: ${n!!.provider} ($why2)")
    }
}
