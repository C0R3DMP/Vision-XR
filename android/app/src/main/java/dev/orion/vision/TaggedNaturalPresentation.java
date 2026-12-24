package dev.orion.vision;

import java.util.ArrayDeque;

/** Exact GL adapter for tagged Natural frames. The caller supplies observed
 * EGL/session ownership and actual latched buffers, never channel proof.
 * Legacy is unchanged until an explicit successful prepare. */
final class TaggedNaturalPresentation {
    static boolean dimensionsMatch(float eyeW,float eyeH,float dpr,int winW,int winH,
                                   int sourceW,int sourceH,int stripPx) {
        if (!Float.isFinite(eyeW) || !Float.isFinite(eyeH) || !Float.isFinite(dpr)
                || eyeW<=0 || eyeH<=0 || dpr<=0 || winW<=0 || winH<=0
                || sourceW<=0 || sourceH<=0 || stripPx<0) return false;
        double w=2.0*eyeW*dpr, h=1.0*eyeH*dpr;
        return Math.abs(winW-w)<=2.0 && Math.abs(winH-h)<=2.0
                && Math.abs(sourceW-w)<=2.0 && Math.abs(sourceH-(2*h+stripPx))<=2.0;
    }
    static final class Owner {
        final RenderSurfaceSessions.Session session;
        final Object params, cameraSource;
        final NativeCameraProjection.Frames camera;
        final NativeCameraProjection.Basis basis;
        Owner(RenderSurfaceSessions.Session session, Object params,
              Object cameraSource, NativeCameraProjection.Frames camera,
              NativeCameraProjection.Basis basis) {
            this.session=session; this.params=params; this.cameraSource=cameraSource;
            this.camera=camera; this.basis=basis;
        }
        boolean same(Owner other) {
            return other != null && session == other.session && params == other.params
                    && cameraSource == other.cameraSource && camera == other.camera && basis == other.basis;
        }
        boolean valid(NativeCameraProjection.Stamp stamp, long now) {
            return session != null && params != null && cameraSource != null
                    && camera != null && basis != null && stamp != null && stamp.basis == basis
                    && camera.isCurrent(stamp) && ProjectionFreshness.fresh(stamp.captureNs,now);
        }
    }
    static final class Draw {
        final Owner owner;
        final NativeCameraProjection.Stamp stamp;
        final GeometryPresentationGate.Tag tag;
        final long ordinal, poseNs;
        final GeometryPresentationGate.Ticket ticket;
        final boolean repeat;
        private Draw(Owner owner, NativeCameraProjection.Stamp stamp, GeometryPresentationGate.Tag tag,
                     long ordinal, long poseNs, GeometryPresentationGate.Ticket ticket, boolean repeat) {
            this.owner=owner; this.stamp=stamp; this.tag=tag; this.ordinal=ordinal;
            this.poseNs=poseNs; this.ticket=ticket; this.repeat=repeat;
        }
    }
    static final class Receipt {
        final Draw draw;
        final long presentedNs;
        private Receipt(Draw draw, long presentedNs) { this.draw=draw; this.presentedNs=presentedNs; }
    }
    private final GeometryPresentationGate gate = new GeometryPresentationGate();
    private Owner bound, prepared;
    private GeometryPresentationGate.Tag tag;
    private Draw outstanding;
    private Receipt latest;
    // Latest callback is invalidated on latch; previously actually swapped
    // receipts remain candidates briefly for channel round trips only while
    // the physical same-tag presentation stays eligible.
    private final ArrayDeque<Receipt> proofs = new ArrayDeque<>();
    private Receipt displayed;
    private NativeSpatialInputGate.Freeze inputKey;
    private static final int MAX_PROOFS = 16;
    private boolean tagged;
    private long minimumOrdinal, preparedAtNs, armedAtNs;

    synchronized boolean tagged() { return tagged; }
    synchronized boolean prepare(Owner owner, NativeCameraProjection.Stamp stamp,
                                 GeometryPresentationGate.Tag request,long latchedOrdinal,long now) {
        return prepare(owner,stamp,request,latchedOrdinal,now,null);
    }

