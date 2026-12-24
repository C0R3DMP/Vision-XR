package dev.orion.vision;

/** Camera color and calibrated input share an epoch, not an inference cadence. */
final class ProjectionFreshness {
    static final long MAX_AGE_NS = 350_000_000L;

    private ProjectionFreshness() {}

    static boolean fresh(long captureNs, long nowNs) {
        return captureNs > 0 && nowNs >= captureNs && nowNs - captureNs <= MAX_AGE_NS;
    }

    static boolean matchingHand(long request, long handEpoch, long handNs, long nowNs) {
        return request > 0 && handEpoch == request && fresh(handNs, nowNs);
    }

    // Initial handoff still needs both sources. Only a scene that accepted
    // the renderer's actual presentation receipt can keep camera color live
    // independently of the hand pipeline.
    static long committed(long request, long accepted, long retiring,
                          long cameraEpoch, long cameraNs,
                          long handEpoch, long handNs, long nowNs) {
        if (request <= 0 || retiring > 0 || cameraEpoch != request || !fresh(cameraNs, nowNs)) {
            return 0;
        }
        return accepted == request || matchingHand(request, handEpoch, handNs, nowNs)
                ? request : 0;
    }
}
