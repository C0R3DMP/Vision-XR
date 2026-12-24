package dev.orion.vision

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.ArrayDeque
import java.util.Random

/**
 * The recording's frame schedule: unit cases, then a soak of six simulated minutes
 * of a Live call warming from cool to critical, the display's frames and the
 * encoder's latency as the phone's session of 2026-11-18 showed them.
 */
class RecordScheduleTest {
    private val out = LongArray(8)

    @Test
    fun thirtyOnSixtyWritesEverySecondFrameAsNewPictures() {
        val s = RecordSchedule(30)
        var writes = 0
        for (i in 0 until 600) {
            val pts = 5_000_000L + i * 16_666_667L
            val n = s.plan(pts, 1, out)
            for (k in 0 until n) s.wrote(out[k], s.freshLast(pts, out, n) && k == n - 1)
            writes += n
        }
        // 10 s at 30 fps (the first slot rounds in: 301).
        assertTrue(writes in 300..301)
        assertEquals(writes.toLong(), s.fresh)
        assertEquals(0L, s.repeats)
    }

    /**
     * Whatever the vsync's phase against the grid, with 1 ms of jitter and a
     * period a hair off 60 Hz (my display reports 60.000004 Hz; vsync times
     * are on the recording's own clock): new pictures come from display frames one
     * slot apart (no 16.7 / 50 ms alternation), and nothing repeats when the
     * display skips nothing.
     */
    @Test
    fun newPicturesAreEvenWhateverTheVsyncPhase() {
        for (fps in listOf(30, 60)) {
            val slotMs = 1000.0 / fps
            var phaseUs = 0
            while (phaseUs < 16_667) {
                val rnd = Random(phaseUs.toLong())
                val s = RecordSchedule(fps)
                var prevFresh = -1L
                for (i in 0 until 1800) {
                    val pts = 1_000_000_000L + phaseUs * 1000L + (i * 16_666_900.0).toLong() + ((rnd.nextDouble() * 2 - 1) * 1_000_000).toLong()
                    val n = s.plan(pts, 1, out)
                    val fresh = s.freshLast(pts, out, n)
                    for (k in 0 until n) s.wrote(out[k], fresh && k == n - 1)
                    if (fresh) {
                        if (prevFresh >= 0) {
                            val d = (pts - prevFresh) / 1e6
                            assertTrue("$fps fps, phase ${phaseUs} us, frame $i: new pictures $d ms apart", Math.abs(d - slotMs) <= 3.0)
                        }
                        prevFresh = pts
                    }
                }
                assertEquals("$fps fps, phase $phaseUs us: repeats", 0L, s.repeats)
                assertEquals(0L, s.leftOut)
                phaseUs += 500
            }
        }
    }

    @Test
    fun aStallIsCaughtUpOverTheNextFramesNotInABurst() {
        val s = RecordSchedule(30)
        val slots = ArrayList<Long>()
        var maxPerFrame = 0
        var pts = 0L
        for (i in 0 until 200) {
            pts += if (i == 50) 300_000_000L else 16_666_667L
            val n = s.plan(pts, 1, out)
            maxPerFrame = maxOf(maxPerFrame, n)
            for (k in 0 until n) {
                slots.add(out[k])
                s.wrote(out[k], s.freshLast(pts, out, n) && k == n - 1)
            }
        }
        assertEquals((slots.first()..slots.last()).toList(), slots)
        assertTrue(maxPerFrame <= 2)
        assertEquals(0L, s.leftOut)
        // 300 ms at 30 fps: at most the 9 or 10 slots of the stall repeat the picture before it.
        assertTrue("${s.repeats} repeats", s.repeats in 1L..10L)
    }

    @Test
    fun nothingIsWrittenWhileTheEncoderIsFull() {
        val s = RecordSchedule(60)
        assertEquals(1, s.plan(0L, 0, out))
        s.wrote(out[0], true)
        assertEquals(0, s.plan(16_666_667L, 4, out))
        assertEquals(1L, s.deferred)
        // The owed slot is written later, before the new picture.
        val n = s.plan(33_333_333L, 1, out)
        assertEquals(2, n)
        assertEquals(1L, out[0])
        assertEquals(2L, out[1])
        assertTrue(s.freshLast(33_333_333L, out, n))
    }

