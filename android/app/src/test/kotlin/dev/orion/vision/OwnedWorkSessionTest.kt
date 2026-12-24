package dev.orion.vision

import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

class OwnedWorkSessionTest {
    @Test fun reportAndCloseDoNotOverlapOrUseClosedHandle() {
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        val closed = CountDownLatch(1)
        val reports = AtomicInteger()
        val closes = AtomicInteger()
        val owner = OwnedWorkSession(object: WorkSession {
            override fun reportActualWorkDuration(ns: Long) {
                entered.countDown()
                release.await(5, TimeUnit.SECONDS)
                reports.incrementAndGet()
            }
            override fun close() {
                closes.incrementAndGet()
                closed.countDown()
            }
        })
        val writer = Thread { owner.report(16_666_667) }
        val closer = Thread { owner.close() }
        writer.start()
        assertTrue(entered.await(5, TimeUnit.SECONDS))
        closer.start()
        assertFalse(closed.await(50, TimeUnit.MILLISECONDS))
        release.countDown()
        assertTrue(closed.await(5, TimeUnit.SECONDS))
        writer.join(5000); closer.join(5000)
        assertFalse(owner.report(16_666_667))
        owner.close()
        assertEquals(1, reports.get())
        assertEquals(1, closes.get())
    }
}
