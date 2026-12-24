package dev.orion.vision;

import org.junit.Test;
import static org.junit.Assert.*;

public class ProjectionFreshnessTest {
    private static final long NOW = 2_000_000_000L;
    private static long ns(long ageMs) { return NOW - ageMs * 1_000_000L; }

    private static long commit(long request, long accepted, long retiring,
                               long camEpoch, long cameraAge, long handEpoch, long handAge) {
        return ProjectionFreshness.committed(request, accepted, retiring, camEpoch, ns(cameraAge),
                handEpoch, ns(handAge), NOW);
    }

    @Test public void initialHandoffStillNeedsMatchingFreshHand() {
        assertEquals(0L, commit(7, 0, 0, 7, 16, 0, 0));
        assertEquals(0L, commit(7, 0, 0, 7, 16, 6, 80));
        assertEquals(0L, commit(7, 0, 0, 7, 16, 7, 351));
        assertEquals(7L, commit(7, 0, 0, 7, 16, 7, 80));
    }

    @Test public void acceptedCameraSurvivesStaleOrMissingHandAndRecoversMask() {
        assertEquals(7L, commit(7, 7, 0, 7, 16, 7, 351));
        assertFalse(ProjectionFreshness.matchingHand(7, 7, ns(351), NOW));
        assertEquals(7L, commit(7, 7, 0, 7, 16, 0, 0));
        assertFalse(ProjectionFreshness.matchingHand(7, 0, 0, NOW));
        assertEquals(7L, commit(7, 7, 0, 7, 16, 7, 80));
        assertTrue(ProjectionFreshness.matchingHand(7, 7, ns(80), NOW));
    }

    @Test public void acceptanceCannotCrossEpochOrRetirement() {
        assertEquals(0L, commit(8, 7, 0, 8, 16, 7, 80));
        assertEquals(0L, commit(8, 8, 0, 7, 16, 8, 80));
        assertEquals(0L, commit(7, 7, 7, 7, 16, 7, 80));
        assertEquals(0L, commit(0, 7, 7, 7, 16, 7, 80));
        assertEquals(8L, commit(8, 7, 0, 8, 16, 8, 80));
    }

    @Test public void staleMissingOrFutureCameraCannotBeDisplayed() {
        assertEquals(0L, commit(7, 7, 0, 7, 351, 7, 80));
        assertEquals(0L, commit(7, 7, 0, 7, -1, 7, 80));
        assertEquals(0L, commit(7, 7, 0, 0, 16, 7, 80));
        assertEquals(0L, ProjectionFreshness.committed(7, 7, 0, 7, 0, 7, ns(80), NOW));
        assertEquals(7L, commit(7, 7, 0, 7, 350, 0, 0));
        assertFalse(ProjectionFreshness.matchingHand(7, 7, ns(-1), NOW));
    }
}
