package dev.orion.vision;

import static org.junit.Assert.*;
import java.util.HashMap;
import java.util.Map;
import org.junit.Test;

public class CalibratedHandRevisionTest {
    private static Map<String,Object> lens() {
        Map<String,Object> packet=new HashMap<>();
        packet.put("source","arcore-rear-upright");
        packet.put("captureNs","100");
        packet.put("epoch","3");
        packet.put("revision","1");
        packet.put("xSlope",1.0);
        packet.put("ySlope",1.2);
        packet.put("xCenter",.5);
        packet.put("yCenter",.5);
        Map<String,Object> lens=new HashMap<>();
        lens.put("viewportBasis",packet);
        lens.put("projectionInputEpoch","3");
        lens.put("projectionInputRevision","1");
        lens.put("view",Map.of("width",1920,"height",1080,"fx",900,"fy",900,"cx",960,"cy",540));
        return lens;
    }
    @Test public void exactHandSnapshotRequiresProducerRevisionEpochAndCapture() {
        Map<String,Object> l=lens();
        ViewportHandMap m=ViewportHandMap.fromLens(l,100L);
        assertNotNull(m);
        assertEquals(3L,m.epoch);
        assertEquals(1L,m.revision);
        assertEquals(100L,m.timestampNs);
        assertNull(ViewportHandMap.fromLens(l,101L));
        l.put("projectionInputRevision","2");
        assertNull(ViewportHandMap.fromLens(l,100L));
        l.remove("projectionInputRevision");
        assertNull(ViewportHandMap.fromLens(l,100L));
        l.put("projectionInputRevision","1");
        l.put("projectionInputEpoch","2");
        assertNull(ViewportHandMap.fromLens(l,100L));
    }

    @Test public void hiddenColorDoesNotRequireAColorStampForHandBasis() {
        NativeCameraProjection.Frames f=new NativeCameraProjection.Frames();
        f.reset();f.reset();long epoch=f.reset();
        NativeCameraProjection.Basis b=f.bind(epoch,NativeCameraProjectionStampTest.projection(),1,1920,1080,"0");
        assertNotNull(b);
        assertNull(f.findStamp(100L));
        assertNotNull(ViewportHandMap.fromLens(lens(),100L));
    }

    @Test public void inactiveHandOwnerCannotSatisfyFreshnessEvenInSameCameraEpoch() {
        CalibratedHandFeed<java.util.concurrent.atomic.AtomicBoolean> feed=new CalibratedHandFeed<>();
        java.util.concurrent.atomic.AtomicBoolean old=new java.util.concurrent.atomic.AtomicBoolean(true);
        assertTrue(feed.publish(3,1,100,old));
        assertSame(old,feed.latestActive(java.util.concurrent.atomic.AtomicBoolean::get));
        old.set(false);
        assertNull(feed.latestActive(java.util.concurrent.atomic.AtomicBoolean::get));
        java.util.concurrent.atomic.AtomicBoolean replacement=new java.util.concurrent.atomic.AtomicBoolean(true);
        assertTrue(feed.publish(3,1,101,replacement));
        assertSame(replacement,feed.latestActive(java.util.concurrent.atomic.AtomicBoolean::get));
    }

    @Test public void handFeedOrdersRevisionAndRejectsOldCallbacks() {
        CalibratedHandFeed<String> feed=new CalibratedHandFeed<>();
        assertTrue(feed.publish(3,1,100,"first"));
        assertFalse(feed.publish(3,1,100,"duplicate"));
        assertTrue(feed.publish(3,2,101,"new revision"));
        assertFalse(feed.publish(3,1,102,"old revision"));
        assertFalse(feed.publish(2,2,900,"old epoch"));
        assertEquals("new revision",feed.latest());
        assertTrue(feed.publish(4,1,99,"new epoch"));
        feed.close();
        assertFalse(feed.publish(5,1,200,"late"));
        assertNull(feed.latest());
    }
}
