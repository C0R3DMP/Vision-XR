package dev.orion.vision

import org.junit.Assert.*
import org.junit.Test

class WebMicrophoneGateTest {
    private val audio = "android.webkit.resource.AUDIO_CAPTURE"

    @Test fun onlyExactSecureOriginAndAudio() {
        fun check(request: String, top: String, vararg resources: String) =
            WebMicOrigin.eligible(request, top, arrayOf(*resources), audio)
        assertTrue(check("https://WWW.YouTube.com/", "https://www.youtube.com/watch?v=123", audio))
        assertTrue(check("https://youtube.com:443", "https://youtube.com/", audio))
        assertFalse(check("https://other.test/", "https://youtube.com/", audio))
        assertFalse(check("https://youtube.com.evil.test/", "https://youtube.com/", audio))
        assertFalse(check("https://youtube.com:8443/", "https://youtube.com/", audio))
        assertFalse(check("http://youtube.com/", "http://youtube.com/", audio))
        assertFalse(check("https://evil@youtube.com/", "https://youtube.com/", audio))
        assertFalse(check("https://youtube.com/", "https://youtube.com/"))
        assertFalse(check("https://youtube.com/", "https://youtube.com/", audio, "future.resource"))
        assertFalse(check("https://youtube.com/", "https://youtube.com/", "android.webkit.resource.VIDEO_CAPTURE"))
    }

    @Test fun runtimeAskedOnlyAfterSiteConsent() {
        val gate = WebMicrophoneGate<Any>()
        val owner = Any()
        val result = mutableListOf<Boolean>()
        var launches = 0
        gate.resume()
        assertTrue(gate.begin(owner, { true }, result::add))
        assertTrue(result.isEmpty())
        assertFalse(gate.androidDialogOutstanding)
        gate.consent(owner, true, false) { launches++; true }
        assertEquals(1, launches)
        assertTrue(gate.androidDialogOutstanding)
        assertTrue(result.isEmpty())
        gate.androidResult(true)
        assertEquals(listOf(true), result)
        gate.androidResult(false)
        assertEquals(listOf(true), result)
    }

    @Test fun androidGrantStillRequiresSiteConsentAndForeground() {
        val gate = WebMicrophoneGate<Any>()
        val first = Any()
        val second = Any()
        val result = mutableListOf<Boolean>()
        assertFalse(gate.begin(first, { true }, result::add))
        gate.resume()
        assertTrue(gate.begin(first, { true }, result::add))
        gate.consent(first, false, true) { fail("OS dialog for denied site"); false }
        assertTrue(gate.begin(second, { true }, result::add))
        gate.consent(second, true, true) { fail("OS permission already granted"); false }
        assertEquals(listOf(false, false, true), result)
    }

    @Test fun osPermissionDialogPauseDefersGrantUntilResume() {
        val gate = WebMicrophoneGate<Any>()
        val owner = Any()
        val result = mutableListOf<Boolean>()
        gate.resume()
        gate.begin(owner, { true }, result::add)
        gate.consent(owner, true, false) { true }
        gate.pause()
        gate.androidResult(true)
        assertTrue(result.isEmpty())
        gate.resume()
        assertEquals(listOf(true), result)
    }

    @Test fun navigationRendererReplacementOrStopRetiresOutstandingDialog() {
        val gate = WebMicrophoneGate<Any>()
        val owner = Any()
        val replacement = Any()
        val result = mutableListOf<Boolean>()
        gate.resume()
        gate.begin(owner, { true }, result::add)
        gate.consent(owner, true, false) { true }
        gate.cancel(owner)
        assertTrue(gate.androidDialogOutstanding)
        assertFalse(gate.begin(replacement, { true }, result::add))
        gate.androidResult(true)
        assertEquals(listOf(false, false), result)
        assertTrue(gate.begin(replacement, { true }, result::add))
        gate.consent(replacement, true, false) { true }
        gate.stop()
        gate.androidResult(true)
        gate.resume()
        assertEquals(listOf(false, false, false), result)
    }

    @Test fun canceledWebKitRequestDoesNotReplyOrGrantToReplacement() {
        val gate = WebMicrophoneGate<Any>()
        val owner = Any()
        val replacement = Any()
        val result = mutableListOf<Boolean>()
        gate.resume()
        gate.begin(owner, { true }, result::add)
        gate.consent(owner, true, false) { true }
        gate.cancel(owner, notify = false)
        gate.androidResult(true)
        assertTrue(result.isEmpty())
        assertTrue(gate.begin(replacement, { true }, result::add))
        gate.consent(owner, true, true) { fail("Stale dialog launch"); false }
        assertTrue(result.isEmpty())
        gate.consent(replacement, true, true) { false }
        assertEquals(listOf(true), result)
    }

    @Test fun checksCurrentPageAgainAfterAndroidResultAndResume() {
        val gate = WebMicrophoneGate<Any>()
        val owner = Any()
        val result = mutableListOf<Boolean>()
        var valid = true
        gate.resume()
        gate.begin(owner, { valid }, result::add)
        gate.consent(owner, true, false) { true }
        gate.pause()
        gate.androidResult(true)
        valid = false
        gate.resume()
        assertEquals(listOf(false), result)
    }

    @Test fun deniedRuntimeAndFailedLaunchDoNotGrant() {
        val gate = WebMicrophoneGate<Any>()
        val first = Any()
        val second = Any()
        val result = mutableListOf<Boolean>()
        gate.resume()
        gate.begin(first, { true }, result::add)
        gate.consent(first, true, false) { true }
        gate.androidResult(false)
        assertFalse(gate.androidDialogOutstanding)
        gate.begin(second, { true }, result::add)
        gate.consent(second, true, false) { false }
        assertFalse(gate.androidDialogOutstanding)
        assertEquals(listOf(false, false), result)
    }
}
