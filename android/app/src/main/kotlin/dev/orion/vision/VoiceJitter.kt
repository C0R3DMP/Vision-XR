package dev.orion.vision

/**
 * The jitter buffer in front of Orion's voice track: the PCM that arrived
 * from the Fish stream waits here until enough of it is in hand, then goes
 * to the AudioTrack in fixed blocks of whole frames.
 *
 * Why: the phone's log of 2026-11-16 to 11-18 showed the cuts only on lines
 * played as they arrived (18 of 42 lines with an extra underrun, up to 29
 * per line, one line stretched by 6.2 s), never beyond one on lines whose
 * audio was already in hand (cached or queued behind another line). The
 * track started at the first byte with nothing behind it, so every late
 * chunk was a gap in the voice.
 *
 * The policy, with no Android in it (VoiceJitterTest drives it with a fake
 * clock and recorded or synthetic chunk timings):
 *  - Start when [startTargetMs] of audio is queued, or the stream ended, or
 *    [maxWaitMs] passed since the first byte. The start target is at least
 *    [minPrerollMs] and grows when the stream arrives slower than real time:
 *    with the delivery rate r measured so far and E ms of the line still to
 *    come (from [expectedMs], the line's length estimated from its text), the
 *    cushion that lasts the whole line is E * (1 - r).
 *  - While playing, every block that is queued is written at once; when the
 *    queue runs dry the track keeps playing what it holds.
 *  - A stall is the track itself running dry before the stream ended. Then
 *    the target grows by [growMs], or to the cushion the measured delivery
 *    rate needs for the rest of the line (up to [maxPrerollMs]), and writing waits
 *    until that much is queued again, so the voice comes back with a cushion
 *    instead of stuttering chunk by chunk.
 */
