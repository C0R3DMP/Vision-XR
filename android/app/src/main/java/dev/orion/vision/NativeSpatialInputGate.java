package dev.orion.vision;

import java.util.Map;
import java.util.concurrent.atomic.AtomicLong;
import java.util.function.BooleanSupplier;
import java.util.function.LongSupplier;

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
    /** Exact synchronous input-dispatch reservation. Admission linearizes
     * under the gate; Android callbacks execute outside the monitor. Old
     * reservations survive freeze/retirement until their owner finishes. */
    static final class Dispatch {
        private final NativeSpatialInputGate gate;
        private boolean finished;
        private Dispatch(NativeSpatialInputGate gate) { this.gate=gate; }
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
        boolean sameTag(GeometryPresentationGate.Tag tag) {
            return tag != null && tag.mode == GeometryPresentationGate.Mode.NATURAL
                    && renderSession == tag.session && generation == tag.generation
                    && cameraEpoch == tag.epoch && revision == tag.revision;
        }
        boolean sameReceipt(Proof other) {
            return sameTag(other) && ordinal == other.ordinal && captureNs == other.captureNs
                    && uiPoseNs == other.uiPoseNs && presentedNs == other.presentedNs && visible == other.visible;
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

    /** Exact native admission acknowledgement. Deadline comes from the proof,
     * not from an untrusted channel request. */
    static final class OpenAck {
        final Permit permit;
        final Proof proof;
        final long deadlineNs;
        private OpenAck(Permit permit, Proof proof, long deadlineNs) {
            this.permit=permit; this.proof=proof; this.deadlineNs=deadlineNs;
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
    private BooleanSupplier renderValidity;
    private int dispatches;
    private boolean trialArmed, trialEnding;
    private final LongSupplier nativeClock;

    public NativeSpatialInputGate() { this(null); }
    /** Production supplies SystemClock.elapsedRealtimeNanos. Reading it
     * inside the gate avoids reordered pre-sampled cross-thread timestamps.
     * Host tests may retain the explicit-time deterministic API. */
    public NativeSpatialInputGate(LongSupplier nativeClock) { this.nativeClock=nativeClock; }

    private long nowInsideLock(long fallback) {
        if (nativeClock == null) return fallback;
        try { return nativeClock.getAsLong(); }
        catch (RuntimeException e) { return 0L; }
    }

    static Long exactPositive(Object value) {
        if (!(value instanceof Integer) && !(value instanceof Long)) return null;
        long result = ((Number)value).longValue();
        return result > 0 ? result : null;
    }

    synchronized boolean legacy() { return state == State.LEGACY; }

    synchronized boolean armTrial(long session) {
        if (session != bridgeSession || state != State.LEGACY || trialArmed || trialEnding) return false;
        trialArmed = true;
        return true;
    }

    synchronized boolean trialArmed() { return trialArmed; }
    synchronized boolean trialEnding() { return trialEnding; }

    /** Terminal drain key. No channel request may supersede or thaw it. */
    synchronized Freeze endTrial(long session) {
        if (session != bridgeSession || !trialArmed || trialEnding || state == State.DISPOSED) return null;
        trialEnding = true;
        highestEpoch = Math.min(MAX_EPOCH, highestEpoch + 1);
        permit = null; retiredPermit = null; latest = null; deadlineNs = 0;
        webDrained = externalDrained = false; renderValidity = null;
        freeze = new Freeze(session, highestEpoch);
        state = State.FROZEN;
        return freeze;
    }


    synchronized Freeze freeze(long session, long epoch) {
        if (trialEnding || state == State.DISPOSED || session != bridgeSession || epoch <= 0 ||
                epoch > MAX_EPOCH || epoch < highestEpoch) return null;
        if (epoch == highestEpoch) return state == State.FROZEN ? freeze : null;
        highestEpoch = epoch;
        permit = null; retiredPermit = null; latest = null; deadlineNs = 0; webDrained = externalDrained = false;
        renderValidity = null;
        freeze = new Freeze(session, epoch);
        state = State.FROZEN;
        return freeze;
    }

    synchronized boolean isFrozen(Freeze key) {
        return key != null && state == State.FROZEN && freeze == key;
    }

    synchronized boolean ackWeb(Freeze key) {
        if (!isFrozen(key) || !dispatchIdle()) return false;
        webDrained = true;
        return true;
    }
    synchronized boolean ackExternal(Freeze key) {
        if (!isFrozen(key)) return false;
        externalDrained = true;
        return true;
    }
    synchronized boolean drained(Freeze key) {
        return !trialEnding && isFrozen(key) && webDrained && externalDrained && dispatchIdle() && ownerValid();
    }

    synchronized Freeze drainedExact(long session, long epoch) {
        return freeze != null && freeze.session == session && freeze.epoch == epoch
                && drained(freeze) ? freeze : null;
    }

    /** Bind one immutable owner predicate to one still-frozen key.
     * Predicate must be nonblocking and must not call presentation/gate
     * methods (the gate holds its monitor during the check). */
    synchronized boolean bindRenderValidity(Freeze key, BooleanSupplier check) {
        if (!isFrozen(key) || check == null || renderValidity != null) return false;
        renderValidity = check;
        return ownerValid();
    }

    private boolean ownerValid() {
        if (renderValidity == null) return true;
        boolean valid;
        try { valid = renderValidity.getAsBoolean(); }
        catch (RuntimeException e) { valid = false; }
        if (!valid) retireTagged();
        return valid;
    }

    /** Prepare still requires drained(key); continuing rendering may own
     * that exact closed preparation OR its actual matching open permit. */
    synchronized boolean ownsRender(Freeze key, GeometryPresentationGate.Tag tag, long now) {
        if (key == null || key != freeze || tag == null ||
                tag.mode != GeometryPresentationGate.Mode.NATURAL) return false;
        if (state == State.FROZEN) return ownerValid() && drained(key);
        return state == State.OPEN && latest.sameTag(tag) && permits(permit, now);
    }

    /** Only called with a native broker's actual successful swap proof. A
     * repeated exact receipt is an idempotent return, not a deadline renewal. */
    synchronized OpenAck openOrRefresh(Freeze key, Proof proof, long now) {
        if (key == null || key != freeze || proof == null) return null;
        if (state == State.FROZEN) {
            if (!open(key, proof, now)) return null;
        } else if (state == State.OPEN) {
            if (!permits(permit, now) || !latest.sameTag(proof)) return null;
            if (!latest.sameReceipt(proof) && !refresh(permit, proof, now)) return null;
        } else return null;
        return new OpenAck(permit, latest, deadlineNs);
    }

    synchronized boolean open(Freeze key, Proof proof, long now) {
        now = nowInsideLock(now);
        if (!drained(key) || proof == null || !ownerValid() || !clock(now)) return false;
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
                proof.captureNs < latest.captureNs || proof.uiPoseNs < latest.uiPoseNs || proof.presentedNs < latest.presentedNs) return false;
        now = nowInsideLock(now);
        if (!clock(now) || !ownerValid() || now >= deadlineNs) {
            retireTagged();
            return false;
        }
        long end = proof.deadline(now);
        if (end <= now) return false;
        latest = proof;
        deadlineNs = end;
        return true;
    }

    synchronized Permit legacyPermit() { return state == State.LEGACY ? permit : null; }

    /** Admission and retirement have one linearization point. Do not hold
     * this monitor during the actual synchronous platform dispatch. */
    synchronized Dispatch beginDispatch(Permit expected, long now) {
        if (!permits(expected,now) || dispatches == Integer.MAX_VALUE) return null;
        Dispatch token=new Dispatch(this);
        dispatches++;
        return token;
    }

    /** Release even on platform exceptions, exactly once. Foreign and
     * duplicate completions cannot acknowledge another admission. */
    synchronized boolean finishDispatch(Dispatch token) {
        if (token == null || token.gate != this || token.finished) return false;
        token.finished=true;
        dispatches--;
        return true;
    }

    synchronized boolean dispatchIdle() { return dispatches == 0; }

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
        now = nowInsideLock(now);
        if (!ownerValid() || !clock(now) || now >= deadlineNs) {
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
        now = nowInsideLock(now);
        if (!ownerValid() || !clock(now) || now >= deadlineNs) {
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

    /** Retire only the original key, never a superseding freeze/open. The
     * retired permit can identify delayed owner-specific native cancellation. */
    synchronized Permit retireExact(Freeze key) {
        if (key == null || key != freeze || state == State.LEGACY || state == State.DISPOSED) return null;
        retireTagged();
        return retiredPermit;
    }

    synchronized boolean isCurrentAck(OpenAck ack, long now) {
        return ack != null && permits(ack.permit,now) && latest.sameReceipt(ack.proof)
                && deadlineNs == ack.deadlineNs;
    }

    synchronized Permit permitFor(Freeze key) {
        return key != null && key == freeze && state == State.OPEN ? permit : null;
    }

    synchronized boolean isRetiredPermit(Permit expected) {
        return expected != null && state == State.RETIRED && retiredPermit == expected;
    }

    synchronized void retireTagged() {
        if (trialEnding || state == State.LEGACY || state == State.DISPOSED) return;
        retiredPermit = permit != null ? permit : retiredPermit;
        state = State.RETIRED;
        renderValidity = null;
        permit = null; latest = null; deadlineNs = 0;
        webDrained = externalDrained = false;
    }

    synchronized void dispose() {
        state = State.DISPOSED; renderValidity = null; permit = null; retiredPermit = null; latest = null;
        deadlineNs = 0; webDrained = externalDrained = false;
    }
}
