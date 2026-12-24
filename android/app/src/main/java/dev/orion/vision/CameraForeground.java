package dev.orion.vision;

/** Invalidate an asynchronous GL camera resume at the next visibility transition. */
public final class CameraForeground {
    // Activity transitions are from the UI thread; the GL worker only reads.
    private volatile long revision = 1;
    synchronized void change(boolean visible) {
        if (((revision & 1L) != 0L) != visible) ++revision;
    }
    long ticket() { return revision; }
    boolean visible() { return (revision & 1L) != 0L; }
    boolean permits(long snapshot) { return (snapshot & 1L) != 0L && snapshot == revision; }
}
