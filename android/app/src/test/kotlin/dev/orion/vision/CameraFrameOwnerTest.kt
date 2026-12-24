package dev.orion.vision

import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

class CameraFrameOwnerTest {
    @org.junit.Test fun cameraXPauseRetiresQueuedResultAndRebindGetsFreshOwner() {
        val binding = CameraBindingLease()
        val first = binding.replace()
        val graph = CameraFrameOwner()
        val queued = CameraFrameOwner(first, graph)
        org.junit.Assert.assertTrue(binding.owns(first))
        binding.invalidate() // CameraModule.onPause
        binding.invalidate() // repeated pause/stop is harmless
        var published = false
        org.junit.Assert.assertFalse(queued.publish { published = true })
        org.junit.Assert.assertFalse(published)
        val resumed = binding.replace()
        org.junit.Assert.assertTrue(binding.owns(resumed))
        org.junit.Assert.assertFalse(binding.owns(first))
        org.junit.Assert.assertFalse(queued.publish { published = true })
        org.junit.Assert.assertTrue(CameraFrameOwner(resumed, graph).publish { published = true })
        org.junit.Assert.assertTrue(published)
    }

    @Test fun oldDeferredPublicationsNeverReachReplacement() {
        val old = CameraFrameOwner()
        val newest = CameraFrameOwner()
        val writes = AtomicInteger()
        val queued = { old.publish { writes.incrementAndGet() } }
        old.invalidate()
        assertFalse(queued())
        assertTrue(newest.publish { writes.addAndGet(10) })
        assertFalse(old.publish { writes.addAndGet(100) })
        assertEquals(10, writes.get())
    }

    @Test fun invalidatedNativeSamplesAreIgnoredWithoutClearingNewerOnes() {
        val old = CameraFrameOwner()
        HandFeed.post(10L, emptyList(), arrivalNs=1L, owner=old)
        HandModelMaskFeed.post(10L, emptyList(), owner=old, arrivalNs=1L)
        assertEquals(10L, HandFeed.latest?.captureNs)
        assertEquals(10L, HandModelMaskFeed.latest?.captureNs)
        old.invalidate()
        assertNull(HandFeed.latest)
        assertNull(HandModelMaskFeed.latest)
        val newest = CameraFrameOwner()
        HandFeed.post(20L, emptyList(), arrivalNs=2L, owner=newest)
        HandModelMaskFeed.post(20L, emptyList(), owner=newest, arrivalNs=2L)
        HandFeed.post(30L, emptyList(), arrivalNs=3L, owner=old)
        HandModelMaskFeed.post(30L, emptyList(), owner=old, arrivalNs=3L)
        assertEquals(20L, HandFeed.latest?.captureNs)
        assertEquals(20L, HandModelMaskFeed.latest?.captureNs)
        newest.invalidate()
        HandModelMaskFeed.clear()
    }

    @Test fun invalidationAndPublicationAreAtomic() {
        val owner = CameraFrameOwner()
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        val invalidated = CountDownLatch(1)
        val writes = AtomicInteger()
        val writer = Thread {
            owner.publish {
                entered.countDown()
                release.await(5, TimeUnit.SECONDS)
                writes.incrementAndGet()
            }
        }
        val stopper = Thread {
            owner.invalidate()
            invalidated.countDown()
        }
        writer.start()
        assertTrue(entered.await(5, TimeUnit.SECONDS))
        stopper.start()
        assertFalse(invalidated.await(50, TimeUnit.MILLISECONDS))
        release.countDown()
        assertTrue(invalidated.await(5, TimeUnit.SECONDS))
        writer.join(5000); stopper.join(5000)
        assertFalse(owner.publish { writes.incrementAndGet() })
        assertEquals(1, writes.get())
    }
}
