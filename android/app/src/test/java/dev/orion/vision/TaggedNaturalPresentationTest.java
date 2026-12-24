package dev.orion.vision;

import org.junit.Test;
import static org.junit.Assert.*;

public class TaggedNaturalPresentationTest {
    private static class Fixture {
        final RenderSurfaceSessions sessions=new RenderSurfaceSessions();
        final Object gl=new Object(), ui=new Object(), egl=new Object(), params=new Object(), cam=new Object();
        final NativeCameraProjection.Frames frames=new NativeCameraProjection.Frames();
        final NativeCameraProjection.Basis basis;
        final NativeCameraProjection.Stamp stamp;
        final RenderSurfaceSessions.Session session;
        final TaggedNaturalPresentation adapter=new TaggedNaturalPresentation();
        final TaggedNaturalPresentation.Owner owner;
        final GeometryPresentationGate.Tag tag;
        final long now=1_000_000_000L;
        Fixture() {
            sessions.beginOwner(gl);
            session=sessions.attach(sessions.reserve(gl),ui,egl,1);
            basis=frames.bind(frames.reset(),NativeCameraProjectionStampTest.projection(),1,10,10,"0");
            stamp=frames.publish(basis,now-10);
            owner=new TaggedNaturalPresentation.Owner(session,params,cam,frames,basis);
            tag=new GeometryPresentationGate.Tag(session.id,1,basis.epoch,basis.revision,GeometryPresentationGate.Mode.NATURAL);
        }
        void prepare() { assertTrue(adapter.prepare(owner,stamp,tag,0,now)); assertTrue(adapter.arm(owner,tag,stamp,now)); }
        TaggedNaturalPresentation.Draw draw(long generation,long ordinal,boolean pose,boolean camera,boolean world) {
            return adapter.authorize(owner,stamp,generation,ordinal,now+1,pose,camera,world,now+10);
        }
    }

    @Test public void actualWindowAndOffscreenExtentMustMatchTheSameScene() {
        assertTrue(TaggedNaturalPresentation.dimensionsMatch(400,360,2,1600,720,1600,1460,20));
        assertFalse(TaggedNaturalPresentation.dimensionsMatch(400,360,2,1800,720,1600,1460,20));
        assertFalse(TaggedNaturalPresentation.dimensionsMatch(400,360,2,1600,800,1600,1460,20));
        assertFalse(TaggedNaturalPresentation.dimensionsMatch(400,360,2,1600,720,1600,1500,20));
        assertFalse(TaggedNaturalPresentation.dimensionsMatch(Float.NaN,360,2,1600,720,1600,1460,20));
    }

    @Test public void onlyExactTaggedDrawAndSuccessfulSwapCreateReceipt() {
        Fixture f=new Fixture();
        assertFalse(f.adapter.tagged());
        f.prepare();
        assertTrue(f.adapter.tagged());
        assertNull(f.draw(0,1,true,true,true)); // V1
        assertNull(f.draw(2,2,true,true,true)); // stale/wrong V2
        assertNull(f.draw(1,3,false,true,true));
        assertNull(f.draw(1,4,true,false,true));
        assertNull(f.draw(1,5,true,true,false));
        TaggedNaturalPresentation.Draw d=f.draw(1,6,true,true,true);
        assertNotNull(d);
        assertTrue(f.adapter.canSwap(d,f.owner,f.stamp,f.now+11));
        assertNull(f.adapter.complete(d,f.owner,f.stamp,false,f.now+12));
        d=f.adapter.authorize(f.owner,f.stamp,1,7,f.now+1,true,true,true,f.now+13);
        TaggedNaturalPresentation.Receipt r=f.adapter.complete(d,f.owner,f.stamp,true,f.now+14);
        assertNotNull(r);
        assertEquals(7,r.draw.ordinal);
        assertTrue(f.adapter.receiptCurrent(r,f.owner,f.now+15));
    }

    @Test public void replacementParamsAndCameraRetirementInvalidateDrawOrMainReceipt() {
        Fixture f=new Fixture(); f.prepare();
        TaggedNaturalPresentation.Draw d=f.draw(1,1,true,true,true);
        TaggedNaturalPresentation.Owner wrong=new TaggedNaturalPresentation.Owner(f.session,new Object(),f.cam,f.frames,f.basis);
        assertFalse(f.adapter.canSwap(d,wrong,f.stamp,f.now+11));
        assertNull(f.adapter.complete(d,wrong,f.stamp,true,f.now+12));
        d=f.adapter.authorize(f.owner,f.stamp,1,2,f.now+1,true,true,true,f.now+13);
        TaggedNaturalPresentation.Receipt r=f.adapter.complete(d,f.owner,f.stamp,true,f.now+14);
        assertNotNull(r);
        assertFalse(f.adapter.receiptCurrent(r,wrong,f.now+15));
        f.frames.reset();
        assertFalse(f.adapter.receiptCurrent(r,f.owner,f.now+16));
    }

