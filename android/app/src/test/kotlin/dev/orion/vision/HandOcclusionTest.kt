package dev.orion.vision

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The hand mask's tracking on the compositor's thread (HandOcclusion.prepare):
 * a hand sweeping across the view at 30 to 120 degrees a second, its frames
 * at 7 and 14 Hz and the camera frame shown 60 ms newer than the hand frame;
 * one track all along, the points carried to the camera frame's capture, then
 * the fade when the hand is lost. No head rotation history (none in a JVM
 * test): the world is the head here.
 */
class HandOcclusionTest {
    // A pinhole: uv (0..1) over a 90 degree view, tangent = 2u - 1.
    private val map = HandOcclusion.Map(500f, 500f, 500f, 0f, 0f, 1000f, 1000f)

    /** 21 points of an open hand around (cu, cv), about 0.12 of the view tall. */
    private fun hand(cu: Float, cv: Float): FloatArray {
        val out = FloatArray(42)
        for (i in 0 until 21) {
            val a = i * 0.29f
            val r = if (i == 0) 0f else 0.02f + 0.004f * (i % 5)
            out[i * 2] = cu + r * Math.cos(a.toDouble()).toFloat()
            out[i * 2 + 1] = cv + 0.05f - (if (i == 0) 0f else 0.06f) + r * Math.sin(a.toDouble()).toFloat()
        }
        return out
    }

    /** The u of a hand at angle [deg] right of straight ahead. */
    private fun uAt(deg: Double) = ((Math.tan(Math.toRadians(deg)) + 1) / 2).toFloat()

    @Test
    fun aSweepingHandIsOneTrackCarriedToTheCameraFrame() {
        for (hz in intArrayOf(7, 14)) {
            for (speed in doubleArrayOf(30.0, 60.0, 120.0)) {
                val occ = HandOcclusion()
                val period = 1_000_000_000L / hz
                var t = 10_000_000_000L
                var worst = 0f
                for (k in 0 until 2 * hz) {
                    val deg = -20 + speed * k / hz
                    if (deg > 25) break
                    HandFeed.post(t, listOf(hand(uAt(deg), 0.5f)), t + 30_000_000L)
                    val cam = t + 60_000_000L
                    occ.prepare(cam, map, 1, 1.0, t + 70_000_000L)
                    assertEquals("$hz Hz, $speed deg/s, frame $k: one hand", 1, occ.active)
                    if (k >= 2) {
                        // Where the wrist truly is at the camera frame's capture.
                        val truth = uAt(deg + speed * 0.060)
                        val err = Math.abs(occ.uP[0] - truth)
                        worst = maxOf(worst, err)
                    }
                    t += period
                }
                // Within half a percent of the view (4.5 px of a 900 px eye) at a
                // constant speed after two frames; within one percent for the
                // fastest sweep (17 degrees between two frames at 7 Hz).
                val limit = if (speed > 100) 0.010f else 0.005f
                println("hand mask carry: $hz Hz, $speed deg/s: worst ${"%.4f".format(worst)} of the view")
                assertTrue("$hz Hz, $speed deg/s: carried within ${worst}", worst < limit)
            }
        }
    }

    @Test
    fun aLostHandFadesOutIn150Ms() {
        val occ = HandOcclusion()
        val t = 20_000_000_000L
        HandFeed.post(t, listOf(hand(0.5f, 0.5f)), t + 30_000_000L)
        occ.prepare(t + 60_000_000L, map, 1, 1.0, t + 70_000_000L)
        assertEquals(1, occ.active)
        assertEquals(1f, occ.uK[1], 1e-6f)
        // The feed goes quiet: the display frames go on at 60 Hz; 400 ms
        // after the last hand frame arrived the hand is lost, then fades.
        var now = t + 70_000_000L
        while (now + 16_666_667L < t + 30_000_000L + 400_000_000L) {
            now += 16_666_667L
            occ.prepare(t + 60_000_000L, map, 1, 1.0, now)
            assertEquals("held while the feed is only late", 1f, occ.uK[1], 1e-6f)
        }
        val alphas = ArrayList<Float>()
        for (i in 0 until 12) {
            now += 16_666_667L
            occ.prepare(t + 60_000_000L, map, 1, 1.0, now)
            alphas.add(if (occ.active > 0) occ.uK[1] else 0f)
        }
        assertTrue("fading: $alphas", alphas[2] in 0.05f..0.95f)
        for (i in 1 until alphas.size) assertTrue("never back up: $alphas", alphas[i] <= alphas[i - 1] + 1e-6f)
        assertEquals("gone after 150 ms: $alphas", 0, occ.active)
    }

