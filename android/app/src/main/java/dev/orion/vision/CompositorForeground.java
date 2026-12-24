package dev.orion.vision;

/** Main-thread lifecycle generation; queued GL work and resumes must own it. */
public final class CompositorForeground {
    private volatile long revision = 0L; // hidden until Activity.onResume

    public long ticket() { return revision; }
    public boolean visible() { return (revision & 1L) != 0L; }
    public boolean permits(long ticket) { return (ticket & 1L) != 0L && ticket == revision; }

    public synchronized boolean change(boolean visible) {
        if (((revision & 1L) != 0L) == visible) return false;
        ++revision;
        return true;
    }
}
