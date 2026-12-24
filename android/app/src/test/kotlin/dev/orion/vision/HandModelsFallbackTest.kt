package dev.orion.vision

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

/**
 * HandModels' frame path with fake models: a model that throws, one that runs past the
 * deadline, a busy worker, a stage over its budget, and the close-hand finder's seed followed until MediaPipe takes
 * the hand. Every failure must post MediaPipe's own result once and name the stage that fell back.
 */
class HandModelsFallbackTest {
    private class Fake(val f: (FloatArray, LongArray) -> Map<String, FloatArray>) : HandModels.Runner {
        val calls = AtomicInteger()
        override val provider = "cpu"
        override fun run(input: FloatArray, shape: LongArray): Map<String, FloatArray> { calls.incrementAndGet(); return f(input, shape) }
        override fun close() {}
    }

    private val geo = doubleArrayOf(640.0, 480.0, 0.0, 0.0, 1.0)

    /** A hand of 21 points around (cx, cy) px, as MediaPipe's map (normalised to the 640 x 480 input). */
    private fun mpHand(cx: Double = 320.0, cy: Double = 240.0): Map<String, Any> {
        val lm = DoubleArray(63)
        for (j in 0 until 21) {
            lm[j * 3] = (cx + 60 * Math.cos(j * 0.3)) / 640
            lm[j * 3 + 1] = (cy + 80 * Math.sin(j * 0.3)) / 480
        }
        return hashMapOf("landmarks" to lm, "world" to DoubleArray(63) { it * 0.001 }, "hand" to "Right", "score" to 0.95)
    }

    /** lm-mp2's outputs: a hand filling the middle of its 224 crop, presence [presence]. */
    private fun lmOut(presence: Float) = mapOf(
        "landmarks" to FloatArray(63) { i -> if (i % 3 == 2) 0f else 112f + 40f * Math.cos(i * 0.7).toFloat() },
        "presence" to floatArrayOf(presence), "handedness" to floatArrayOf(0.8f), "world" to FloatArray(63),
    )

    private class Posted {
        val n = AtomicInteger()
        @Volatile var payload: HashMap<String, Any?>? = null
        fun post(p: HashMap<String, Any?>, @Suppress("UNUSED_PARAMETER") v: List<FloatArray>) { n.incrementAndGet(); payload = p }
    }

    private fun job(m: HandModels, hands: List<Map<String, Any>>, posted: Posted, t: Long = 0) = HandModels.Job(
        hands, geo, null, t, HandCrops.Picture(IntArray(640 * 480), 640, 480), hashMapOf("hands" to hands), posted::post,
        hands.map { HandFeed.toView(it["landmarks"] as DoubleArray, geo, null) },
    )

    @Suppress("UNCHECKED_CAST")
    private fun hands(p: Posted) = p.payload!!["hands"] as List<Map<String, Any>>

    private fun fallbacks(m: HandModels) = m.stats()["fallbacks"] as Map<*, *>

    @Test
    fun aModelThatThrowsFallsBackAndMediaPipesResultGoesOut() {
        val lm = Fake { _, _ -> error("boom") }
        val m = HandModels(null, null, opener = { asset, _, _, _ -> if (asset == "lm_mp2.onnx") lm else null })
        m.configure(mapOf("landmarks" to "mp_ft_cpu"))
        val hand = mpHand()
        val p = Posted()
        m.process(job(m, listOf(hand), p))
        assertEquals(1, p.n.get())
        assertSame("MediaPipe's own points", hand["landmarks"], hands(p)[0]["landmarks"])
        assertTrue(fallbacks(m).toString(), (fallbacks(m)["landmarks"] as String).contains("boom"))
        // The stage stays on the current path: the model is not asked again.
        m.process(job(m, listOf(hand), Posted()))
        assertEquals(1, lm.calls.get())
        // Turning the switch again clears it.
        m.configure(mapOf("landmarks" to "mediapipe"))
        m.configure(mapOf("landmarks" to "mp_ft_cpu"))
        assertFalse(fallbacks(m).containsKey("landmarks"))
    }

    @Test
    fun aMissingModelFallsBackWithItsReason() {
        val m = HandModels(null, null, opener = { asset, _, _, why -> why.append("$asset not in this build; "); null })
        m.configure(mapOf("landmarks" to "mp_ft_cpu", "mask" to "unet"))
        val p = Posted()
        m.process(job(m, listOf(mpHand()), p))
        assertEquals(1, p.n.get())
        assertTrue(fallbacks(m).toString(), (fallbacks(m)["landmarks"] as String).contains("lm_mp2.onnx not in this build"))
        assertTrue(fallbacks(m).toString(), (fallbacks(m)["mask"] as String).contains("mask_v2w8.onnx not in this build"))
    }

    @Test
    fun aSlowModelMissesTheDeadlineAndTheResultIsPostedOnce() {
        val lm = Fake { _, _ -> Thread.sleep(250); lmOut(0.9f) }
        val m = HandModels(null, null, opener = { _, _, _, _ -> lm }, nanos = System::nanoTime)
        m.configure(mapOf("landmarks" to "mp_ft_cpu", "deadlineMs" to 40))
        val p = Posted()
        val hand = mpHand()
        val payload = hashMapOf<String, Any?>("hands" to listOf(hand))
        assertTrue(m.submitPixels(listOf(hand), geo, null, 0, 640, 480, payload, listOf(FloatArray(42)), p::post) {})
        // A second frame while the worker is busy: not taken, MediaPipe's own goes out.
        assertFalse(m.submitPixels(listOf(hand), geo, null, 0, 640, 480, hashMapOf(), emptyList(), Posted()::post) {})
        Thread.sleep(150)
        assertEquals("posted by the deadline", 1, p.n.get())
        assertSame(hand["landmarks"], hands(p)[0]["landmarks"])
        Thread.sleep(300)
        assertEquals("not posted again by the worker", 1, p.n.get())
        assertEquals(1L, m.stats()["timeouts"])
        assertEquals(1L, m.stats()["skipped"])
        m.dispose()
    }

