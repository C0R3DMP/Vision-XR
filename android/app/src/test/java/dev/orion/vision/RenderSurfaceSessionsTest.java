package dev.orion.vision;

import static org.junit.Assert.*;
import org.junit.Test;

public class RenderSurfaceSessionsTest {
    @Test public void recreationWithSameForegroundAndSourceGetsNewSession() {
        RenderSurfaceSessions g=new RenderSurfaceSessions();
        Object h=new Object(), u=new Object(), w=new Object();
        g.beginOwner(h);
        RenderSurfaceSessions.Request firstRequest=g.reserve(h);
        RenderSurfaceSessions.Session first=g.attach(firstRequest,u,w,1);
        assertTrue(g.matches(first,h,u,w,1));
        RenderSurfaceSessions.Request secondRequest=g.reserve(h);
        assertFalse(g.isCurrent(first));
        assertFalse(g.isRequest(firstRequest));
        assertNull(g.attach(firstRequest,u,w,1));
        RenderSurfaceSessions.Session second=g.attach(secondRequest,u,w,1);
        assertTrue(second.id>first.id);
        assertFalse(g.matches(first,h,u,w,1));
        assertTrue(g.matches(second,h,u,w,1));
    }

    @Test public void destroyBeforeQueuedCreationCannotReopen() {
        RenderSurfaceSessions g=new RenderSurfaceSessions();
        Object h=new Object(), u=new Object(), w=new Object();
        g.beginOwner(h);
        RenderSurfaceSessions.Request create=g.reserve(h);
        RenderSurfaceSessions.Request destroy=g.reserve(h);
        assertTrue(g.isRequest(destroy));
        assertNull(g.attach(create,u,w,1));
        assertNull(g.current());
    }

    @Test public void lateAttachAfterMainRetiresOwnerNeverReopens() {
        RenderSurfaceSessions g=new RenderSurfaceSessions();
        Object h=new Object(), u=new Object(), w=new Object(), fresh=new Object();
        g.beginOwner(h);
        RenderSurfaceSessions.Request prior=g.reserve(h);
        RenderSurfaceSessions.Session first=g.attach(prior,u,w,1);
        assertTrue(g.endOwner(h));
        assertNull(g.attach(prior,u,w,1));
        assertFalse(g.isCurrent(first));
        g.beginOwner(fresh);
        RenderSurfaceSessions.Session second=g.attach(g.reserve(fresh),u,w,1);
        assertFalse(g.endOwner(h));
        assertNull(g.reserve(h));
        assertTrue(g.matches(second,fresh,u,w,1));
        assertNull(g.attach(prior,u,w,1));
    }

    @Test public void identityNotEqualityAndExactLifecycle() {
        RenderSurfaceSessions g=new RenderSurfaceSessions();
        Object h=new String("handler"), u=new String("texture"), w=new String("window");
        g.beginOwner(h);
        RenderSurfaceSessions.Request r=g.reserve(h);
        RenderSurfaceSessions.Session s=g.attach(r,u,w,7);
        assertTrue(g.matches(s,h,u,w,7));
        assertFalse(g.matches(s,new String("handler"),u,w,7));
        assertFalse(g.matches(s,h,new String("texture"),w,7));
        assertFalse(g.matches(s,h,u,new String("window"),7));
        assertFalse(g.matches(s,h,u,w,9));
        assertNull(g.attach(r,u,new Object(),7));
    }

    @Test public void idsDoNotResetAcrossCompositorInstances() {
        RenderSurfaceSessions a=new RenderSurfaceSessions(), b=new RenderSurfaceSessions();
        Object one=new Object(), two=new Object();
        a.beginOwner(one);
        RenderSurfaceSessions.Session old=a.attach(a.reserve(one),new Object(),new Object(),1);
        a.endOwner(one);
        b.beginOwner(two);
        RenderSurfaceSessions.Session next=b.attach(b.reserve(two),new Object(),new Object(),1);
        assertTrue(next.id>old.id);
        assertFalse(b.isCurrent(old));
    }

    @Test public void invalidAttachFailsClosedAndNewReservationRevokes() {
        RenderSurfaceSessions g=new RenderSurfaceSessions();
        Object h=new Object(), u=new Object(), w=new Object();
        assertNull(g.reserve(h));
        g.beginOwner(h);
        RenderSurfaceSessions.Request r=g.reserve(h);
        assertNull(g.attach(r,null,w,1));
        assertNull(g.attach(r,u,null,1));
        assertNull(g.attach(r,u,w,0));
        assertNull(g.current());
        RenderSurfaceSessions.Session s=g.attach(r,u,w,1);
        assertNotNull(s);
        g.reserve(h);
        assertFalse(g.isCurrent(s));
        assertNull(g.current());
    }
}