class VoiceJitter(
    val sampleRate: Int,
    val frameBytes: Int,
    val expectedMs: Int = 0,
    val minPrerollMs: Int = 300,
    val maxPrerollMs: Int = 3000,
    val growMs: Int = 300,
    val maxWaitMs: Int = 2500,
    val blockMs: Int = 20,
) {
    sealed class Step {
        /** Write these bytes (whole frames) to the track now. */
        class Write(val bytes: ByteArray, val length: Int) : Step()

        /** Nothing to write yet; ask again in a few ms or when data arrives. */
        object Wait : Step()

        /** The stream ended and everything was handed to the track. */
        object Done : Step()
    }

    private val queue = ArrayDeque<ByteArray>()
    private var headOffset = 0
    private val bytesPerMs = sampleRate * frameBytes / 1000.0
    val blockBytes: Int = maxOf(frameBytes, (sampleRate * blockMs / 1000) * frameBytes)
    private val block = ByteArray(blockBytes)

    var queuedBytes = 0L
        private set
    var arrivedBytes = 0L
        private set
    var ended = false
        private set
    var started = false
        private set

    var firstDataAtMs = -1L
        private set
    var lastDataAtMs = -1L
        private set
    var endAtMs = -1L
        private set
    var startAtMs = -1L
        private set
    var maxGapMs = 0L
        private set
    var chunks = 0
        private set
    var stalls = 0
        private set
    var stallMs = 0L
        private set
    var minQueuedMsWhilePlaying = Long.MAX_VALUE
        private set
    private var stallStartMs = -1L
    var targetMs: Int = minPrerollMs
        private set
    var startTargetMs: Int = minPrerollMs
        private set

    val queuedMs: Long get() = (queuedBytes / bytesPerMs).toLong()
    val arrivedMs: Long get() = (arrivedBytes / bytesPerMs).toLong()
    val stalled: Boolean get() = stallStartMs >= 0

    /** Stream bytes arrived (whole frames). */
    fun add(bytes: ByteArray, nowMs: Long) {
        if (bytes.isEmpty()) return
        if (firstDataAtMs < 0) firstDataAtMs = nowMs
        if (lastDataAtMs >= 0) maxGapMs = maxOf(maxGapMs, nowMs - lastDataAtMs)
        lastDataAtMs = nowMs
        chunks++
        queue.addLast(bytes)
        queuedBytes += bytes.size
        arrivedBytes += bytes.size
    }

    /** The stream ended: nothing more will arrive. */
    fun end(nowMs: Long) {
        if (!ended) {
            ended = true
            endAtMs = nowMs
        }
    }

    /** Audio seconds delivered per wall second since the first byte (0 before 100 ms). */
    fun deliveryRate(nowMs: Long): Double {
        if (firstDataAtMs < 0) return 0.0
        val wall = (if (ended) endAtMs else nowMs) - firstDataAtMs
        if (wall < 100) return 0.0
        return arrivedMs.toDouble() / wall
    }

    /** The queue the track should start (or restart) with, from the delivery so far. */
    fun neededStartMs(nowMs: Long, floorMs: Int = minPrerollMs): Int {
        var need = floorMs.toDouble()
        val wall = nowMs - firstDataAtMs
        if (firstDataAtMs >= 0 && wall >= 200 && expectedMs > 0) {
            val r = deliveryRate(nowMs)
            val remaining = (expectedMs - arrivedMs).coerceAtLeast(0)
            if (r < 1.0) need = maxOf(need, remaining * (1.0 - r) * 1.15)
        }
        return need.coerceAtMost(maxPrerollMs.toDouble()).toInt()
    }

    /**
     * What the writer does next. [trackQueuedMs] is what the track still
     * holds (frames written minus the playback head), so a stall is seen when
     * the voice actually stops, not when the queue happens to be empty.
     */
    fun next(nowMs: Long, trackQueuedMs: Long): Step {
        if (!started) {
            val target = neededStartMs(nowMs)
            targetMs = target
            val waited = firstDataAtMs >= 0 && nowMs - firstDataAtMs >= maxWaitMs
            val ready = queuedBytes > 0 && (ended || queuedMs >= target || waited)
            if (!ready) return if (ended && queuedBytes == 0L) Step.Done else Step.Wait
            started = true
            startAtMs = nowMs
            startTargetMs = target
        }
        if (queuedBytes == 0L) {
            if (ended) return Step.Done
            if (!stalled && trackQueuedMs <= 0) {
                stallStartMs = nowMs
                stalls++
                // Grow by a step, or to the cushion that lasts the rest of the
                // line when the stream is slower than real time.
                targetMs = neededStartMs(nowMs, minOf(maxOf(targetMs, minPrerollMs) + growMs, maxPrerollMs))
            }
            return Step.Wait
        }
        if (stalled) {
            if (!ended && queuedMs < targetMs) return Step.Wait
            stallMs += nowMs - stallStartMs
            stallStartMs = -1
        }
        minQueuedMsWhilePlaying = minOf(minQueuedMsWhilePlaying, queuedMs)
        return Step.Write(block, take(block))
    }

    /** Copies up to one block of queued bytes into [out]; returns the length (whole frames). */
    private fun take(out: ByteArray): Int {
        var n = 0
        while (n < out.size && queue.isNotEmpty()) {
            val head = queue.first()
            val k = minOf(out.size - n, head.size - headOffset)
            System.arraycopy(head, headOffset, out, n, k)
            n += k
            headOffset += k
            if (headOffset == head.size) {
                queue.removeFirst()
                headOffset = 0
            }
        }
        queuedBytes -= n
        return n
    }

    fun clear() {
        queue.clear()
        headOffset = 0
        queuedBytes = 0
    }

    /** The line's numbers for the log (ms are wall ms of the clock given). */
    fun stats(openAtMs: Long): Map<String, Any?> = mapOf(
        "preroll_target_ms" to startTargetMs,
        "first_data_ms" to if (firstDataAtMs >= 0) firstDataAtMs - openAtMs else null,
        "start_ms" to if (startAtMs >= 0) startAtMs - openAtMs else null,
        "start_wait_ms" to if (startAtMs >= 0 && firstDataAtMs >= 0) startAtMs - firstDataAtMs else null,
        "stream_end_ms" to if (endAtMs >= 0) endAtMs - openAtMs else null,
        "audio_ms" to arrivedMs,
        "delivery_rate" to (Math.round(deliveryRate(endAtMs.coerceAtLeast(lastDataAtMs)) * 100) / 100.0),
        "chunks" to chunks,
        "max_gap_ms" to maxGapMs,
        "stalls" to stalls,
        "stall_ms" to stallMs,
        "min_queue_ms" to if (minQueuedMsWhilePlaying == Long.MAX_VALUE) null else minQueuedMsWhilePlaying,
        "final_target_ms" to targetMs,
    )
}
