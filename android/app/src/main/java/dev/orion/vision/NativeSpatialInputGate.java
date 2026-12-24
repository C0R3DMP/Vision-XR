package dev.orion.vision;

import java.util.Map;
import java.util.concurrent.atomic.AtomicLong;

/**
 * Shared WebView/external input fence, independent of an EGL render owner.
 * Legacy starts admitted. First freeze retires every previous permit.
 * Only a native-proven presentation can open a drained tagged lease.
 * R28 has no production presentation provider yet.
 */
public final class NativeSpatialInputGate {
    private static final AtomicLong IDS = new AtomicLong();
    static final long MAX_EPOCH = 0xFFFFFFFFFFFFL;
    public final long bridgeSession = IDS.incrementAndGet();

    public static final class Freeze {
        final long session, epoch;
        private Freeze(long session, long epoch) {
            this.session = session; this.epoch = epoch;
        }
    }
    public static final class Permit {
        final Freeze freeze;
        final Proof tag;
        private Permit(Freeze freeze, Proof tag) { this.freeze = freeze; this.tag = tag; }
        boolean legacy() { return freeze == null; }
    }
    /** Construct only from an actual compositor swap receipt, not channel args. */
    public static final class Proof {
        final long renderSession, generation, cameraEpoch, revision, ordinal;
        final long captureNs, uiPoseNs, presentedNs;
        final boolean visible;
        // R28 only models the future tagged Natural path, not Frustum.
        final String mode = "natural";
        Proof(long renderSession, long generation, long cameraEpoch, long revision,
              long ordinal, long captureNs, long uiPoseNs, long presentedNs, boolean visible) {
            this.renderSession=renderSession; this.generation=generation;
            this.cameraEpoch=cameraEpoch; this.revision=revision; this.ordinal=ordinal;
            this.captureNs=captureNs; this.uiPoseNs=uiPoseNs; this.presentedNs=presentedNs;
            this.visible=visible;
        }
        boolean sameTag(Proof other) {
            return other!=null && renderSession==other.renderSession && generation==other.generation
                    && cameraEpoch==other.cameraEpoch && revision==other.revision && mode.equals(other.mode);
        }
        long deadline(long now) {
            if (!visible || renderSession <= 0 || generation <= 0 || generation > MAX_EPOCH
                    || cameraEpoch <= 0 || revision <= 0 || ordinal <= 0
                    || captureNs <= 0 || captureNs > now || now-captureNs > 350_000_000L
                    || uiPoseNs <= 0 || uiPoseNs-now > 500L || now-uiPoseNs > 500_000_000L
                    || presentedNs <= 0 || presentedNs > now || now-presentedNs >= 650_000_000L
                    || now > Long.MAX_VALUE-650_000_001L) return 0L;
            return Math.min(Math.min(captureNs+350_000_001L, uiPoseNs+500_000_001L),
                    presentedNs+650_000_000L);
        }
    }

    private enum State { LEGACY, FROZEN, OPEN, RETIRED, DISPOSED }
    private State state = State.LEGACY;
    private Freeze freeze;
    private Permit permit = new Permit(null, null);
    private Permit retiredPermit;
    private Proof latest;
    private boolean webDrained, externalDrained;
    private long highestEpoch, deadlineNs, lastNowNs;

    static Long exactPositive(Object value) {
        if (!(value instanceof Integer) && !(value instanceof Long)) return null;
        long result = ((Number)value).longValue();
        return result > 0 ? result : null;
    }

    synchronized boolean legacy() { return state == State.LEGACY; }

    synchronized Freeze freeze(long session, long epoch) {
        if (state == State.DISPOSED || session != bridgeSession || epoch <= 0 ||
                epoch > MAX_EPOCH || epoch < highestEpoch) return null;
        if (epoch == highestEpoch) return state == State.FROZEN ? freeze : null;
        highestEpoch = epoch;
        permit = null; retiredPermit = null; latest = null; deadlineNs = 0; webDrained = externalDrained = false;
        freeze = new Freeze(session, epoch);
        state = State.FROZEN;
        return freeze;
    }

    synchronized boolean isFrozen(Freeze key) {
        return key != null && state == State.FROZEN && freeze == key;
    }