    synchronized boolean prepare(Owner owner, NativeCameraProjection.Stamp stamp,
                                 GeometryPresentationGate.Tag request,long latchedOrdinal,long now,
                                 NativeSpatialInputGate.Freeze key) {
        if (owner == null || latchedOrdinal < 0L || !owner.valid(stamp,now) || request == null
                || request.mode != GeometryPresentationGate.Mode.NATURAL
                || request.session != owner.session.id || request.epoch != owner.basis.epoch
                || request.revision != owner.basis.revision) return false;
        if (bound == null || bound.session != owner.session) {
            if (!gate.attach(owner.session, owner.session.lifecycle, owner.session.id,
                    owner.basis.epoch,owner.basis.revision)) return false;
            bound=owner;
            invalidate();
        } else if (bound.basis != owner.basis) {
            if (!gate.replaceCamera(owner.session,owner.session.lifecycle,
                    owner.basis.epoch,owner.basis.revision)) return false;
            bound=owner;
            invalidate();
        } else if (bound.camera != owner.camera || bound.cameraSource != owner.cameraSource) {
            // A new source must have a new producer basis or render session.
            invalidate();
            return false;
        }
        if (!gate.prepare(owner.session,owner.session.lifecycle,request,now)) return false;
        tagged=true; prepared=owner; tag=request; outstanding=null;
        invalidateProofs();
        inputKey=key;
        minimumOrdinal=latchedOrdinal; preparedAtNs=now; armedAtNs=0L;
        return true;
    }

    synchronized boolean prepared(Owner owner, GeometryPresentationGate.Tag request,
                                  NativeCameraProjection.Stamp stamp,long now) {
        return prepared != null && prepared.same(owner) && tag.same(request)
                && prepared.valid(stamp,now);
    }

    /** Called at the exact main-thread prepare acknowledgement boundary.
     * Neither an already latched V2 nor a previously queued pose can acquire
     * a ticket. A fresh post-ack sample and actual newer latch are required. */
    synchronized boolean arm(Owner owner, GeometryPresentationGate.Tag request,
                             NativeCameraProjection.Stamp stamp,long now) {
        if (!prepared(owner,request,stamp,now) || armedAtNs != 0L || now < preparedAtNs || now <= 0L) return false;
        if (gate.expire(now)) { invalidate(); return false; }
        armedAtNs=now;
        return true;
    }

    /** Notify on actual successful u.latch even if compose exits before pose
     * validation: a replaced buffer must not authorize a delayed receipt. */
    synchronized void onNewLatch(long ordinal) {
        if (latest != null && latest.draw.ordinal != ordinal) latest=null;
        outstanding=null;
    }

    synchronized void invalidateExact(Owner owner, GeometryPresentationGate.Tag request) {
        if (prepared != null && prepared.same(owner) && tag.same(request)) invalidate();
    }

    synchronized Draw authorize(Owner owner, NativeCameraProjection.Stamp stamp,
                                long uiGeneration,long ordinal,long poseNs,
                                boolean poseValid,boolean cameraVisible,boolean worldUiVisible,long now) {
        outstanding=null;
        if (gate.expire(now)) { invalidate(); return null; }
        if (prepared == null || !prepared.same(owner) || !prepared.valid(stamp,now)) {
            invalidate(); return null;
        }
        if (armedAtNs <= 0L || ordinal <= minimumOrdinal || poseNs < armedAtNs ||
                uiGeneration != tag.generation || !poseValid || !cameraVisible || !worldUiVisible) {
            // A bad *new* actual latch cannot reuse a previously valid receipt.
            invalidateProofs();
            return null;
        }
        GeometryPresentationGate.Ticket ticket=gate.authorize(owner.session,owner.session.lifecycle,
                tag,stamp.basis.epoch,stamp.basis.revision,ordinal,stamp.captureNs,poseNs,
                poseValid,cameraVisible,worldUiVisible,now);
        boolean repeat = ticket==null && latest!=null
                && gate.canRepeat(owner.session,owner.session.lifecycle,tag,
                    stamp.basis.epoch,stamp.basis.revision,ordinal,stamp.captureNs,poseNs,
                    poseValid,cameraVisible,worldUiVisible,now);
        if (ticket==null && !repeat) return null;
        outstanding=new Draw(owner,stamp,tag,ordinal,poseNs,ticket,repeat);
        return outstanding;
    }

