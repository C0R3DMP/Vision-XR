package dev.orion.vision;

import org.junit.Test;
import static org.junit.Assert.*;

public class HeadSensorGateTest {
    @Test public void lateSubscriptionCannotRestartPausedActivityOrDisposedThread() {
        HeadSensorGate g = new HeadSensorGate();
        assertTrue(g.subscribe());
        assertFalse(g.wantsSamples());
        g.setForeground(true);
        long first = g.ticket();
        assertTrue(g.permits(first));
        g.setForeground(false);
        assertFalse(g.permits(first));
        assertTrue(g.subscribe());
        assertFalse(g.wantsSamples());
        g.setForeground(true);
        long resumed = g.ticket();
        assertTrue(g.permits(resumed));
        assertFalse(g.permits(first));
        g.unsubscribe();
        assertFalse(g.permits(resumed));
        assertTrue(g.subscribe());
        assertTrue(g.wantsSamples());
        long replaced = g.ticket();
        assertTrue(g.subscribe());
        assertFalse(g.permits(replaced));
        assertTrue(g.dispose());
        assertFalse(g.dispose());
        assertFalse(g.subscribe());
        g.setForeground(true);
        assertFalse(g.wantsSamples());
    }
}