    @Test
    fun aHandInAFrameOfItsOwnStaysOneTrackWhenItJumps() {
        // Two frames 250 ms apart with the hand 0.25 of the view away (a fast
        // swipe at 7 Hz with a dropped frame): still the same track.
        val occ = HandOcclusion()
        val t = 30_000_000_000L
        HandFeed.post(t, listOf(hand(0.30f, 0.5f)), t + 30_000_000L)
        occ.prepare(t + 60_000_000L, map, 1, 1.0, t + 70_000_000L)
        HandFeed.post(t + 250_000_000L, listOf(hand(0.55f, 0.5f)), t + 280_000_000L)
        occ.prepare(t + 310_000_000L, map, 1, 1.0, t + 320_000_000L)
        assertEquals("one track, not a new one and a ghost", 1, occ.active)
    }

    /**
     * The mask pass's work: the hand's box holds
     * every landmark and the forearm's end grown by the widest radius and
     * the dilation, and no more than that (it used to add 1.3 palm lengths
     * on every side for the forearm); the scissor covers it in the mask
     * texture with a texel to spare.
     */
    @Test
    fun theBoxIsTightAndTheScissorCoversIt() {
        val occ = HandOcclusion()
        val t = 40_000_000_000L
        val pts = hand(0.5f, 0.5f)
        HandFeed.post(t, listOf(pts), t + 30_000_000L)
        occ.prepare(t + 30_000_000L, map, 1, 1.0, t + 40_000_000L)
        assertEquals(1, occ.active)
        val q = occ.uP
        var minX = 9f; var maxX = -9f; var minY = 9f; var maxY = -9f
        for (i in 0 until 21) {
            minX = minOf(minX, q[i * 2]); maxX = maxOf(maxX, q[i * 2]); minY = minOf(minY, q[i * 2 + 1]); maxY = maxOf(maxY, q[i * 2 + 1])
        }
        val L = HandColour.palmLength(q.copyOf(42))
        val tun = occ.tun
        val grow = (0.36f * tun.width + tun.dilation) * L
        val b = occ.uBox
        // Every landmark inside with the full grow on each side.
        assertTrue(b[0] <= minX - grow + 1e-5f && b[1] <= minY - grow + 1e-5f && b[2] >= maxX + grow - 1e-5f && b[3] >= maxY + grow - 1e-5f)
        // At most the forearm (1.2 palm lengths) beyond that on any side, not the old 1.3 L everywhere.
        val area = (b[2] - b[0]) * (b[3] - b[1])
        val oldGrow = (0.30f * tun.width + tun.dilation) * L + 1.3f * L
        val old = (maxX - minX + 2 * oldGrow) * (maxY - minY + 2 * oldGrow)
        println("hand box: ${"%.4f".format(area)} of q against ${"%.4f".format(old)} before")
        assertTrue("tighter than before: $area against $old", area < 0.6f * old)
        val uv = FloatArray(4)
        HandOcclusion.unionBoxUv(b, 1, 1f, uv)
        val r = HandOcclusion.scissorPx(uv, 480, 270)
        assertTrue(r[0] <= Math.floor(uv[0] * 480.0) && r[1] <= Math.floor(uv[1] * 270.0))
        assertTrue(r[0] + r[2] >= Math.ceil(uv[2] * 480.0) && r[1] + r[3] >= Math.ceil(uv[3] * 270.0))
        assertTrue("a part of the texture, not all of it", r[2] * r[3] < 480 * 270)
        // No hand: an empty box and nothing shaded.
        HandOcclusion.unionBoxUv(b, 0, 1f, uv)
        assertEquals(-1f, uv[0], 0f)
        assertEquals(0, HandOcclusion.scissorPx(uv, 480, 270)[2])
    }

    /** The mask is redrawn only when its inputs change: a new hand frame moves the version, display frames without one do not. */
    @Test
    fun theVersionMovesOnlyWithNewHandFrames() {
        val occ = HandOcclusion()
        val t = 50_000_000_000L
        HandFeed.post(t, listOf(hand(0.5f, 0.5f)), t + 30_000_000L)
        occ.prepare(t + 30_000_000L, map, 1, 1.0, t + 40_000_000L)
        val v0 = occ.version
        for (k in 1..5) occ.prepare(t + 30_000_000L, map, 1, 1.0, t + 40_000_000L + k * 16_666_667L)
        assertEquals("display frames alone", v0, occ.version)
        HandFeed.post(t + 70_000_000L, listOf(hand(0.52f, 0.5f)), t + 100_000_000L)
        occ.prepare(t + 30_000_000L, map, 1, 1.0, t + 130_000_000L)
        assertTrue("a new hand frame", occ.version > v0)
    }
}
