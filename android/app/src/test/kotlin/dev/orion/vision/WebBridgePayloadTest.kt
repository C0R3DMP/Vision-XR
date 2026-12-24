package dev.orion.vision
import org.junit.Assert.*
import org.junit.Test

class WebBridgePayloadTest {
    @Test fun spoofedIdentityIsNeverAcceptedFromPage() {
        val payload = WebBridgePayload.decode("""{"event":"focus","id":"victim","generation":700,"kind":"text","value":"a","bounds":[0,0,1,1]}""")!!
        assertFalse(payload.containsKey("id"))
        assertFalse(payload.containsKey("generation"))
        assertEquals("a", payload["value"])
        assertEquals(listOf(0.0,0.0,1.0,1.0),payload["bounds"])
    }
    @Test fun secureValueAndBadBoundsAreDiscarded() {
        val payload = WebBridgePayload.decode("""{"event":"focus","secure":true,"value":"secret","bounds":[0,{},1,1],"kind":7}""")!!
        assertEquals(true, payload["secure"])
        assertFalse(payload.containsKey("value"))
        assertFalse(payload.containsKey("bounds"))
        assertFalse(payload.containsKey("kind"))
    }
    @Test fun arbitraryEventsAndMalformedJsonAreDiscarded() {
        assertNull(WebBridgePayload.decode("""{"event":"finished","id":"victim"}"""))
        assertNull(WebBridgePayload.decode("{invalid"))
        assertEquals(mapOf("event" to "blur"), WebBridgePayload.decode("""{"event":"blur","id":"victim","value":"secret"}"""))
    }
}
