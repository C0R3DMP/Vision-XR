package dev.orion.vision

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * Orion's voice output: a streaming AudioTrack per utterance, fed by its own
 * audio-priority thread from a jitter buffer (VoiceJitter).
 *
 * Channel orion/audio:
 *   open {sampleRate, channels, expectedMs}  creates the track; it starts once
 *                  enough audio is queued (VoiceJitter's pre-roll)
 *   write {pcm}    queues the bytes and returns at once with [queued ms, played ms];
 *                  it never waits on the track
 *   finish         marks the end of the stream, waits until every frame has
 *                  played, releases the track and returns the line's numbers
 *   stop           pauses, flushes and releases now
 *   volume {step}  up, down, mute or unmute the media stream (the fast path)
 *
 * Until 2026-11-18 the track started at the first byte and each Dart write
 * waited for the track (a platform-channel round trip per chunk), so a chunk
 * that came late was a cut in the voice.
 */
class AudioModule(private val context: Context, messenger: BinaryMessenger) {
    private val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private var focus: AudioFocusRequest? = null
    private val control = Executors.newSingleThreadExecutor { r -> Thread(r, "orion-voice-ctl") }
    private val main = Handler(Looper.getMainLooper())
    private val lock = Object()
    private var line: Line? = null

    /** One utterance: its track, its jitter buffer and its writer thread. */
    private inner class Line(val track: AudioTrack, val jitter: VoiceJitter, val sampleRate: Int, val frameBytes: Int) {
        val openAt = SystemClock.uptimeMillis()
        @Volatile var cancelled = false
        @Volatile var finished = false
        @Volatile var framesWritten = 0L
        var underrunsAtStart = 0
        var underrunsAtEnd = 0
        @Volatile var playedAt = -1L
        val done = CountDownLatch(1)
        val thread = Thread({ run() }, "orion-voice")

        private fun head(): Long = try {
            track.playbackHeadPosition.toLong() and 0xFFFFFFFFL
        } catch (e: IllegalStateException) {
            framesWritten
        }

        fun trackQueuedMs(): Long = ((framesWritten - head()).coerceAtLeast(0) * 1000L) / sampleRate

        fun playedMs(): Long = head() * 1000L / sampleRate

        private fun run() {
            Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
            try {
                while (!cancelled) {
                    val step = synchronized(lock) {
                        if (cancelled) VoiceJitter.Step.Done else jitter.next(SystemClock.uptimeMillis(), trackQueuedMs())
                    }
                    if (step is VoiceJitter.Step.Write) {
                        if (playedAt < 0) {
                            underrunsAtStart = track.underrunCount
                            track.play()
                            playedAt = SystemClock.uptimeMillis()
                        }
                        if (!writeBlock(step.bytes, step.length)) break
                    } else if (step === VoiceJitter.Step.Wait) {
                        synchronized(lock) { if (!cancelled) lock.wait(5) }
                    } else {
                        break
                    }
                }
                if (!cancelled && jitter.ended) drain()
            } catch (_: InterruptedException) {} catch (_: Exception) {} finally {
                done.countDown()
            }
        }

        private fun writeBlock(bytes: ByteArray, length: Int): Boolean {
            var offset = 0
            while (offset < length && !cancelled) {
                val n = try {
                    track.write(bytes, offset, length - offset, AudioTrack.WRITE_BLOCKING)
                } catch (e: IllegalStateException) {
                    return false
                }
                if (n <= 0) return false
                offset += n
            }
            framesWritten += offset / frameBytes
            return !cancelled
        }

        /** Waits for the playback head to reach the last frame (bounded). */
        private fun drain() {
            val deadline = SystemClock.uptimeMillis() + trackQueuedMs() + 500
            while (!cancelled && SystemClock.uptimeMillis() < deadline) {
                if (head() >= framesWritten) break
                Thread.sleep(5)
            }
            underrunsAtEnd = try {
                track.underrunCount
            } catch (e: IllegalStateException) {
                underrunsAtStart
            }
        }
    }

    init {
        MethodChannel(messenger, "orion/audio").setMethodCallHandler { call, result ->
            when (call.method) {
                "open" -> {
                    val sr = call.argument<Int>("sampleRate") ?: 44100
                    val ch = call.argument<Int>("channels") ?: 1
                    val expectedMs = call.argument<Int>("expectedMs") ?: 0
                    control.execute {
                        val info = try {
                            open(sr, ch, expectedMs)
                        } catch (e: Exception) {
                            mapOf("error" to (e.message ?: e.toString()))
                        }
                        main.post { result.success(info) }
                    }
                }
                "write" -> {
                    // On the platform thread, but it only appends to the queue.
                    val bytes = call.argument<ByteArray>("pcm")
                    if (bytes == null) result.error("args", "pcm missing", null) else result.success(write(bytes))
                }
                "finish" -> control.execute {
                    val stats = try {
                        finish()
                    } catch (e: Exception) {
                        null
                    }
                    main.post { result.success(stats) }
                }
                "stop" -> {
                    stopNow()
                    result.success(null)
                }
                "volume" -> {
                    // The fast path's "louder", "quieter", "mute" on the media stream.
                    val dir = when (call.argument<String>("step")) {
                        "up" -> AudioManager.ADJUST_RAISE
                        "down" -> AudioManager.ADJUST_LOWER
                        "mute" -> AudioManager.ADJUST_MUTE
                        "unmute" -> AudioManager.ADJUST_UNMUTE
                        else -> AudioManager.ADJUST_SAME
                    }
                    am.adjustStreamVolume(AudioManager.STREAM_MUSIC, dir, 0)
                    result.success(mapOf("volume" to am.getStreamVolume(AudioManager.STREAM_MUSIC), "max" to am.getStreamMaxVolume(AudioManager.STREAM_MUSIC)))
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun open(sr: Int, channels: Int, expectedMs: Int): Map<String, Any?> {
        stopNow()
        val mask = if (channels >= 2) AudioFormat.CHANNEL_OUT_STEREO else AudioFormat.CHANNEL_OUT_MONO
        val format = AudioFormat.Builder()
            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
            .setSampleRate(sr)
            .setChannelMask(mask)
            .build()
        // Media usage: it follows the media volume the wearer hears videos
        // with. USAGE_ASSISTANT played on the phone (bytes written, head
        // moving) but I heard nothing (2026-11-16 22:25); on this
        // Samsung it goes to the assistant stream, whose volume and routing
        // are not the media ones.
        val attributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
            .build()
        val minBuffer = AudioTrack.getMinBufferSize(sr, mask, AudioFormat.ENCODING_PCM_16BIT)
        // About 300 ms in the track; the jitter buffer in front holds the rest.
        val bytesPerSecond = sr * channels * 2
        val buffer = maxOf(minBuffer, bytesPerSecond * 3 / 10)
        val t = AudioTrack.Builder()
            .setAudioAttributes(attributes)
            .setAudioFormat(format)
            .setBufferSizeInBytes(buffer)
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
        if (t.state != AudioTrack.STATE_INITIALIZED) {
            t.release()
            throw IllegalStateException("AudioTrack not initialised for $sr Hz x$channels")
        }
        val l = Line(t, VoiceJitter(sr, channels * 2, expectedMs = expectedMs), sr, channels * 2)
        synchronized(lock) { line = l }
        // Other media (a reel in a web window) ducks while Orion speaks.
        val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
            .setAudioAttributes(attributes)
            .build()
        val granted = am.requestAudioFocus(req) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        focus = req
        l.thread.start()
        val state = describe(t, sr, channels, granted)
        return mapOf("bufferBytes" to buffer, "minBufferBytes" to minBuffer, "sessionId" to t.audioSessionId) + state
    }

    /** Volume, stream, mode and route, so a silent reply can be explained from the log. */
    private fun describe(t: AudioTrack, sr: Int, channels: Int, focusGranted: Boolean?): Map<String, Any?> {
        val stream = AudioManager.STREAM_MUSIC
        return mapOf(
            "usage" to "media", "contentType" to "speech", "stream" to "music",
            "streamVolume" to am.getStreamVolume(stream), "streamMax" to am.getStreamMaxVolume(stream),
            "streamMuted" to am.isStreamMute(stream), "ringerMode" to am.ringerMode, "audioMode" to am.mode,
            "musicActive" to am.isMusicActive, "focusGranted" to focusGranted,
            "trackSampleRate" to t.sampleRate, "trackChannels" to t.channelCount, "requestedRate" to sr, "requestedChannels" to channels,
            "playState" to t.playState, "routed" to t.routedDevice?.let { "${it.productName} type ${it.type}" },
        )
    }

    /** Queues the bytes; returns [queued ms, played ms (-1 before the start)], or [-1, -1] when no line is open. */
    private fun write(bytes: ByteArray): List<Long> {
        synchronized(lock) {
            val l = line
            if (l == null || l.cancelled || l.finished) return listOf(-1L, -1L)
            l.jitter.add(bytes, SystemClock.uptimeMillis())
            lock.notifyAll()
            return listOf(l.jitter.queuedMs, if (l.playedAt < 0) -1L else l.playedMs())
        }
    }

    /** End of the stream: plays what is queued, releases the track, returns the line's numbers. */
    private fun finish(): Map<String, Any?>? {
        val l = synchronized(lock) {
            val cur = line ?: return null
            cur.finished = true
            cur.jitter.end(SystemClock.uptimeMillis())
            lock.notifyAll()
            cur
        }
        l.done.await(l.jitter.arrivedMs + 5000, TimeUnit.MILLISECONDS)
        val stats: Map<String, Any?>
        synchronized(lock) {
            if (line !== l) return null // stopped meanwhile
            line = null
            stats = l.jitter.stats(l.openAt) + mapOf(
                "played_at_ms" to if (l.playedAt >= 0) l.playedAt - l.openAt else null,
                "end_ms" to SystemClock.uptimeMillis() - l.openAt,
                "frames" to l.framesWritten,
                "underruns" to (l.underrunsAtEnd - l.underrunsAtStart).coerceAtLeast(0),
                "routed" to try {
                    l.track.routedDevice?.let { "${it.productName} type ${it.type}" }
                } catch (e: Exception) {
                    null
                },
            )
            try {
                l.track.stop()
            } catch (_: IllegalStateException) {}
            l.track.release()
            abandonFocus()
        }
        return stats
    }

    private fun abandonFocus() {
        focus?.let { am.abandonAudioFocusRequest(it) }
        focus = null
    }

    private fun stopNow() {
        val l = synchronized(lock) {
            val old = line
            line = null
            old?.cancelled = true
            old?.jitter?.clear()
            lock.notifyAll()
            old
        } ?: return
        try {
            l.track.pause()
            l.track.flush()
        } catch (_: IllegalStateException) {}
        // A writer inside a blocking write is released by the pause and flush.
        l.done.await(100, TimeUnit.MILLISECONDS)
        l.track.release()
        abandonFocus()
    }

    fun dispose() {
        stopNow()
        control.shutdownNow()
    }
}