    synchronized boolean ackWeb(Freeze key) {
        if (!isFrozen(key)) return false;
        webDrained = true;
        return true;
    }
    synchronized boolean ackExternal(Freeze key) {
        if (!isFrozen(key)) return false;
        externalDrained = true;
        return true;
    }
    synchronized boolean drained(Freeze key) {
        return isFrozen(key) && webDrained && externalDrained;
    }

    synchronized Freeze drainedExact(long session, long epoch) {
        return freeze != null && freeze.session == session && freeze.epoch == epoch
                && drained(freeze) ? freeze : null;
    }

    synchronized boolean open(Freeze key, Proof proof, long now) {
        if (!drained(key) || proof == null || !clock(now)) return false;
        final long end = proof.deadline(now);
        if (end <= now) return false;
        latest = proof;
        deadlineNs = end;
        permit = new Permit(key, proof);
        state = State.OPEN;
        return true;
    }

    synchronized boolean refresh(Permit expected, Proof proof, long now) {
        if (!permits(expected, now) || expected.legacy() || proof == null ||
                !latest.sameTag(proof) || proof.ordinal <= latest.ordinal ||
                proof.captureNs < latest.captureNs || proof.presentedNs < latest.presentedNs) return false;
        long end = proof.deadline(now);
        if (end <= now) return false;
        latest = proof;
        deadlineNs = end;
        return true;
    }

    synchronized Permit legacyPermit() { return state == State.LEGACY ? permit : null; }

    /** Validate the exact tagged envelope without trusting any caller deadline. */
    synchronized Permit admit(Map<?,?> args, long now) {
        if (!args.containsKey("spatial")) return legacyPermit();
        Object value=args.get("spatial");
        if (!(value instanceof Map)) return null;
        Map<?,?> t=(Map<?,?>) value;
        Long session=exactPositive(t.get("bridgeSession")), epoch=exactPositive(t.get("epoch"));
        Long render=exactPositive(t.get("renderSession")), generation=exactPositive(t.get("generation"));
        Long camera=exactPositive(t.get("cameraEpoch")), revision=exactPositive(t.get("cameraRevision"));
        if (session==null || epoch==null || render==null || generation==null || camera==null || revision==null ||
                session!=bridgeSession || state!=State.OPEN || freeze.epoch!=epoch ||
                latest.renderSession!=render || latest.generation!=generation ||
                latest.cameraEpoch!=camera || latest.revision!=revision || !latest.mode.equals(t.get("mode"))) return null;
        return permits(permit,now)?permit:null;
    }

    synchronized boolean permits(Permit expected, long now) {
        if (expected == null || permit != expected) return false;
        if (state == State.LEGACY) return expected.legacy();
        if (state != State.OPEN) return false;
        if (!clock(now) || now >= deadlineNs) {
            retireTagged();
            return false;
        }
        return true;
    }

    /** An old timer must not cancel a newer owner. The exact expired
     * permit is retained until superseded, including if an admission call
     * discovered expiry just before the Handler watchdog woke up. */
    synchronized Long deadlineFor(Permit expected) {
        return state == State.OPEN && permit == expected ? deadlineNs : null;
    }
    synchronized boolean expireIfOwner(Permit expected, long now) {
        if (expected == null) return false;
        if (state == State.RETIRED) return retiredPermit == expected;
        if (state != State.OPEN || permit != expected) return false;
        if (!clock(now) || now >= deadlineNs) {
            retireTagged();
            return true;
        }
        return false;
    }

    private boolean clock(long now) {
        if (now <= 0 || now < lastNowNs) return false;
        lastNowNs = now;
        return true;
    }

    synchronized void retireTagged() {
        if (state == State.LEGACY || state == State.DISPOSED) return;
        retiredPermit = permit != null ? permit : retiredPermit;
        state = State.RETIRED;
        permit = null; latest = null; deadlineNs = 0;
        webDrained = externalDrained = false;
    }

    synchronized void dispose() {
        state = State.DISPOSED; permit = null; retiredPermit = null; latest = null;
        deadlineNs = 0; webDrained = externalDrained = false;
    }
}