    @Test
    fun onlyAFileASecondBehindGivesSlotsUp() {
        val s = RecordSchedule(30)
        s.plan(0L, 0, out)
        s.wrote(0, true)
        // The encoder full for 1.5 s.
        var pts = 0L
        repeat(90) {
            pts += 16_666_667L
            assertEquals(0, s.plan(pts, 4, out))
        }
        val n = s.plan(pts + 16_666_667L, 0, out)
        assertTrue(n > 0)
        // 45 slots owed, 30 kept (1 s), 15 given up.
        assertTrue(s.leftOut in 14L..16L)
        assertEquals(s.last + 1, out[0])
    }

    /** One run of the soak: what the file got and what it cost. */
    private class Soak(
        val slots: ArrayList<Long> = ArrayList(),
        var fresh: Int = 0,
        var writes: Int = 0,
        var draws: Int = 0,
        var maxPerFrame: Int = 0,
        var maxLagMs: Double = 0.0,
        var leftOut: Long = 0,
        var displayFrames: Int = 0,
        var worstFreshSecond: Int = Int.MAX_VALUE,
        var maxInFlight: Int = 0,
        val lowSeconds: ArrayList<String> = ArrayList(),
    )

    /**
     * Six minutes of a call: 60 s cool, 60 s moderate, 120 s severe, 120 s
     * critical. The display: 16.7 ms frames with jitter, longer frames and
     * stalls as the phone heats: by default as the compositor ran hot
     * without a recording (nc_fps 57 to 60 a second at critical, its worst
     * second 51: a long frame one time in ten, a 150 to 400 ms stall about
     * every 20 s); [harsh]: a long frame one in four and a stall every few
     * seconds, past anything the phone showed. The encoder: a hardware queue whose
     * latency grows from 25 to 75 ms with 150 ms spikes and whose own rate
     * falls to 70 fps when hot (13,823 frames in 236 s = 58.6/s on the hot
     * phone at 60 fps, queue 45 to 75 ms).
     */
    private fun soak(fps: Int, seed: Long, harsh: Boolean = false): Soak {
        val rnd = Random(seed)
        val s = RecordSchedule(fps)
        val r = Soak()
        val encodedAt = ArrayDeque<Long>()
        var encFreeNs = 0L
        var pts = 0L
        var second = 0L
        var freshThisSecond = 0
        var stallSeconds = HashSet<Long>()
        while (pts < 360_000_000_000L) {
            val t = pts / 1_000_000_000L
            val phase = when {
                t < 60 -> 0
                t < 120 -> 1
                t < 240 -> 2
                else -> 3
            }
            // The display's next frame.
            var dt = 16_666_667L + (rnd.nextGaussian() * 600_000).toLong()
            val longFrame = (if (harsh) doubleArrayOf(0.01, 0.05, 0.15, 0.25) else doubleArrayOf(0.01, 0.03, 0.06, 0.10))[phase]
            if (rnd.nextDouble() < longFrame) dt += 16_666_667L * (1 + rnd.nextInt(2))
            val stall = (if (harsh) doubleArrayOf(0.0, 0.0005, 0.002, 0.003) else doubleArrayOf(0.0, 0.0002, 0.0005, 0.001))[phase]
            if (rnd.nextDouble() < stall) {
                dt += 150_000_000L + rnd.nextInt(250) * 1_000_000L
                for (k in 0..2) stallSeconds.add(t + k)
            }
            pts += dt
            r.displayFrames++
            // The encoder's output up to now.
            while (encodedAt.isNotEmpty() && encodedAt.peekFirst() <= pts) encodedAt.pollFirst()
            val inFlight = encodedAt.size
            r.maxLagMs = maxOf(r.maxLagMs, s.lagMs(pts))
            val n = s.plan(pts, inFlight, out)
            r.maxPerFrame = maxOf(r.maxPerFrame, n)
            val fresh = s.freshLast(pts, out, n)
            for (k in 0 until n) {
                val isFresh = fresh && k == n - 1 || r.writes == 0
                s.wrote(out[k], isFresh)
                r.slots.add(out[k])
                r.writes++
                if (isFresh) {
                    r.fresh++
                    r.draws++
                    freshThisSecond++
                }
                // Into the encoder: done after its latency, one at a time at its rate.
                val latency = longArrayOf(25, 40, 60, 75)[phase] * 1_000_000L + (if (rnd.nextDouble() < 0.01) 150_000_000L else 0L)
                val service = 1_000_000_000L / intArrayOf(240, 120, 90, 70)[phase]
                encFreeNs = maxOf(encFreeNs, pts) + service
                encodedAt.addLast(maxOf(pts + latency, encFreeNs))
            }
            r.maxInFlight = maxOf(r.maxInFlight, encodedAt.size)
            if (t != second) {
                if (second > 2 && second !in stallSeconds) r.worstFreshSecond = minOf(r.worstFreshSecond, freshThisSecond)
                if (freshThisSecond < 20) r.lowSeconds.add("$second:$freshThisSecond${if (second in stallSeconds) "s" else ""}")
                freshThisSecond = 0
                second = t
            }
        }
        r.leftOut = s.leftOut
        return r
    }

