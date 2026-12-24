package dev.orion.vision;

import static org.junit.Assert.*;
import org.junit.Test;

public class GeometryPresentationGateTest {
    private static final long T = 2_000_000_000L;
    private final GeometryPresentationGate g = new GeometryPresentationGate();
    private final Object owner = new Object();
    private final GeometryPresentationGate.Tag natural = tag(1, 1, 1, 1, GeometryPresentationGate.Mode.NATURAL);
    private final GeometryPresentationGate.Tag candidate = tag(1, 2, 1, 1, GeometryPresentationGate.Mode.CAMERA_FRUSTUM);
    private static GeometryPresentationGate.Tag tag(long s,long n,long e,long r,GeometryPresentationGate.Mode m) {
        return new GeometryPresentationGate.Tag(s,n,e,r,m);
    }
    private void attach() { assertTrue(g.attach(owner, 1, 1, 1, 1)); }
    private GeometryPresentationGate.Ticket draw(GeometryPresentationGate.Tag t,long n,long now) {
        return g.authorize(owner,1,t,1,1,n,now,now,true,true,true,now);
    }
    @Test public void candidateNeedsPrepareAndExactUiTag() {
        attach();
        assertNull(draw(candidate,1,T));
        assertTrue(g.prepare(owner,1,candidate,T));
        assertNull(draw(natural,1,T));
        GeometryPresentationGate.Ticket d = draw(candidate,1,T);
        assertNotNull(d);
        assertTrue(g.canSwap(owner,1,d,T));
        assertSame(d,g.completeSwap(owner,1,d,true,T));
        assertTrue(g.hasPresented());
        assertNull(draw(candidate,1,T));
    }
    @Test public void unsuccessfulSwapCannotCommitAndTicketCannotBeReused() {
        attach(); assertTrue(g.prepare(owner,1,natural,T));
        GeometryPresentationGate.Ticket d=draw(natural,1,T);
        assertNull(g.completeSwap(owner,1,d,false,T));
        assertFalse(g.hasPresented());
        assertNull(g.completeSwap(owner,1,d,true,T));
        assertNotNull(g.completeSwap(owner,1,draw(natural,1,T),true,T));
    }
    @Test public void cameraChangeBetweenDrawAndSwapRevokesTicket() {
        attach(); assertTrue(g.prepare(owner,1,candidate,T));
        GeometryPresentationGate.Ticket d=draw(candidate,1,T);
        assertTrue(g.replaceCamera(owner,1,2,1));
        assertFalse(g.canSwap(owner,1,d,T));
        assertNull(g.completeSwap(owner,1,d,true,T));
        assertFalse(g.prepare(owner,1,candidate,T));
    }
    @Test public void oldSourceAndLoopNeverAuthorizeOrPresent() {
        attach(); assertTrue(g.prepare(owner,1,natural,T));
        GeometryPresentationGate.Ticket d=draw(natural,1,T);
        Object replacement=new Object();
        assertTrue(g.attach(replacement,2,2,1,1));
        assertFalse(g.retire(owner,1));
        assertNull(g.completeSwap(owner,1,d,true,T));
        assertFalse(g.prepare(replacement,2,natural,T));
        assertFalse(g.attach(owner,1,1,1,1));
    }
    @Test public void rollbackHasNewGenerationAndInvalidatesCandidate() {
        attach(); assertTrue(g.prepare(owner,1,candidate,T));
        GeometryPresentationGate.Ticket d=draw(candidate,1,T);
        assertFalse(g.prepare(owner,1,natural,T));
        GeometryPresentationGate.Tag rollback=tag(1,3,1,1,GeometryPresentationGate.Mode.NATURAL);
        assertTrue(g.prepare(owner,1,rollback,T));
        assertNull(g.completeSwap(owner,1,d,true,T));
        assertNull(draw(candidate,1,T));
        assertNotNull(g.completeSwap(owner,1,draw(rollback,1,T),true,T));
    }
    @Test public void staleFutureAndInvalidOrHiddenFramesRejected() {
        attach(); assertTrue(g.prepare(owner,1,natural,T));
        long old=T-ProjectionFreshness.MAX_AGE_NS-1;
        assertNull(g.authorize(owner,1,natural,1,1,1,old,T,true,true,true,T));
        assertNull(g.authorize(owner,1,natural,1,1,1,T+1,T,true,true,true,T));
        assertNull(g.authorize(owner,1,natural,1,1,1,T,T+501,true,true,true,T));
        assertNull(g.authorize(owner,1,natural,1,1,1,T,T,false,true,true,T));
        assertNull(g.authorize(owner,1,natural,1,1,1,T,T,true,false,true,T));
        assertNull(g.authorize(owner,1,natural,1,1,1,T,T,true,true,false,T));
        assertNull(g.authorize(owner,1,natural,1,2,1,T,T,true,true,true,T));
        assertNotNull(draw(natural,1,T));
    }
    @Test public void deadlineAndGenerationExhaustionFailClosed() {
        attach(); assertTrue(g.prepare(owner,1,natural,T));
        assertTrue(g.expire(T+GeometryPresentationGate.STARTUP_NS));
        assertNull(draw(natural,1,T+GeometryPresentationGate.STARTUP_NS));
        long t=T+GeometryPresentationGate.STARTUP_NS;
        assertFalse(g.prepare(owner,1,tag(1,GeometryPresentationGate.WIRE_MAX_GENERATION+1,1,1,GeometryPresentationGate.Mode.NATURAL),t));
        assertTrue(g.prepare(owner,1,tag(1,GeometryPresentationGate.WIRE_MAX_GENERATION,1,1,GeometryPresentationGate.Mode.NATURAL),t));
        g.abort();
        assertFalse(g.prepare(owner,1,candidate,t));
    }
    @Test public void laterCandidateInvalidatesPriorOutstandingAndClockNeverRewinds() {
        attach(); assertTrue(g.prepare(owner,1,natural,T));
        GeometryPresentationGate.Ticket first=draw(natural,1,T);
        GeometryPresentationGate.Ticket second=draw(natural,2,T+10);
        assertFalse(g.canSwap(owner,1,first,T+10));
        assertFalse(g.canSwap(owner,1,second,T));
        assertSame(second,g.completeSwap(owner,1,second,true,T+10));
        assertTrue(g.expire(T+10+GeometryPresentationGate.WATCHDOG_NS));
        assertFalse(g.hasPresented());
    }
}
