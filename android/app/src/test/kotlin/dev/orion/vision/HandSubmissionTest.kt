package dev.orion.vision

import org.junit.Assert.*
import org.junit.Test

class HandSubmissionTest {
    @Test fun delayedResultCannotStealNewFrameOrItsCalibration() {
        val gate = HandGraphGate()
        assertTrue(gate.claim(22L, 100L))
        val lens = mapOf("fx" to 500.0)
        val geo = doubleArrayOf(640.0, 360.0)
        val frames = mutableMapOf(22L to HandSubmission(geo, lens))
        assertNull(HandSubmission.take(gate, frames, 21L))
        assertFalse(gate.acceptsFrame())
        val result = HandSubmission.take(gate, frames, 22L)!!
        assertSame(lens, result.lens)
        assertSame(geo, result.geometry)
        assertNull(HandSubmission.take(gate, frames, 22L))
        assertTrue(frames.isEmpty())
        // The callback has extracted its metadata but still uses the bitmap
        // and updates adaptive padding. A new write must wait for completion.
        assertFalse(gate.claim(23L, 101L))
        gate.finish(22L)
        assertTrue(gate.claim(23L, 102L))
        gate.finish(22L)
        assertFalse(gate.acceptsFrame())
    }

    @Test fun retiredGraphErrorDoesNotClearReplacementFrame() {
        val old = HandGraphGate()
        val fresh = HandGraphGate()
        assertTrue(old.claim(21L, 1L))
        old.retire()
        assertTrue(fresh.claim(22L, 2L))
        assertFalse(old.fail())
        assertFalse(old.beginResult(21L))
        old.finish(21L)
        assertFalse(fresh.claim(23L, 3L))
        assertTrue(fresh.beginResult(22L))
        fresh.finish(22L)
        assertTrue(fresh.claim(23L, 4L))
    }

    @Test fun graphErrorWithoutTimestampRequestsExactlyOneRecoveryAndNeverReusesSlot() {
        val gate = HandGraphGate()
        assertTrue(gate.claim(1L, 10L))
        assertTrue(gate.fail())
        assertFalse(gate.beginResult(1L))
        assertTrue(gate.requestRecovery(11L, 3000L))
        assertFalse(gate.requestRecovery(12L, 3000L))
        gate.finish(1L)
        assertFalse(gate.claim(2L, 13L))
        assertFalse(gate.acceptsFrame())
    }

    @Test fun timeoutRecoveryCannotAdmitLateResultOrSecondRecovery() {
        val gate = HandGraphGate()
        assertTrue(gate.claim(1L, 100L))
        assertFalse(gate.requestRecovery(3100L, 3000L))
        assertTrue(gate.requestRecovery(3101L, 3000L))
        assertFalse(gate.beginResult(1L))
        gate.finish(1L)
        assertFalse(gate.claim(2L, 3150L))
        assertFalse(gate.requestRecovery(10000L, 3000L))
    }

    @Test fun combinedOwnerSuppressesResultsFromRetiredGraphOrRetiredCamera() {
        val camera = CameraFrameOwner()
        val graph = CameraFrameOwner()
        val frame = CameraFrameOwner(camera, graph)
        var published = 0
        assertTrue(frame.publish { published++ })
        graph.invalidate()
        assertFalse(frame.isActive())
        assertFalse(frame.publish { published++ })
        assertEquals(1, published)
        val replacementGraph = CameraFrameOwner()
        val next = CameraFrameOwner(camera, replacementGraph)
        assertTrue(next.publish { published++ })
        camera.invalidate()
        assertFalse(next.isActive())
        assertFalse(next.publish { published++ })
        assertTrue(replacementGraph.isActive())
        assertEquals(2, published)
    }
}