    @Test
    fun aStageOverItsBudgetFallsBack() {
        val clock = AtomicLong(0)
        val lm = Fake { _, _ -> clock.addAndGet(60_000_000L); lmOut(0.9f) }
        val m = HandModels(null, null, opener = { _, _, _, _ -> lm }, nanos = { clock.get() })
        m.configure(mapOf("landmarks" to "mp_ft_cpu"))
        repeat(29) {
            m.process(job(m, listOf(mpHand()), Posted()))
            clock.addAndGet(33_000_000L)
        }
        assertFalse(fallbacks(m).containsKey("landmarks"))
        val p = Posted()
        m.process(job(m, listOf(mpHand()), p))
        assertTrue(fallbacks(m).toString(), (fallbacks(m)["landmarks"] as String).contains("budget"))
        // The frame was still the model's (the budget is judged after it).
        assertEquals("lm_mp2", hands(p)[0]["src"])
        val q = Posted()
        m.process(job(m, listOf(mpHand()), q))
        assertEquals("mediapipe", hands(q)[0]["src"])
    }

    @Test
    fun theFindersSeedStartsAHandThatMediaPipeTakesOver() {
        val clock = AtomicLong(1_000_000_000L)
        // det-r1: one box over 0.5, at the 8 px grid point (160, 120) of the letterbox, 40 px on each side.
        val det = Fake { _, _ ->
            val cls = FloatArray(2100) { -10f }
            val reg = FloatArray(2100 * 4)
            val i = 15 * 40 + 20
            cls[i] = 5f
            for (k in 0 until 4) reg[i * 4 + k] = 40f
            mapOf("cls" to cls, "reg" to reg)
        }
        val lm = Fake { _, _ -> lmOut(0.9f) }
        val m = HandModels(null, null, opener = { asset, _, _, _ -> if (asset == "det_r1.onnx") det else if (asset == "lm_mp2.onnx") lm else null }, nanos = { clock.get() })
        m.configure(mapOf("detector" to "palm_then_det"))
        var p = Posted()
        // No hand for 3 frames: the finder runs after the third.
        repeat(3) {
            p = Posted()
            m.process(job(m, emptyList(), p))
            clock.addAndGet(100_000_000L)
            assertTrue(hands(p).isEmpty())
        }
        assertEquals(1, det.calls.get())
        assertEquals(1L, m.stats()["detHits"])
        // The next frame: the seed's region through lm-mp2, a hand from the finder.
        p = Posted()
        m.process(job(m, emptyList(), p))
        clock.addAndGet(33_000_000L)
        assertEquals(1, hands(p).size)
        assertEquals("det", hands(p)[0]["src"])
        assertEquals(1L, m.stats()["acqDet"])
        val pts = hands(p)[0]["landmarks"] as DoubleArray
        // Its points lie in the box (240, 160) to (400, 320) of the picture.
        val cx = (0 until 21).map { pts[it * 3] * 640 }.average()
        assertTrue("centre x $cx", cx in 240.0..400.0)
        // Followed by the model while MediaPipe has nothing.
        p = Posted()
        m.process(job(m, emptyList(), p))
        assertEquals("det", hands(p)[0]["src"])
        // MediaPipe finds it: MediaPipe's own hand, the model's track ends.
        p = Posted()
        val mp = mpHand(cx, 240.0)
        m.process(job(m, listOf(mp), p))
        assertEquals(1, hands(p).size)
        assertSame(mp["landmarks"], hands(p)[0]["landmarks"])
        assertEquals(1L, m.stats()["acqPalm"])
        // The finder never runs while a hand is tracked.
        repeat(5) { m.process(job(m, listOf(mp), Posted())); clock.addAndGet(300_000_000L) }
        assertEquals(1, det.calls.get())
    }

    @Test
    fun aLowPresenceKeepsMediaPipesPoints() {
        val lm = Fake { _, _ -> lmOut(0.1f) }
        val m = HandModels(null, null, opener = { _, _, _, _ -> lm })
        m.configure(mapOf("landmarks" to "mp_ft_cpu"))
        val hand = mpHand()
        val p = Posted()
        m.process(job(m, listOf(hand), p))
        assertSame(hand["landmarks"], hands(p)[0]["landmarks"])
        assertEquals(1L, m.stats()["lmRejected"])
        assertNotNull(m.stats()["lmMs"])
    }

    @Test
    fun theNpuChoiceInTheCpuBuildRunsLmMp2() {
        val lm = Fake { _, _ -> lmOut(0.9f) }
        val m = HandModels(null, null, opener = { asset, _, _, _ -> if (asset == "lm_mp2.onnx") lm else null })
        m.configure(mapOf("landmarks" to "rtm_npu"))
        val p = Posted()
        m.process(job(m, listOf(mpHand()), p))
        assertEquals(if (BuildConfig.ORION_QNN) "lm_r2" else "lm_mp2", hands(p)[0]["src"])
        assertEquals("lm-mp2", m.stats()["lmModel"])
    }
}
