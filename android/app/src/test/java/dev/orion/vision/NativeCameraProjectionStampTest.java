package dev.orion.vision;

import static org.junit.Assert.*;
import org.junit.Test;

public class NativeCameraProjectionStampTest {
    static NativeCameraProjection projection() {
        float[] p = new float[16];
        p[0] = 2f; p[5] = 3f; p[10] = -1f; p[11] = -1f; p[14] = -.2f;
        NativeCameraProjection result = NativeCameraProjection.fromGl(p);
        assertNotNull(result);
        return result;
    }

    @Test public void producerBasisIsImmutableWithinEpochAndCopiedIntoEachStamp() {
        NativeCameraProjection.Frames f = new NativeCameraProjection.Frames();
        long epoch = f.reset();
        NativeCameraProjection p = projection();
        NativeCameraProjection.Basis b = f.bind(epoch, p, 1, 1920, 1080, "0");
        assertNotNull(b);
        assertSame(p,b.projection);
        assertEquals(epoch,b.epoch);
        assertEquals(1L,b.revision);
        assertEquals(1920,b.width);
        assertEquals(1080,b.height);
        assertEquals(1,b.rotation);
        assertEquals("0",b.cameraId);
        assertNull(f.bind(epoch,projection(),1,1920,1080,"0"));
        NativeCameraProjection.Stamp one=f.publish(b,100);
        NativeCameraProjection.Stamp two=f.publish(b,101);
        assertSame(b,one.basis);
        assertSame(b,two.basis);
        assertSame(one,f.findStamp(100));
        assertTrue(f.isCurrent(one));
        assertTrue(f.isCurrent(two));
    }

    @Test public void pauseWhileProducerCallbackBlockedCannotMintNewEpoch() {
        NativeCameraProjection.Frames f = new NativeCameraProjection.Frames();
        long expected=f.reset();
        NativeCameraProjection.Basis b=f.bind(expected,projection(),1,10,10,"0");
        long paused=f.reset();
        assertEquals(0L,f.resetIfCurrent(expected));
        assertEquals(paused,f.generation());
        assertNull(f.publish(b,100));
        assertNull(f.bind(expected,projection(),1,10,10,"0"));
        assertEquals(paused+1,f.resetIfCurrent(paused));
    }

    @Test public void duplicateTimestampAndOldDiscardCannotDeleteReplacement() {
        NativeCameraProjection.Frames f = new NativeCameraProjection.Frames();
        NativeCameraProjection p=projection();
        NativeCameraProjection.Basis first=f.bind(f.reset(),p,1,10,10,"0");
        NativeCameraProjection.Stamp old=f.publish(first,100);
        assertNull(f.publish(first,100));
        assertSame(old,f.findStamp(100));
        NativeCameraProjection.Basis next=f.bind(f.reset(),p,1,10,10,"0");
        assertNull(f.publish(next,100)); // same timestamp across epoch rejected
        NativeCameraProjection.Stamp current=f.publish(next,101);
        f.discard(old);
        assertSame(current,f.findStamp(101));
        assertFalse(f.isCurrent(old));
        f.discard(current);
        assertNull(f.findStamp(101));
        assertFalse(f.isCurrent(current));
    }

    @Test public void unchangedLatchNeverResolvesMissingOrRetiredStampLater() {
        NativeCameraProjection.Frames f=new NativeCameraProjection.Frames();
        NativeCameraProjection.Basis b=f.bind(f.reset(),projection(),1,10,10,"0");
        Object source=new Object();
        NativeCameraProjection.Latched latch=new NativeCameraProjection.Latched();
        latch.capture(f,source,100);
        NativeCameraProjection.Stamp first=f.publish(b,100);
        // A timestamp appearing after the latch must not re-label that frame.
        assertNull(latch.current(f,source));
        latch.capture(f,source,100);
        assertSame(first,latch.current(f,source));
        assertNull(latch.current(f,new Object()));
        NativeCameraProjection.Basis next=f.bind(f.reset(),projection(),1,10,10,"0");
        assertNull(f.publish(next,100));
        f.publish(next,101);
        assertNull(latch.current(f,source));
        latch.capture(f,source,101);
        assertSame(next,latch.current(f,source).basis);
        latch.clear();
        assertNull(latch.current(f,source));
    }

    @Test public void boundedFrameHistoryAndForeignBasisAreRejected() {
        NativeCameraProjection.Frames f=new NativeCameraProjection.Frames(), other=new NativeCameraProjection.Frames();
        NativeCameraProjection p=projection();
        NativeCameraProjection.Basis own=f.bind(f.reset(),p,1,10,10,"0");
        NativeCameraProjection.Basis foreign=other.bind(other.reset(),p,1,10,10,"0");
        assertNull(f.publish(foreign,1));
        NativeCameraProjection.Stamp first=f.publish(own,1);
        for (int i=2;i<=17;i++) assertNotNull(f.publish(own,i));
        assertNull(f.findStamp(1));
        assertTrue(f.isCurrent(first)); // an already resolved stamp has not been revoked
        assertTrue(f.isCurrent(f.findStamp(17)));
        assertTrue(f.isCurrentBasis(own));
        assertFalse(f.isCurrentBasis(foreign));
    }

    @Test public void cacheEvictionDoesNotRetireExactLatchButLateLookupStillFails() {
        NativeCameraProjection.Frames f=new NativeCameraProjection.Frames();
        NativeCameraProjection.Basis b=f.bind(f.reset(),projection(),1,10,10,"0");
        Object source=new Object();
        NativeCameraProjection.Latched present=new NativeCameraProjection.Latched();
        NativeCameraProjection.Stamp first=f.publish(b,100);
        present.capture(f,source,100);
        for (int i=101;i<=230;i++) assertNotNull(f.publish(b,i));
        assertNull(f.findStamp(100));
        assertSame(first,present.current(f,source));
        assertNull(f.publish(b,100)); // never re-label an old timestamp, even after duplicate cache eviction
        NativeCameraProjection.Latched late=new NativeCameraProjection.Latched();
        late.capture(f,source,100);
        assertNull(late.current(f,source));
        f.discard(first);
        assertNull(present.current(f,source));
        assertFalse(f.isCurrent(first));
        present.capture(f,source,230);
        assertNotNull(present.current(f,source));
        f.reset();
        assertNull(present.current(f,source));
    }
}
