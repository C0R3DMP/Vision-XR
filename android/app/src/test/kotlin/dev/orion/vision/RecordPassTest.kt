package dev.orion.vision

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class RecordPassTest {
    private val geom = RecordGeometry(
        frameW = 297f, frameH = 167f, axisX = 148.5f, axisY = 83.5f,
        camRect = floatArrayOf(0f, -0.5f, 297f, 168f), interLensM = 0.064f, noseTan = 0.064f / 2 / 1.2f,
    )

    @Test
    fun worldShiftIsHalfTheLensDistanceAtTheDepth() {
        // f * (ipd / 2) / d: 203 * 0.032 / 1.2 = 5.41 px, right in the left eye.
        assertEquals(5.413f, geom.worldShiftPx(203f, 1.2f, true), 1e-3f)
        assertEquals(-5.413f, geom.worldShiftPx(203f, 1.2f, false), 1e-3f)
        // Twice as far, half the shift; no depth: the default 1.2 m.
        assertEquals(2.707f, geom.worldShiftPx(203f, 2.4f, true), 1e-3f)
        assertEquals(geom.worldShiftPx(203f, 1.2f, true), geom.worldShiftPx(203f, 0f, true), 1e-6f)
    }

    @Test
    fun hudShiftIsTheNoseShift() {
        // At the HUD plane the nose shift equals the world shift at that depth.
        assertEquals(geom.worldShiftPx(203f, 1.2f, true), geom.hudShiftPx(203f, true), 1e-4f)
        assertEquals(-geom.hudShiftPx(203f, true), geom.hudShiftPx(203f, false), 1e-6f)
    }

    @Test
    fun centreAndEyeMapsAreInverse() {
        val eyeAxis = 231.7f
        val shift = geom.worldShiftPx(203f, 1.2f, true)
        for (x in listOf(0f, 40f, 148.5f, 297f)) {
            val e = RecordGeometry.toEye(x, geom.axisX, eyeAxis, shift)
            assertEquals(x, RecordGeometry.fromEye(e, eyeAxis, geom.axisX, shift), 1e-4f)
        }
        // A window straight ahead (the centre's axis) is right of the left eye's axis by the shift.
        assertEquals(eyeAxis + shift, RecordGeometry.toEye(geom.axisX, geom.axisX, eyeAxis, shift), 1e-4f)
    }

    @Test
    fun pacerKeepsRealFramesAtMostTheRate() {
        val p = RecordPacer()
        p.fps = 60
        // A 120 Hz display: every second frame.
        var kept = 0
        for (i in 0 until 120) if (p.offer(1_000_000_000L + i * 8_333_333L)) kept++
        assertEquals(60, kept)
        // A 60 Hz display with jitter: all of them.
        p.reset()
        kept = 0
        var t = 0L
        for (i in 0 until 60) {
            t += 16_666_667L + (if (i % 2 == 0) 400_000L else -400_000L)
            if (p.offer(t)) kept++
        }
        assertEquals(60, kept)
        // At 30 fps on a 60 Hz display: every second.
        p.reset()
        p.fps = 30
        kept = 0
        for (i in 0 until 60) if (p.offer(i * 16_666_667L)) kept++
        assertEquals(30, kept)
    }

    @Test
    fun hudMagnificationZoomsTheBarAndWhateverIsOverIt() {
        // A toolbar 100 x 14 px centred at (150, 150), shown 1.25x.
        val bars = floatArrayOf(100f, 143f, 200f, 157f)
        val out = FloatArray(2)
        val k = 1.25f
        // A fingertip on a button at (180, 152): in the video it is drawn
        // where the zoomed button is, and the button's pixel under it is the
        // fingertip's own source, whatever layer it comes from.
        RecordGeometry.magnify(150f + (180f - 150f) * k, 150f + (152f - 150f) * k, bars, 1, k, 10f, out)
        assertEquals(180f, out[0], 1e-3f)
        assertEquals(152f, out[1], 1e-3f)
        // Far away: untouched.
        RecordGeometry.magnify(20f, 20f, bars, 1, k, 10f, out)
        assertEquals(20f, out[0], 1e-6f)
        assertEquals(20f, out[1], 1e-6f)
        // 1.0: the identity.
        RecordGeometry.magnify(180f, 152f, bars, 1, 1f, 10f, out)
        assertEquals(180f, out[0], 1e-6f)
        // Never folds: along x and y the source keeps increasing.
        for (row in listOf(140f, 150f, 160f, 170f)) {
            var last = -1e9f
            var x = 0f
            while (x < 300f) {
                RecordGeometry.magnify(x, row, bars, 1, 1.5f, 10f, out)
                assertTrue("x $x row $row", out[0] > last)
                last = out[0]
                x += 0.25f
            }
        }
        var last = -1e9f
        var y = 100f
        while (y < 200f) {
            RecordGeometry.magnify(150f, y, bars, 1, 1.5f, 10f, out)
            assertTrue("y $y", out[1] > last)
            last = out[1]
            y += 0.25f
        }
    }

    @Test
    fun hudBoxesGoToTheCentreFrameWithoutTheNoseShift() {
        val eyeAxisX = 231.7f
        val eyeAxisY = 205.5f
        val f = 203f
        val b = geom.hudBoxToFrame(floatArrayOf(200f, 300f, 260f, 320f), 0, eyeAxisX, eyeAxisY, f)
        val s = geom.hudShiftPx(f, true)
        assertEquals(geom.axisX + (200f - eyeAxisX - s), b[0], 1e-3f)
        assertEquals(geom.axisY + (300f - eyeAxisY), b[1], 1e-3f)
        assertEquals(60f, b[2] - b[0], 1e-3f)
        assertEquals(20f, b[3] - b[1], 1e-3f)
    }

    @Test
    fun framedBoxesSitInTheMargins() {
        val out = FloatArray(8)
        // A top bar near the top, 1.25x: its top at 3.5 percent of the height, centre kept.
        RecordGeometry.framedBox(floatArrayOf(120f, 20f, 180f, 30f), 0, 1.25f, 297f, 167f, out, 0)
        assertEquals(167f * RecordGeometry.FRAME_MARGIN, out[1], 1e-3f)
        assertEquals(150f, (out[0] + out[2]) / 2, 1e-3f)
        assertEquals(75f, out[2] - out[0], 1e-3f)
        // The toolbar near the bottom: its bottom as far above the frame's bottom.
        RecordGeometry.framedBox(floatArrayOf(10f, 120f, 70f, 140f), 0, 1.25f, 297f, 167f, out, 4)
        assertEquals(167f * (1 - RecordGeometry.FRAME_MARGIN), out[7], 1e-3f)
        // Kept inside the frame across.
        assertTrue(out[4] >= 167f * RecordGeometry.FRAME_MARGIN - 1e-3f)
    }

    @Test
    fun sharpGroupIsCopiedOneToOneOnWholeVideoPx() {
        // The toolbar group: 53.5 x 14.6 frame px shown 1.25 times at
        // 1920 / 312.1 video px a frame px: about 411 x 112 video px.
        val vid = 1920f / 312.109f
        val mag = floatArrayOf(130f, 140f, 183.5f, 154.6f)
        val dst = FloatArray(4)
        RecordGeometry.framedBox(mag, 0, 1.25f, 312.109f, 175.561f, dst, 0)
        val w0 = (mag[2] - mag[0]) * 1.25f * vid
        val h0 = (mag[3] - mag[1]) * 1.25f * vid
        // The strip's box, Flutter surface px, as Dart measured it.
        val sharp = floatArrayOf(1000.4f, 2400.2f, 1000.4f + w0 + 0.3f, 2400.2f + h0 - 0.2f)
        val sb = RecordGeometry.sharpBox(sharp, 0, mag, 0, 1.25f, vid)!!
        assertEquals(Math.floor((w0 + 0.3f + 0.5f).toDouble()).toFloat(), sb[2], 0f)
        val out = FloatArray(4)
        val before = dst.copyOf()
        RecordGeometry.snapDst(dst, 0, sb[2], sb[3], vid, 1080f, out, 0)
        // Whole video px, the lower group's bottom edge and centre kept.
        assertEquals(out[2], Math.round(out[2]).toFloat(), 0f)
        assertEquals(out[3], Math.round(out[3]).toFloat(), 0f)
        assertEquals(before[3] * vid, out[3] + sb[3], 1f)
        assertEquals((before[0] + before[2]) / 2 * vid, out[2] + sb[2] / 2, 1f)
        // The box holds exactly the strip's px: every video px of it reads one texel.
        assertEquals(sb[2], (dst[2] - dst[0]) * vid, 0.02f)
        // The cursor goes with the group at the strip's own scale (about k).
        assertEquals(1.25f, RecordGeometry.groupScale(mag, dst, 0, 0, 1f), 0.01f)
    }

    @Test
    fun sharpGroupFallsBackWhenTheStripDoesNotMatch() {
        val vid = 1920f / 312.109f
        val mag = floatArrayOf(130f, 140f, 183.5f, 154.6f)
        // None sent, or -1s.
        assertNull(RecordGeometry.sharpBox(null, 0, mag, 0, 1.25f, vid))
        assertNull(RecordGeometry.sharpBox(floatArrayOf(-1f, -1f, -1f, -1f), 0, mag, 0, 1.25f, vid))
        // Half the size (a stale layout at another HUD size): the filtered read.
        val w0 = (mag[2] - mag[0]) * 1.25f * vid
        val h0 = (mag[3] - mag[1]) * 1.25f * vid
        assertNull(RecordGeometry.sharpBox(floatArrayOf(0f, 2200f, w0 / 2, 2200f + h0 / 2), 0, mag, 0, 1.25f, vid))
        // "Phone hot" in the headset's pill widens the eye's box a little: still sharp.
        assertNotNull(RecordGeometry.sharpBox(floatArrayOf(0f, 2200f, w0 * 0.9f, 2200f + h0), 0, mag, 0, 1.25f, vid))
    }

}
