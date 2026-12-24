package dev.orion.vision;

/** Only hidden camera color is throttled; never an input or pose frame. */
public final class HiddenCameraCadence {
    private long lastDrawNs = Long.MIN_VALUE;
    private long lastEpoch = Long.MIN_VALUE;

    public boolean shouldDraw(boolean visible, long arrivalNs, long epoch) {
        if (visible || epoch != lastEpoch || lastDrawNs == Long.MIN_VALUE ||
                arrivalNs < lastDrawNs || arrivalNs - lastDrawNs >= 95_000_000L) {
            lastDrawNs = arrivalNs;
            lastEpoch = epoch;
            return true;
        }
        return false;
    }
}