    @Test
    fun soakAtThirtyHoldsAConstantFileWithNothingLeftOut() {
        for (seed in listOf(1L, 2L, 3L)) {
            val r = soak(30, seed)
            // Every slot from the first to the last, once, in order: a constant 30 fps file.
            assertEquals("seed $seed", (r.slots.first()..r.slots.last()).toList(), r.slots)
            assertEquals("seed $seed: slots given up", 0L, r.leftOut)
            assertTrue("seed $seed: ${r.maxPerFrame} writes in one frame", r.maxPerFrame <= 2)
            assertTrue("seed $seed: in flight ${r.maxInFlight}", r.maxInFlight <= 4)
            // Behind real time at most a stall's length plus a few frames.
            assertTrue("seed $seed: lag ${r.maxLagMs} ms", r.maxLagMs < 1000.0)
            // New pictures: every slot the display drew a frame for. The
            // critical phase here has a long display frame (33 to 50 ms) one
            // time in four, far more than the phone's compositor showed hot
            // without a recording (nc_fps 58 to 60), and each one repeats a
            // slot; still 90 percent of the file is new pictures, and at most
            // 2 percent of the seconds away from a stall (the catch-up after
            // one included) have fewer than 20 of 30.
            assertTrue("seed $seed: fresh ${r.fresh} of ${r.writes}", r.fresh >= r.writes * 0.9)
            val lowCalm = r.lowSeconds.count { !it.endsWith("s") }
            assertTrue("seed $seed: $lowCalm seconds without a stall under 20 new pictures: ${r.lowSeconds}", lowCalm <= 7)
            println("soak 30 fps seed $seed: ${r.writes} frames (${r.slots.size} slots, 360 s), ${r.fresh} new pictures, ${r.writes - r.fresh} repeats, " +
                "${r.leftOut} left out, worst second ${r.worstFreshSecond} new, max lag ${"%.0f".format(r.maxLagMs)} ms, max ${r.maxPerFrame} writes a frame, " +
                "record passes drawn ${r.draws} for ${r.displayFrames} display frames")
        }
    }

    @Test
    fun harshSoakAtThirtyStillLeavesNothingOut() {
        val r = soak(30, 1, harsh = true)
        assertEquals((r.slots.first()..r.slots.last()).toList(), r.slots)
        assertEquals(0L, r.leftOut)
        assertTrue(r.maxPerFrame <= 2)
        println("harsh soak 30 fps: ${r.writes} frames, ${r.fresh} new pictures, ${r.writes - r.fresh} repeats, ${r.leftOut} left out, " +
            "max lag ${"%.0f".format(r.maxLagMs)} ms, record passes drawn ${r.draws} for ${r.displayFrames} display frames")
    }

