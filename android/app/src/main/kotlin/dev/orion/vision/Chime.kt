package dev.orion.vision

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.AudioFormat
import android.media.AudioTrack
import kotlin.math.PI
import kotlin.math.exp
import kotlin.math.min
import kotlin.math.sin

/**
 * Orion's earcons, synthesised here (no recorded or third-party sound): a
 * soft rising two-note chime when Orion starts listening, the same two
 * notes falling and quieter for an error or nothing heard. Each note is a
 * sine with a little second and third harmonic, a 6 ms attack and an
 * exponential decay, so it reads as a glassy bell rather than a beep.
 */
class Chime(context: Context) {
    private val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val rate = 48000
    private val tracks = HashMap<String, Pair<AudioTrack, Int>>()

    private fun synth(notes: List<Pair<Double, Int>>, gain: Double, decayMs: Double, totalMs: Int): ShortArray {
        val n = rate * totalMs / 1000
        val out = DoubleArray(n)
        for ((freq, startMs) in notes) {
            val s0 = rate * startMs / 1000
            for (i in s0 until n) {
                val t = (i - s0).toDouble() / rate
                val attack = min(1.0, t / 0.006)
                val env = attack * exp(-t * 1000.0 / decayMs)
                val w = 2 * PI * freq * t
                out[i] += env * (sin(w) + 0.22 * sin(2 * w) + 0.06 * sin(3 * w))
            }
        }
        // Fade the last 20 ms so the buffer never ends on a click.
        val fade = rate / 50
        for (k in 0 until fade) out[n - 1 - k] *= k.toDouble() / fade
        val peak = out.maxOf { kotlin.math.abs(it) }.coerceAtLeast(1e-9)
        return ShortArray(n) { (out[it] / peak * gain * 32767).toInt().toShort() }
    }

    private fun track(kind: String): Pair<AudioTrack, Int>? = tracks.getOrPut(kind) {
        val (pcm, ms) = when (kind) {
            "error" -> synth(listOf(880.0 to 0, 659.25 to 120), 0.22, 150.0, 480) to 480
            // A fast command ran: one short soft tick.
            "ok" -> synth(listOf(987.77 to 0), 0.16, 70.0, 160) to 160
            else -> synth(listOf(659.25 to 0, 987.77 to 105), 0.30, 140.0, 440) to 440
        }
        val t = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    // The media stream, like Orion's voice: the system sound
                    // stream is silent when the phone is on vibrate.
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build(),
            )
            .setAudioFormat(
                AudioFormat.Builder().setSampleRate(rate).setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build(),
            )
            .setTransferMode(AudioTrack.MODE_STATIC)
            .setBufferSizeInBytes(pcm.size * 2)
            .build()
        t.write(pcm, 0, pcm.size)
        t to ms
    }

    /** Plays [kind] ("wake" or "error") and returns its length in ms (0 when it could not play). */
    @Synchronized
    fun play(kind: String): Int = try {
        val (t, ms) = track(kind) ?: return 0
        if (t.playState == AudioTrack.PLAYSTATE_PLAYING) t.stop()
        t.reloadStaticData()
        t.play()
        ms
    } catch (e: Throwable) {
        0
    }

    @Synchronized
    fun release() {
        for ((t, _) in tracks.values) t.release()
        tracks.clear()
    }
}
