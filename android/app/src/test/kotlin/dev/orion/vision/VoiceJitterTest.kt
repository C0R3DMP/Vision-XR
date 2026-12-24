package dev.orion.vision

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.random.Random

/**
 * VoiceJitter against chunk schedules shaped like the Fish stream, with a
 * model of the AudioTrack (300 ms buffer, plays in real time once started).
 * The "old" policy is the same buffer with no pre-roll and no growth, which
 * is what the module did before 2026-11-18: start at the first byte, write
 * whatever came.
 */
class VoiceJitterTest {
    private val rate = 44100
    private val frame = 2
    private val bytesPerMs = rate * frame / 1000.0

    /** One chunk: when it arrives (ms after the request) and how many bytes. */
    data class Chunk(val atMs: Long, val bytes: Int)

    data class Result(val stalls: Int, val stallMs: Long, val firstByteMs: Long, val startMs: Long, val endMs: Long, val audioMs: Long)

    /**
     * Steps 1 ms at a time: chunks arrive on schedule, the writer asks the
     * policy and writes while the modelled track has room, the track plays.
     */
    private fun simulate(chunks: List<Chunk>, jitter: VoiceJitter): Result {
        val trackCapMs = 300.0
        var trackMs = 0.0
        var i = 0
        var t = 0L
        var stallMs = 0L
        var stalls = 0
        var inStall = false
        var started = false
        var startMs = -1L
        val lastAt = chunks.last().atMs
        val total = chunks.sumOf { it.bytes } / bytesPerMs
        var playedMs = 0.0
        while (t < 120_000) {
            while (i < chunks.size && chunks[i].atMs <= t) {
                jitter.add(ByteArray(chunks[i].bytes), t)
                i++
            }
            if (i == chunks.size && t >= lastAt) jitter.end(t)
            // The writer: write blocks while the track has room.
            var guard = 0
            while (trackMs < trackCapMs && guard++ < 100) {
                val s = jitter.next(t, trackMs.toLong())
                if (s is VoiceJitter.Step.Write) {
                    if (!started) {
                        started = true
                        startMs = t
                    }
                    trackMs += s.length / bytesPerMs
                } else {
                    break
                }
            }
            // The track plays 1 ms.
            if (started) {
                if (trackMs >= 1.0) {
                    trackMs -= 1.0
                    playedMs += 1.0
                    if (inStall) inStall = false
                } else if (playedMs + trackMs < total - 1) {
                    if (!inStall) {
                        stalls++
                        inStall = true
                    }
                    stallMs++
                    playedMs += trackMs
                    trackMs = 0.0
                } else {
                    playedMs += trackMs
                    trackMs = 0.0
                    if (jitter.ended) break
                }
            }
            t++
        }
        return Result(stalls, stallMs, chunks.first().atMs, startMs, t, total.toLong())
    }

    private fun old() = VoiceJitter(rate, frame, expectedMs = 0, minPrerollMs = 0, growMs = 0)

    private fun new(expectedMs: Int) = VoiceJitter(rate, frame, expectedMs = expectedMs)

    /** A stream of [audioMs] of audio delivered at [speed] x real time in [chunkBytes] chunks after [firstMs], with random jitter. */
    private fun stream(audioMs: Int, speed: Double, firstMs: Long, chunkBytes: Int, jitterMs: Int, seed: Int, hiccups: Map<Int, Long> = emptyMap()): List<Chunk> {
        val r = Random(seed)
        val out = ArrayList<Chunk>()
        val totalBytes = (audioMs * bytesPerMs).toInt() / frame * frame
        var sent = 0
        var t = firstMs.toDouble()
        var n = 0
        while (sent < totalBytes) {
            val b = minOf(chunkBytes, totalBytes - sent)
            t += b / bytesPerMs / speed
            val at = t + (if (jitterMs > 0) r.nextInt(jitterMs) else 0) + (hiccups[n] ?: 0L)
            hiccups[n]?.let { t += it }
            out.add(Chunk(at.toLong(), b))
            sent += b
            n++
        }
        // Arrival times never go backwards on one TCP stream.
        var last = 0L
        return out.map { c -> val a = maxOf(c.atMs, last); last = a; Chunk(a, c.bytes) }
    }

