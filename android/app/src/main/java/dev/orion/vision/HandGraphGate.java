package dev.orion.vision;

/**
 * One frame, including its result consumption, belongs to one MediaPipe graph.
 * On graph errors the graph is retired rather than accepting another write
 * into an unknown in-flight tensor. No operation waits for a vendor callback.
 */
public final class HandGraphGate {
    private long timestamp = -1;
    private long since;
    private boolean processing;
    private boolean failed;
    private boolean retired;
    private boolean recoveryRequested;

    synchronized boolean claim(long ts, long now) {
        if (ts < 0 || retired || failed || recoveryRequested || timestamp >= 0) return false;
        timestamp = ts;
        since = now;
        processing = false;
        return true;
    }

    synchronized boolean beginResult(long ts) {
        if (retired || failed || recoveryRequested || processing || timestamp != ts || timestamp < 0) return false;
        processing = true;
        return true;
    }

    synchronized void finish(long ts) {
        if (timestamp != ts || timestamp < 0) return;
        timestamp = -1;
        processing = false;
    }

    synchronized boolean fail() {
        if (retired || failed) return false;
        failed = true;
        return true;
    }

    synchronized boolean acceptsFrame() {
        return !retired && !failed && !recoveryRequested && timestamp < 0;
    }

    synchronized boolean isFailed() { return failed; }

    /** Called by the frame producer; launches at most one recovery for this graph. */
    synchronized boolean requestRecovery(long now, long stallMs) {
        if (retired || recoveryRequested) return false;
        if (!failed && (timestamp < 0 || now - since <= stallMs)) return false;
        recoveryRequested = true;
        return true;
    }

    synchronized void retire() {
        retired = true;
    }
}
