package dev.orion.vision;

/** A display-vsync divisor; never burst to catch up on a missed frame. */
public final class SustainedFrameCadence {
    private long lastNs = Long.MIN_VALUE;
    private long periodNs = 16_666_667;
    private int divisor = 1;

    public long update(float displayHz, float targetHz) {
        if (!Float.isFinite(displayHz) || displayHz < 20 || displayHz > 240) displayHz = 60;
        if (!Float.isFinite(targetHz) || targetHz < 1) targetHz = 60;
        final int nextDivisor = Math.max(1, (int)Math.ceil(displayHz / targetHz - 0.02));
        final long nextPeriod = Math.round(1_000_000_000.0 / displayHz * nextDivisor);
        if (divisor != nextDivisor || Math.abs(nextPeriod - periodNs) > 1_000_000) {
            lastNs = Long.MIN_VALUE;
        }
        divisor = nextDivisor;
        periodNs = nextPeriod;
        return periodNs;
    }

    public boolean shouldDraw(long vsyncNs) {
        if (lastNs != Long.MIN_VALUE && vsyncNs > lastNs &&
                vsyncNs - lastNs < periodNs - 500_000L) return false;
        if (vsyncNs == lastNs) return false;
        lastNs = vsyncNs;
        return true;
    }

    public void reset() { lastNs = Long.MIN_VALUE; }
}
