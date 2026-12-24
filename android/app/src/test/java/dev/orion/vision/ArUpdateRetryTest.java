package dev.orion.vision;
import org.junit.Test;
import static org.junit.Assert.*;

public class ArUpdateRetryTest {
    @Test public void transientFailuresBackOffAndThenStop() {
        ArUpdateRetry retry = new ArUpdateRetry();
        for (long delay : new long[]{25, 50, 100, 200, -1}) {
            assertEquals(delay, retry.failure("transient", false));
        }
        assertTrue(retry.getTerminal());
        assertEquals(5L, retry.getTotal());
        assertEquals(-1L, retry.failure("late", false));
        assertEquals(5L, retry.getTotal());
    }
    @Test public void fatalStopsImmediately() {
        ArUpdateRetry retry = new ArUpdateRetry();
        assertEquals(-1L, retry.failure("fatal", true));
        assertTrue(retry.getTerminal());
        assertEquals("fatal", retry.getLastError());
    }
    @Test public void processedFrameAllowsNewBudgetWithoutErasingDiagnostics() {
        ArUpdateRetry retry = new ArUpdateRetry();
        retry.failure("surface", false);
        retry.failure("surface", false);
        retry.processedFrame();
        assertFalse(retry.getTerminal());
        assertEquals(2L, retry.getTotal());
        assertEquals("surface", retry.getLastError());
        assertEquals(25L, retry.failure("new", false));
        retry.reset();
        assertEquals(0L, retry.getTotal());
        assertNull(retry.getLastError());
        assertEquals(0, retry.getConsecutive());
    }
}
