package dev.orion.vision;

import static org.junit.Assert.*;
import org.junit.Test;
import java.util.Map;
import java.util.ArrayDeque;

public class NativeSpatialInputGateTest {
    static final long T = 100_000_000_000L;
    static NativeSpatialInputGate.Proof proof(long ordinal,long now) {
        return new NativeSpatialInputGate.Proof(7,11,13,1,ordinal,now,now,now,true);
    }
    static Map<String,Object> tagged(NativeSpatialInputGate g,long epoch) {
        return Map.of("spatial", Map.of("bridgeSession",g.bridgeSession,"epoch",epoch,
                "renderSession",7L,"generation",11L,"cameraEpoch",13L,"cameraRevision",1L,"mode","natural"));
    }

    @Test public void twoChannelsCloseOneGateAndRetireLegacyWork() {
        NativeSpatialInputGate g=new NativeSpatialInputGate();
        NativeSpatialInputGate.Permit old=g.legacyPermit();
        assertTrue(g.permits(old,T));
        NativeSpatialInputGate.Freeze key=g.freeze(g.bridgeSession,1);
        assertFalse(g.permits(old,T));
        assertNull(g.admit(Map.of(),T));
        assertSame(key,g.freeze(g.bridgeSession,1));
        assertTrue(g.ackWeb(key));
        assertFalse(g.drained(key));
        assertNull(g.drainedExact(g.bridgeSession,1));
        assertFalse(g.open(key,proof(1,T),T));
        assertTrue(g.ackExternal(key));
        assertTrue(g.drained(key));
        assertSame(key,g.drainedExact(g.bridgeSession,1));
        assertNull(g.drainedExact(g.bridgeSession,2));
        assertNull(g.drainedExact(g.bridgeSession+1,1));
        assertFalse(g.open(key,null,T)); // no production proof
        assertNull(g.admit(tagged(g,1),T));
        assertTrue(g.open(key,proof(1,T),T));
        assertNotNull(g.admit(tagged(g,1),T));
        assertNull(g.legacyPermit());
        assertNull(g.freeze(g.bridgeSession,1));
    }

    @Test public void queuedOldCommandsSkipButRunningCommandMustDrainBeforeAck() {
        NativeSpatialInputGate g=new NativeSpatialInputGate();
        NativeSpatialInputGate.Permit legacy=g.legacyPermit();
        ArrayDeque<Runnable> executor=new ArrayDeque<>();
        int[] executed={0};
        executor.add(() -> { if (g.permits(legacy,T)) executed[0]++; });
        NativeSpatialInputGate.Freeze key=g.freeze(g.bridgeSession,1);
        g.ackWeb(key);
        // Executor barrier follows all previously submitted commands. A
        // blocking running command would prevent this sentinel from executing.
        executor.add(() -> g.ackExternal(key));
        assertFalse(g.drained(key));
        executor.remove().run();
        assertEquals(0,executed[0]);
        assertFalse(g.drained(key));
        executor.remove().run();
        assertTrue(g.drained(key));
    }

    @Test public void supersededFreezeRejectsOldAckAndWrongSession() {
        NativeSpatialInputGate g=new NativeSpatialInputGate();
        NativeSpatialInputGate other=new NativeSpatialInputGate();
        assertNull(g.freeze(other.bridgeSession,1));
        NativeSpatialInputGate.Freeze first=g.freeze(g.bridgeSession,1);
        NativeSpatialInputGate.Freeze next=g.freeze(g.bridgeSession,2);
        assertFalse(g.ackExternal(first));
        assertFalse(g.ackWeb(first));
        assertNull(g.freeze(g.bridgeSession,1));
        assertTrue(g.ackWeb(next));
        assertTrue(g.ackExternal(next));
        assertTrue(g.drained(next));
    }

    @Test public void expiryAndRefreshUseActualProofNotCallerDeadline() {
        NativeSpatialInputGate g=new NativeSpatialInputGate();
        NativeSpatialInputGate.Freeze key=g.freeze(g.bridgeSession,1);
        g.ackWeb(key); g.ackExternal(key);
        assertTrue(g.open(key,proof(1,T),T));
        NativeSpatialInputGate.Permit ticket=g.admit(tagged(g,1),T);
        assertTrue(g.refresh(ticket,proof(2,T+200_000_000L),T+200_000_000L));
        assertFalse(g.refresh(ticket,proof(2,T+210_000_000L),T+210_000_000L));
        assertTrue(g.permits(ticket,T+350_000_001L));
        assertFalse(g.permits(ticket,T+550_000_001L));
        assertFalse(g.refresh(ticket,proof(3,T+551_000_000L),T+551_000_000L));
        assertFalse(g.open(key,proof(3,T+551_000_000L),T+551_000_000L));
    }

    @Test public void exactWatchdogCannotCancelNewPermitAfterSupersession() {
        NativeSpatialInputGate g=new NativeSpatialInputGate();
        NativeSpatialInputGate.Freeze old=g.freeze(g.bridgeSession,1);
        g.ackWeb(old);g.ackExternal(old);
        assertTrue(g.open(old,proof(1,T),T));
        NativeSpatialInputGate.Permit prior=g.admit(tagged(g,1),T);
        assertEquals(Long.valueOf(T+350_000_001L),g.deadlineFor(prior));
        assertFalse(g.expireIfOwner(prior,T+100L));
        // An admission discovers expiry before the watchdog wakes.
        assertFalse(g.permits(prior,T+350_000_001L));
        assertTrue(g.expireIfOwner(prior,T+350_000_002L));
        NativeSpatialInputGate.Freeze next=g.freeze(g.bridgeSession,2);
        g.ackWeb(next);g.ackExternal(next);
        assertTrue(g.open(next,proof(2,T+400_000_000L),T+400_000_000L));
        assertFalse(g.expireIfOwner(prior,T+500_000_000L));
        assertNotNull(g.admit(tagged(g,2),T+500_000_000L));
    }

    @Test public void exactIntegralTokensAndVisibleProofRequired() {
        NativeSpatialInputGate g=new NativeSpatialInputGate();
        assertNull(NativeSpatialInputGate.exactPositive(1.0));
        assertNull(NativeSpatialInputGate.exactPositive("1"));
        assertNull(NativeSpatialInputGate.exactPositive(0));
        assertEquals(Long.valueOf(1L),NativeSpatialInputGate.exactPositive(1));
        NativeSpatialInputGate.Freeze key=g.freeze(g.bridgeSession,1);
        g.ackWeb(key); g.ackExternal(key);
        NativeSpatialInputGate.Proof hidden=new NativeSpatialInputGate.Proof(7,11,13,1,1,T,T,T,false);
        assertFalse(g.open(key,hidden,T));
        assertFalse(g.open(key,proof(1,T-400_000_000L),T));
        assertTrue(g.open(key,proof(2,T),T));
        assertNull(g.admit(tagged(g,2),T));
        assertNotNull(g.admit(tagged(g,1),T));
        g.retireTagged();
        assertNull(g.admit(tagged(g,1),T));
        g.dispose();
        assertNull(g.freeze(g.bridgeSession,2));
    }
}