    @Test
    fun soakAtSixtyStaysOnItsGrid() {
        val r = soak(60, 7)
        // Slots in order, never twice (a given-up slot is a gap, counted).
        assertTrue(r.slots.zipWithNext { a, b -> b > a }.all { it })
        // Every slot written or given up (the count may include slots given up after the last write).
        assertTrue(r.slots.size + r.leftOut >= r.slots.last() - r.slots.first() + 1)
        assertTrue(r.maxPerFrame <= 2)
        println("soak 60 fps: ${r.writes} frames, ${r.fresh} new pictures, ${r.writes - r.fresh} repeats, ${r.leftOut} left out, " +
            "max lag ${"%.0f".format(r.maxLagMs)} ms, record passes drawn ${r.draws} for ${r.displayFrames} display frames")
    }

    /**
     * The rule of PR 84 (RecordGrid + RecordRate, before this change) on the
     * same six minutes, for the comparison in the docs: every skipped slot
     * filled in the same display frame (up to an encoder backlog of six),
     * a frame left out at a backlog over three, the file at 60 whatever the
     * picture rate.
     */
    @Test
    fun theOldRuleOnTheSameSoakForTheRecord() {
        for (harsh in listOf(false, true)) oldRule(harsh)
    }

    private fun oldRule(harsh: Boolean) {
        val rnd = Random(1)
        var last = -1L
        var pts = 0L
        var writes = 0
        var draws = 0
        var leftOut = 0
        var maxPerFrame = 0
        var frames = 0
        val encodedAt = ArrayDeque<Long>()
        var encFreeNs = 0L
        var relief = false
        var lastDrawn = -10L
        while (pts < 360_000_000_000L) {
            val t = pts / 1_000_000_000L
            val phase = when { t < 60 -> 0; t < 120 -> 1; t < 240 -> 2; else -> 3 }
            var dt = 16_666_667L + (rnd.nextGaussian() * 600_000).toLong()
            val longFrame = (if (harsh) doubleArrayOf(0.01, 0.05, 0.15, 0.25) else doubleArrayOf(0.01, 0.03, 0.06, 0.10))[phase]
            if (rnd.nextDouble() < longFrame) dt += 16_666_667L * (1 + rnd.nextInt(2))
            val stall = (if (harsh) doubleArrayOf(0.0, 0.0005, 0.002, 0.003) else doubleArrayOf(0.0, 0.0002, 0.0005, 0.001))[phase]
            if (rnd.nextDouble() < stall) dt += 150_000_000L + rnd.nextInt(250) * 1_000_000L
            pts += dt
            frames++
            if (phase >= 2) relief = true
            while (encodedAt.isNotEmpty() && encodedAt.peekFirst() <= pts) encodedAt.pollFirst()
            val slot = Math.round(pts * 60.0 / 1e9)
            if (slot <= last) continue
            if (encodedAt.size > 3) {
                leftOut++
                continue
            }
            val from = if (last < 0) slot else maxOf(last + 1, slot - 30)
            var n = 0
            fun submit() {
                val latency = longArrayOf(25, 40, 60, 75)[phase] * 1_000_000L
                encFreeNs = maxOf(encFreeNs, pts) + 1_000_000_000L / intArrayOf(240, 120, 90, 70)[phase]
                encodedAt.addLast(maxOf(pts + latency, encFreeNs))
                writes++
                n++
            }
            for (s in from until slot) {
                if (encodedAt.size > 6) break
                submit()
            }
            if (!relief || slot - lastDrawn >= 2) {
                draws++
                lastDrawn = slot
            }
            submit()
            last = slot
            maxPerFrame = maxOf(maxPerFrame, n)
        }
        println("old rule (PR 84) on the ${if (harsh) "harsh " else ""}soak: $writes frames into the encoder, $draws new pictures, ${writes - draws} repeats, $leftOut display frames left out, max $maxPerFrame writes a frame, $frames display frames")
        assertTrue(maxPerFrame > 2)
    }
}
