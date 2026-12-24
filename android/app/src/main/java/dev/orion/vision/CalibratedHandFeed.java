package dev.orion.vision;

/** Latest accepted sample per producer lineage, independent of legacy/debug arrivals. */
public final class CalibratedHandFeed<T> {
    private volatile T latest;
    // The tuple has a single writer under synchronization. Readers only get the
    // immutable sample, not a separately observed epoch or timestamp.
    private long epoch;
    private long captureNs;
    private volatile boolean closed;

    synchronized boolean publish(long sourceEpoch, long sourceCaptureNs, T sample) {
        if (closed || sourceEpoch <= 0 || sourceCaptureNs <= 0 || sample == null ||
                sourceEpoch < epoch || (sourceEpoch == epoch && sourceCaptureNs <= captureNs)) {
            return false;
        }
        epoch = sourceEpoch;
        captureNs = sourceCaptureNs;
        latest = sample;
        return true;
    }

    T latest() { return latest; }

    boolean isClosed() { return closed; }

    synchronized void close() {
        closed = true;
        latest = null;
    }
}
