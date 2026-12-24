package dev.orion.vision;

import java.util.concurrent.atomic.AtomicLong;

/**
 * Exact owner of a renderable EGL window. A foreground ticket is not a
 * surface identity: surfaceChanged can replace the EGL window without
 * changing that ticket or the Flutter offscreen texture.
 *
 * Main reserves or retires each SurfaceHolder event before queued GL work.
 * GL attaches only for the exact still-current reservation. Session IDs
 * are process-wide, including Activity recreation.
 */
final class RenderSurfaceSessions {
    private static final AtomicLong IDS = new AtomicLong();

    static final class Request {
        final Object owner;
        private Request(Object owner) { this.owner = owner; }
    }
    static final class Session {
        final long id, lifecycle;
        final Request request;
        final Object owner, source, window;
        private Session(long id, Request request, Object source, Object window, long lifecycle) {
            this.id = id;
            this.request = request;
            this.owner = request.owner;
            this.source = source;
            this.window = window;
            this.lifecycle = lifecycle;
        }
    }

    private volatile Object owner;
    private volatile Request request;
    private volatile Session current;

    synchronized void beginOwner(Object next) {
        if (next == null) throw new IllegalArgumentException("GL owner required");
        if (owner != null) throw new IllegalStateException("previous GL owner still active");
        current = null;
        request = null;
        owner = next;
    }

    /** Every create/change/destroy event supersedes older queued work. */
    synchronized Request reserve(Object expected) {
        if (!owns(expected)) return null;
        current = null;
        Request r = new Request(expected);
        request = r;
        return r;
    }

    synchronized Session attach(Request expected, Object source, Object window, long lifecycle) {
        if (!isRequest(expected) || source == null || window == null || lifecycle <= 0) return null;
        if (current != null) return null;
        long id;
        while (true) {
            long old = IDS.get();
            if (old == Long.MAX_VALUE) return null;
            id = old + 1;
            if (IDS.compareAndSet(old, id)) break;
        }
        Session s = new Session(id, expected, source, window, lifecycle);
        current = s;
        return s;
    }

    synchronized boolean endOwner(Object expected) {
        if (!owns(expected)) return false;
        current = null;
        request = null;
        owner = null;
        return true;
    }

    boolean owns(Object expected) {
        return expected != null && owner == expected;
    }
    Request request() { return request; }
    boolean isRequest(Request expected) {
        return expected != null && request == expected;
    }
    Session current() { return current; }
    boolean isCurrent(Session expected) {
        return expected != null && current == expected;
    }
    boolean matches(Session expected, Object expectedOwner, Object source,
                    Object window, long lifecycle) {
        return isCurrent(expected) && expected.owner == expectedOwner
                && expected.source == source && expected.window == window
                && expected.lifecycle == lifecycle;
    }
}