    private val cases = listOf(
        "short line, 1.3x, jitter 120 ms" to stream(2400, 1.3, 800, 8192, 120, 1),
        "line at 1.0x, jitter 250 ms" to stream(5000, 1.0, 900, 8192, 250, 2),
        "long line at 0.8x (the 23.6 s answer)" to stream(23600, 0.8, 1200, 16384, 150, 3),
        "fast stream with one 1.2 s hiccup" to stream(6000, 2.0, 700, 8192, 60, 4, mapOf(10 to 1200L)),
        "small chunks 1.05x, jitter 300 ms" to stream(4000, 1.05, 600, 2048, 300, 5),
    )

    @Test
    fun beforeAndAfter() {
        println("case | old: stalls, stall ms, first byte to sound | new: stalls, stall ms, first byte to sound")
        var oldStalls = 0
        var newStalls = 0
        for ((name, chunks) in cases) {
            val audio = (chunks.sumOf { it.bytes } / bytesPerMs).toInt()
            val o = simulate(chunks, old())
            val n = simulate(chunks, new(audio))
            oldStalls += o.stalls
            newStalls += n.stalls
            println("$name | ${o.stalls}, ${o.stallMs}, ${o.startMs - o.firstByteMs} | ${n.stalls}, ${n.stallMs}, ${n.startMs - n.firstByteMs}")
            assertTrue("$name: new stalls ${n.stalls} > old ${o.stalls}", n.stalls <= o.stalls)
            assertTrue("$name: start wait ${n.startMs - n.firstByteMs} ms", n.startMs - n.firstByteMs <= 2600)
        }
        println("total stalls: old $oldStalls, new $newStalls")
        assertTrue(oldStalls >= 5)
        assertTrue("new stalls $newStalls", newStalls * 4 <= oldStalls)
    }

    @Test
    fun fastStreamStartsAfterThePreroll() {
        val j = new(3000)
        val chunks = stream(3000, 3.0, 500, 4096, 0, 9)
        val r = simulate(chunks, j)
        assertEquals(0, r.stalls)
        // 300 ms of audio at 3x arrives in about 100 ms.
        assertTrue("start wait ${r.startMs - r.firstByteMs}", r.startMs - r.firstByteMs in 50..250)
    }

    @Test
    fun aLineShorterThanThePrerollPlaysAtTheEnd() {
        val j = new(200)
        val r = simulate(listOf(Chunk(400, 8820), Chunk(450, 8820)), j)
        assertEquals(0, r.stalls)
        assertEquals(450L, r.startMs)
    }

    @Test
    fun blocksAreWholeFramesAndKeepTheBytes() {
        val j = VoiceJitter(rate, 4)
        val sent = ByteArray(10_000) { (it % 251).toByte() }
        j.add(sent.copyOfRange(0, 3_000), 0)
        j.add(sent.copyOfRange(3_000, 10_000), 1)
        j.end(2)
        val got = java.io.ByteArrayOutputStream()
        while (true) {
            val s = j.next(10, 0)
            if (s !is VoiceJitter.Step.Write) break
            assertEquals(0, s.length % 4)
            got.write(s.bytes, 0, s.length)
        }
        assertTrue(got.toByteArray().contentEquals(sent))
    }

    @Test
    fun aStallGrowsTheTarget() {
        val j = new(5000)
        j.add(ByteArray((400 * bytesPerMs).toInt()), 0)
        while (j.next(300, 0) is VoiceJitter.Step.Write) Unit
        assertEquals(VoiceJitter.Step.Wait, j.next(301, 0))
        assertEquals(1, j.stalls)
        assertTrue(j.targetMs >= 600)
        // 100 ms arrives: not enough to resume.
        j.add(ByteArray((100 * bytesPerMs).toInt() / 2 * 2), 400)
        assertEquals(VoiceJitter.Step.Wait, j.next(401, 0))
        j.add(ByteArray((600 * bytesPerMs).toInt() / 2 * 2), 700)
        assertTrue(j.next(701, 0) is VoiceJitter.Step.Write)
        assertEquals(401L, j.stallMs)
    }
}
