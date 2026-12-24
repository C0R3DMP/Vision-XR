package dev.orion.vision;

/**
 * GL-owner policy for a tagged camera geometry handoff.
 * All operations must
 * execute serially on its owner thread; the real EGL adapter must verify
 * source/loop ownership again immediately before swap and before dispatch.
 */
final class GeometryPresentationGate {
    static final long WIRE_MAX_GENERATION = 0xFFFFFFFFFFFFL;
    static final long STARTUP_NS = 1_500_000_000L;
    static final long UI_MAX_AGE_NS = 500_000_000L;
    static final long POSE_FUTURE_TOLERANCE_NS = 500L;
    static final long WATCHDOG_NS = 650_000_000L;

    enum Mode { NATURAL, CAMERA_FRUSTUM }

    static final class Tag {
        final long session, generation, epoch, revision;
        final Mode mode;
        Tag(long session, long generation, long epoch, long revision, Mode mode) {
            this.session = session;
            this.generation = generation;
            this.epoch = epoch;
            this.revision = revision;
            this.mode = mode;
        }
        boolean same(Tag other) {
            return other != null && session == other.session && generation == other.generation
                    && epoch == other.epoch && revision == other.revision && mode == other.mode;
        }
    }

    static final class Ticket {
        final Tag tag;
        final long latchOrdinal, captureNs, uiPoseNs;
        private Ticket(Tag tag, long latchOrdinal, long captureNs, long uiPoseNs) {
            this.tag = tag;
            this.latchOrdinal = latchOrdinal;
            this.captureNs = captureNs;
            this.uiPoseNs = uiPoseNs;
        }
    }

    private Object owner;
    private long loop, session, highestSession, highestGeneration, epoch, revision;
    private long deadlineNs, lastOrdinal, lastCaptureNs, lastUiPoseNs, lastNowNs;
    private Tag prepared;
    private Ticket outstanding;
    private boolean presented;

    boolean attach(Object source, long loopTicket, long sessionId, long cameraEpoch, long cameraRevision) {
        if (source == null || loopTicket <= 0 || sessionId <= highestSession
                || cameraEpoch <= 0 || cameraRevision <= 0) return false;
        block();
        owner = source;
        loop = loopTicket;
        session = highestSession = sessionId;
        epoch = cameraEpoch;
        revision = cameraRevision;
        lastOrdinal = lastCaptureNs = lastUiPoseNs = 0;
        return true;
    }

    boolean replaceCamera(Object source, long loopTicket, long cameraEpoch, long cameraRevision) {
        if (!ownedBy(source, loopTicket) || cameraEpoch <= 0 || cameraRevision <= 0
                || cameraEpoch < epoch || (cameraEpoch == epoch && cameraRevision <= revision)) return false;
        block();
        epoch = cameraEpoch;
        revision = cameraRevision;
        lastCaptureNs = lastUiPoseNs = 0;
        return true;
    }

    boolean retire(Object source, long loopTicket) {
        if (!ownedBy(source, loopTicket)) return false;
        block();
        owner = null;
        loop = session = epoch = revision = 0;
        return true;
    }

    boolean prepare(Object source, long loopTicket, Tag tag, long nowNs) {
        if (!clock(nowNs) || !ownedBy(source, loopTicket) || tag == null
                || tag.session != session || tag.generation <= highestGeneration
                || tag.generation > WIRE_MAX_GENERATION || tag.epoch != epoch
                || tag.revision != revision || tag.mode == null) return false;
        block();
        highestGeneration = tag.generation;
        prepared = tag;
        deadlineNs = nowNs + STARTUP_NS;
        return true;
    }

