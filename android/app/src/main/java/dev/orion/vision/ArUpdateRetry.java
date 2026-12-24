package dev.orion.vision;

/** GL-thread retry budget. Duplicate camera timestamps are not recovery. */
final class ArUpdateRetry {
    private volatile int consecutive;
    private volatile long total;
    private volatile String lastError;
    private volatile boolean terminal;

    int getConsecutive() { return consecutive; }
    long getTotal() { return total; }
    String getLastError() { return lastError; }
    boolean getTerminal() { return terminal; }

    void reset() {
        processedFrame();
        total = 0;
        lastError = null;
    }

    void processedFrame() { consecutive = 0; terminal = false; }

    /** Negative delay stops polling and requests the existing CameraX fallback. */
    long failure(String kind, boolean fatal) {
        if (terminal) return -1;
        total++;
        lastError = kind;
        consecutive++;
        terminal = fatal || consecutive >= 5;
        return terminal ? -1 : 25L << (consecutive - 1);
    }
}
