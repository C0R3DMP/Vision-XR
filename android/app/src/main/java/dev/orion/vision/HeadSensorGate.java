package dev.orion.vision;

/** Lifecycle + stream subscription generation. Main thread mutates; sensor callbacks check. */
public final class HeadSensorGate {
    private static final long FOREGROUND = 1, SUBSCRIBED = 2, DISPOSED = 4, FLAGS = 7;
    private volatile long state = 0;

    public long ticket() { return state; }
    public boolean wantsSamples() { return (state & FLAGS) == (FOREGROUND | SUBSCRIBED); }
    public boolean permits(long ticket) {
        return (ticket & FLAGS) == (FOREGROUND | SUBSCRIBED) && state == ticket;
    }

    public synchronized void setForeground(boolean visible) {
        if ((state & DISPOSED) != 0 || ((state & FOREGROUND) != 0) == visible) return;
        bump(visible ? state | FOREGROUND : state & ~FOREGROUND);
    }

    public synchronized boolean subscribe() {
        if ((state & DISPOSED) != 0) return false;
        bump(state | SUBSCRIBED); // replaces the event sink even if already subscribed
        return true;
    }

    public synchronized void unsubscribe() {
        if ((state & SUBSCRIBED) != 0) bump(state & ~SUBSCRIBED);
    }

    public synchronized boolean dispose() {
        if ((state & DISPOSED) != 0) return false;
        bump(DISPOSED);
        return true;
    }

    private void bump(long flags) { state = ((state & ~FLAGS) + 8L) | (flags & FLAGS); }
}
