package dev.orion.vision;

/** Latest accepted sample per producer lineage, independent of legacy/debug arrivals. */
public final class CalibratedHandFeed<T> {
    private volatile T latest;
    // The tuple has a single writer under synchronization. Readers only get the
    // immutable sample, not a separately observed epoch or timestamp.
    private long epoch, revision;
    private long captureNs;
    private volatile boolean closed;

    synchronized boolean publish(long sourceEpoch, long sourceRevision, long sourceCaptureNs, T sample) {
        if (closed || sourceEpoch <= 0 || sourceRevision <= 0 || sourceCaptureNs <= 0 || sample == null ||
                sourceEpoch < epoch || (sourceEpoch == epoch && (sourceRevision < revision ||
                        (sourceRevision == revision && sourceCaptureNs <= captureNs)))) {
            return false;
        }
        epoch = sourceEpoch;
        revision = sourceRevision;
        captureNs = sourceCaptureNs;
        latest = sample;
        return true;
    }

    T latest() { return latest; }

    T latestActive(java.util.function.Predicate<T> active) {
        T sample = latest;
        return sample != null && active.test(sample) ? sample : null;
    }

    boolean isClosed() { return closed; }

    synchronized void close() {
        closed = true;
        latest = null;
    }
}
