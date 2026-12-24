package dev.orion.vision;

import org.junit.Test;
import static org.junit.Assert.*;

public class CompositorForegroundTest {
    @Test public void lateResumeAndSurfaceCallbacksCannotSurvivePause() {
        CompositorForeground gate = new CompositorForeground();
        assertFalse(gate.visible());
        long initial = gate.ticket();
        assertFalse(gate.permits(initial));
        assertTrue(gate.change(true));
        long first = gate.ticket();
        assertTrue(gate.permits(first));
        assertTrue(gate.change(false));
        assertFalse(gate.permits(first));
        // Even an OFF compositor that never got its delayed enter is hidden.
        assertFalse(gate.change(false)); // thermal pause + lifecycle pause
        assertTrue(gate.change(true));
        assertFalse(gate.permits(first)); // old 600ms resume is superseded
        long latest = gate.ticket();
        assertTrue(gate.permits(latest));
        assertFalse(gate.change(true));
        assertTrue(gate.permits(latest));
        assertTrue(gate.change(false));
        assertFalse(gate.permits(latest));
    }
}