    synchronized boolean canSwap(Draw draw,Owner actual,NativeCameraProjection.Stamp stamp,long now) {
        if (draw==null || draw!=outstanding || prepared==null || !prepared.same(actual)
                || draw.stamp!=stamp || !prepared.valid(stamp,now) || !tag.same(draw.tag)) return false;
        return draw.repeat
                ? gate.canRepeat(actual.session,actual.session.lifecycle,tag,
                  stamp.basis.epoch,stamp.basis.revision,draw.ordinal,stamp.captureNs,draw.poseNs,
                  true,true,true,now)
                : gate.canSwap(actual.session,actual.session.lifecycle,draw.ticket,now);
    }

    synchronized Receipt complete(Draw draw,Owner actual,NativeCameraProjection.Stamp stamp,
                                  boolean success,long now) {
        if (!canSwap(draw,actual,stamp,now) || !success) {
            outstanding=null;
            // Do not allow an earlier proof to survive a failed tagged swap.
            invalidateProofs();
            return null;
        }
        outstanding=null;
        if (draw.repeat) return null;
        if (gate.completeSwap(actual.session,actual.session.lifecycle,draw.ticket,true,now)==null) {
            invalidateProofs(); return null;
        }
        latest=new Receipt(draw,now);
        displayed=latest;
        if (proofs.size() == MAX_PROOFS) proofs.removeFirst();
        proofs.addLast(latest);
        return latest;
    }

    /** Main-thread callback must additionally recheck live EGL/params/gyro
     * ownership and current input drain. No proof from a prior swap is reused. */
    synchronized boolean receiptCurrent(Receipt receipt,Owner actual,long now) {
        return receipt!=null && receipt==latest && prepared!=null && prepared.same(actual)
                && prepared.valid(receipt.draw.stamp,now)
                && now>=receipt.presentedNs && now-receipt.presentedNs<GeometryPresentationGate.WATCHDOG_NS
                && receipt.draw.poseNs>0L && receipt.draw.poseNs-now<=GeometryPresentationGate.POSE_FUTURE_TOLERANCE_NS
                && now-receipt.draw.poseNs<=GeometryPresentationGate.UI_MAX_AGE_NS;
    }

    /** Match channel identity to retained *actual* successful swap proof.
     * The caller must also check current EGL, params, camera and gyro owner.
     * No caller-provided timing/visibility values become a proof. */
    synchronized NativeSpatialInputGate.OpenAck openOrRefresh(
            NativeSpatialInputGate input, NativeSpatialInputGate.Freeze key,
            Owner actual, GeometryPresentationGate.Tag request,
            long ordinal, long captureNs, long poseNs, long presentedNs, long now) {
        if (input == null || key == null || key != inputKey || prepared == null
                || !prepared.same(actual) || !tag.same(request) || displayed == null
                || !proofFresh(displayed,now)) return null;
        for (Receipt candidate : proofs) {
            Draw d=candidate.draw;
            if (d.ordinal != ordinal || d.stamp.captureNs != captureNs || d.poseNs != poseNs
                    || candidate.presentedNs != presentedNs || !proofFresh(candidate,now)) continue;
            NativeSpatialInputGate.Proof proof = new NativeSpatialInputGate.Proof(
                    d.tag.session,d.tag.generation,d.tag.epoch,d.tag.revision,d.ordinal,
                    d.stamp.captureNs,d.poseNs,candidate.presentedNs,true);
            return input.openOrRefresh(key,proof,now);
        }
        return null;
    }

    private boolean proofFresh(Receipt r,long now) {
        return r != null && prepared != null && prepared.same(r.draw.owner)
                && tag.same(r.draw.tag) && prepared.valid(r.draw.stamp,now)
                && now >= r.presentedNs && now-r.presentedNs < GeometryPresentationGate.WATCHDOG_NS
                && r.draw.poseNs > 0 && r.draw.poseNs-now <= GeometryPresentationGate.POSE_FUTURE_TOLERANCE_NS
                && now-r.draw.poseNs <= GeometryPresentationGate.UI_MAX_AGE_NS;
    }

    /** Call before swapping any ineligible tagged frame, or on owner loss.
     * A latched replacement alone is not physically displayed yet. */
    synchronized void invalidateProofs() {
        latest=null;
        displayed=null;
        proofs.clear();
    }

    synchronized void invalidate() {
        prepared=null; tag=null; outstanding=null; latest=null; armedAtNs=0L; preparedAtNs=0L; minimumOrdinal=0L;
        gate.abort();
        // tagged stays true; no implicit V1 rollback after explicit prepare.
    }
}
