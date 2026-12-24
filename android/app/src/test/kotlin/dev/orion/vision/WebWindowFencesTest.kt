package dev.orion.vision

import org.junit.Assert.*
import org.junit.Test

class WebWindowFencesTest {
    @Test fun canceledGestureCannotReleaseReplacement() {
        val fence = WebGestureLease()
        val first = fence.begin()
        assertTrue(fence.owns(first))
        assertTrue(fence.cancel())
        assertFalse(fence.owns(first))
        val next = fence.begin()
        assertFalse(fence.finish(first))
        assertTrue(fence.owns(next))
        assertTrue(fence.finish(next))
        assertFalse(fence.active)
    }

    @Test fun secureFocusThenBlurInvalidatesInFlightCapture() {
        val fence = WebCaptureFence()
        val initial = fence.ticket()!!
        fence.focus(true)
        assertNull(fence.ticket())
        fence.focus(false)
        assertFalse(fence.valid(initial))
        var published = false
        assertFalse(fence.deliver(initial) { published = true })
        assertFalse(published)
        val later = fence.ticket()!!
        assertTrue(fence.deliver(later) { published = true })
        assertTrue(published)
    }

    @Test fun navigationAndDisposedGenerationInvalidateTickets() {
        val fence = WebCaptureFence()
        val old = fence.ticket()!!
        fence.navigate()
        assertFalse(fence.valid(old))
        val next = fence.ticket()!!
        fence.dispose()
        assertFalse(fence.valid(next))
        assertNull(fence.ticket())
    }
}