    Ticket authorize(Object source, long loopTicket, Tag actualUiTag,
                     long cameraEpoch, long cameraRevision, long latchOrdinal,
                     long captureNs, long uiPoseNs, boolean poseValid,
                     boolean cameraVisible, boolean worldUiVisible, long nowNs) {
        if (!clock(nowNs) || !ownedBy(source, loopTicket)) return null;
        // Only one outstanding draw per owner. A new call invalidates an
        // earlier candidate even if this new frame cannot be drawn.
        outstanding = null;
        if (!beforeDeadline(nowNs) || prepared == null || !prepared.same(actualUiTag)
                || cameraEpoch != epoch || cameraRevision != revision
                || latchOrdinal <= lastOrdinal || captureNs < lastCaptureNs
                || !poseValid || !cameraVisible || !worldUiVisible
                || !fresh(captureNs, uiPoseNs, nowNs)) return null;
        outstanding = new Ticket(prepared, latchOrdinal, captureNs, uiPoseNs);
        return outstanding;
    }

    boolean canSwap(Object source, long loopTicket, Ticket ticket, long nowNs) {
        return clock(nowNs) && ownedBy(source, loopTicket)
                && ticket != null && ticket == outstanding
                && beforeDeadline(nowNs) && prepared != null && prepared.same(ticket.tag)
                && fresh(ticket.captureNs, ticket.uiPoseNs, nowNs);
    }

    /** Returns a receipt only for exactly the gated, successful EGL swap. */
    Ticket completeSwap(Object source, long loopTicket, Ticket ticket,
                        boolean succeeded, long nowNs) {
        if (!canSwap(source, loopTicket, ticket, nowNs)) return null;
        outstanding = null;
        if (!succeeded) return null;
        lastOrdinal = ticket.latchOrdinal;
        lastCaptureNs = ticket.captureNs;
        lastUiPoseNs = ticket.uiPoseNs;
        presented = true;
        deadlineNs = nowNs + WATCHDOG_NS;
        return ticket;
    }

    /** Reproject the same genuinely presented UI texture without issuing a
     * second presentation receipt or extending its deadline. Camera color may
     * have advanced in the same basis. The actual draw must still be eligible. */
    boolean canRepeat(Object source, long loopTicket, Tag actualUiTag,
                      long cameraEpoch, long cameraRevision, long latchOrdinal,
                      long captureNs, long uiPoseNs, boolean poseValid,
                      boolean cameraVisible, boolean worldUiVisible, long nowNs) {
        return clock(nowNs) && ownedBy(source, loopTicket)
                && presented && outstanding == null && beforeDeadline(nowNs)
                && prepared != null && prepared.same(actualUiTag)
                && cameraEpoch == epoch && cameraRevision == revision
                && latchOrdinal == lastOrdinal && uiPoseNs == lastUiPoseNs
                && captureNs >= lastCaptureNs && poseValid && cameraVisible && worldUiVisible
                && fresh(captureNs, uiPoseNs, nowNs);
    }

    boolean expire(long nowNs) {
        if (!clock(nowNs) || deadlineNs == 0 || nowNs < deadlineNs) return false;
        block();
        return true;
    }

    void abort() { block(); }

    boolean hasPresented() { return presented; }

    private boolean ownedBy(Object source, long loopTicket) {
        return owner != null && owner == source && loop == loopTicket;
    }
    private boolean beforeDeadline(long nowNs) {
        return nowNs > 0 && nowNs < deadlineNs;
    }
    private boolean clock(long nowNs) {
        if (nowNs <= 0 || nowNs < lastNowNs) return false;
        lastNowNs = nowNs;
        return true;
    }
    private static boolean fresh(long captureNs, long uiPoseNs, long nowNs) {
        return ProjectionFreshness.fresh(captureNs, nowNs)
                && uiPoseNs > 0 && uiPoseNs - nowNs <= POSE_FUTURE_TOLERANCE_NS
                && nowNs - uiPoseNs <= UI_MAX_AGE_NS;
    }
    private void block() {
        outstanding = null;
        prepared = null;
        presented = false;
        deadlineNs = 0;
    }
}