    @Test public void heldExactLatchReprojectsWithoutRenewingReceipt() {
        Fixture f=new Fixture(); f.prepare();
        TaggedNaturalPresentation.Draw first=f.draw(1,1,true,true,true);
        TaggedNaturalPresentation.Receipt r=f.adapter.complete(first,f.owner,f.stamp,true,f.now+11);
        assertNotNull(r);
        NativeCameraProjection.Stamp newer=f.frames.publish(f.basis,f.now+20);
        TaggedNaturalPresentation.Draw repeat=f.adapter.authorize(f.owner,newer,1,1,f.now+1,true,true,true,f.now+21);
        assertNotNull(repeat); assertTrue(repeat.repeat);
        assertTrue(f.adapter.canSwap(repeat,f.owner,newer,f.now+22));
        assertNull(f.adapter.complete(repeat,f.owner,newer,true,f.now+23));
        assertTrue(f.adapter.receiptCurrent(r,f.owner,f.now+24));
        // Old proof's own capture age is still bounded despite the new camera.
        assertFalse(f.adapter.receiptCurrent(r,f.owner,f.now+350_000_001L));
        assertNull(f.adapter.authorize(f.owner,newer,0,2,f.now+1,true,true,true,f.now+350_000_002L));
        assertFalse(f.adapter.receiptCurrent(r,f.owner,f.now+350_000_003L));
    }

    @Test public void firstPresentationRequiresPostAckPoseAndNewerActualLatch() {
        Fixture f=new Fixture();
        assertTrue(f.adapter.prepare(f.owner,f.stamp,f.tag,9,f.now));
        assertNull(f.adapter.authorize(f.owner,f.stamp,1,10,f.now+1,true,true,true,f.now+2));
        assertTrue(f.adapter.arm(f.owner,f.tag,f.stamp,f.now+3));
        assertNull(f.adapter.authorize(f.owner,f.stamp,1,9,f.now+4,true,true,true,f.now+5));
        assertNull(f.adapter.authorize(f.owner,f.stamp,1,10,f.now+2,true,true,true,f.now+6));
        assertNotNull(f.adapter.authorize(f.owner,f.stamp,1,11,f.now+4,true,true,true,f.now+7));
    }

    @Test public void newlyLatchedBufferRetiresProofEvenWhenComposeExitsBeforePoseCheck() {
        Fixture f=new Fixture(); f.prepare();
        TaggedNaturalPresentation.Draw d=f.draw(1,1,true,true,true);
        TaggedNaturalPresentation.Receipt r=f.adapter.complete(d,f.owner,f.stamp,true,f.now+11);
        assertTrue(f.adapter.receiptCurrent(r,f.owner,f.now+12));
        f.adapter.onNewLatch(2);
        assertFalse(f.adapter.receiptCurrent(r,f.owner,f.now+13));
        assertNull(f.adapter.authorize(f.owner,f.stamp,0,2,f.now+1,true,true,true,f.now+14));
        assertNull(f.adapter.authorize(f.owner,f.stamp,1,1,f.now+1,true,true,true,f.now+15));
        assertNotNull(f.adapter.authorize(f.owner,f.stamp,1,3,f.now+1,true,true,true,f.now+16));
    }

    @Test public void explicitInvalidationNeverSilentlyRestoresLegacyOrReusesTag() {
        Fixture f=new Fixture(); f.prepare();
        f.adapter.invalidate();
        assertTrue(f.adapter.tagged());
        assertFalse(f.adapter.prepare(f.owner,f.stamp,f.tag,0,f.now+1));
        assertNull(f.draw(1,1,true,true,true));
        GeometryPresentationGate.Tag next=new GeometryPresentationGate.Tag(f.session.id,2,f.basis.epoch,f.basis.revision,GeometryPresentationGate.Mode.NATURAL);
        assertTrue(f.adapter.prepare(f.owner,f.stamp,next,0,f.now+12));
        assertTrue(f.adapter.arm(f.owner,next,f.stamp,f.now+12));
        assertNotNull(f.adapter.authorize(f.owner,f.stamp,2,1,f.now+12,true,true,true,f.now+13));
    }
}
