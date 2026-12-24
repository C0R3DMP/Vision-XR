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

    @Test public void explicitTrialTerminalDrainNeverReopens() {
        NativeSpatialInputGate g = new NativeSpatialInputGate();
        NativeSpatialInputGate.Permit legacy = g.legacyPermit();
        assertNull(g.endTrial(g.bridgeSession));
        assertFalse(g.armTrial(g.bridgeSession+1));
        assertTrue(g.permits(legacy,T));
        assertTrue(g.armTrial(g.bridgeSession));
        assertFalse(g.armTrial(g.bridgeSession));
        NativeSpatialInputGate.Freeze first = g.freeze(g.bridgeSession,1);
        assertTrue(g.ackWeb(first)); assertTrue(g.ackExternal(first));
        assertTrue(g.open(first,proof(1,T),T));
        NativeSpatialInputGate.Permit prior = g.permitFor(first);
        assertNull(g.endTrial(g.bridgeSession+1));
        NativeSpatialInputGate.Freeze terminal = g.endTrial(g.bridgeSession);
        assertNotNull(terminal);
        assertTrue(g.trialEnding());
        assertFalse(g.permits(prior,T));
        assertNull(g.admit(Map.of(),T));
        assertNull(g.freeze(g.bridgeSession,3));
        assertFalse(g.open(first,proof(2,T),T));
        g.retireTagged(); // lifecycle pause must preserve exact terminal drain
        assertTrue(g.ackWeb(terminal)); assertTrue(g.ackExternal(terminal));
        assertFalse(g.drained(terminal)); // not a new render preparation
        assertFalse(g.open(terminal,proof(2,T),T));
        assertNull(g.endTrial(g.bridgeSession));
        assertTrue(new NativeSpatialInputGate().legacy());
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
    @Test public void exactRenderLeaseContinuesAcrossOpenAndRefresh() {
        NativeSpatialInputGate g = new NativeSpatialInputGate();
        NativeSpatialInputGate.Freeze key = g.freeze(g.bridgeSession,1);
        GeometryPresentationGate.Tag natural = new GeometryPresentationGate.Tag(7,11,13,1,
                GeometryPresentationGate.Mode.NATURAL);
        GeometryPresentationGate.Tag wrong = new GeometryPresentationGate.Tag(7,12,13,1,
                GeometryPresentationGate.Mode.NATURAL);
        assertFalse(g.ownsRender(key,natural,T));
        g.ackWeb(key); g.ackExternal(key);
        assertTrue(g.ownsRender(key,natural,T));
        NativeSpatialInputGate.OpenAck first = g.openOrRefresh(key,proof(1,T),T);
        assertNotNull(first);
        assertFalse(g.drained(key)); // prepare may not accept an opened key
        assertTrue(g.ownsRender(key,natural,T));
        assertFalse(g.ownsRender(key,wrong,T));
        assertSame(first.permit,g.permitFor(key));
        NativeSpatialInputGate.OpenAck duplicate = g.openOrRefresh(key,proof(1,T),T+1);
        assertNotNull(duplicate);
        assertSame(first.permit,duplicate.permit);
        assertEquals(first.deadlineNs,duplicate.deadlineNs);
        NativeSpatialInputGate.OpenAck newer = g.openOrRefresh(key,proof(2,T+100),T+100);
        assertNotNull(newer);
        assertSame(first.permit,newer.permit);
        assertTrue(newer.deadlineNs > first.deadlineNs);
        assertNull(g.openOrRefresh(key,proof(1,T),T+101));
        assertFalse(g.isCurrentAck(first,T+101));
        assertTrue(g.isCurrentAck(newer,T+102));
        assertFalse(g.ownsRender(key,natural,newer.deadlineNs));
        assertTrue(g.isRetiredPermit(first.permit));
        assertNull(g.openOrRefresh(key,proof(3,newer.deadlineNs),newer.deadlineNs));
    }

    @Test public void retiredKeyCannotCancelSupersedingPermit() {
        NativeSpatialInputGate g = new NativeSpatialInputGate();
        NativeSpatialInputGate.Freeze key = g.freeze(g.bridgeSession,1);
        g.ackWeb(key); g.ackExternal(key);
        NativeSpatialInputGate.OpenAck first = g.openOrRefresh(key,proof(1,T),T);
        assertNotNull(first);
        assertSame(first.permit,g.retireExact(key));
        assertTrue(g.isRetiredPermit(first.permit));
        NativeSpatialInputGate.Freeze next = g.freeze(g.bridgeSession,2);
        g.ackWeb(next); g.ackExternal(next);
        NativeSpatialInputGate.OpenAck second = g.openOrRefresh(next,proof(2,T+1),T+1);
        assertNotNull(second);
        assertNull(g.retireExact(key));
        assertFalse(g.isRetiredPermit(first.permit));
        assertTrue(g.permits(second.permit,T+2));
    }
    @Test public void exactOwnerPredicateRetiresWithoutWaitingForAnotherRender() {
        java.util.concurrent.atomic.AtomicBoolean valid = new java.util.concurrent.atomic.AtomicBoolean(true);
        NativeSpatialInputGate g = new NativeSpatialInputGate();
        NativeSpatialInputGate.Freeze key = g.freeze(g.bridgeSession,1);
        g.ackWeb(key); g.ackExternal(key);
        assertTrue(g.bindRenderValidity(key,valid::get));
        assertFalse(g.bindRenderValidity(key,() -> true));
        NativeSpatialInputGate.OpenAck opened = g.openOrRefresh(key,proof(1,T),T);
        assertNotNull(opened);
        valid.set(false);
        assertFalse(g.permits(opened.permit,T+1));
        assertTrue(g.isRetiredPermit(opened.permit));
        assertTrue(g.expireIfOwner(opened.permit,T+2));
        assertNull(g.openOrRefresh(key,proof(2,T+2),T+2));
        NativeSpatialInputGate.Freeze next = g.freeze(g.bridgeSession,2);
        g.ackWeb(next); g.ackExternal(next);
        assertFalse(g.bindRenderValidity(key,() -> true));
        assertTrue(g.bindRenderValidity(next,() -> true));
        NativeSpatialInputGate.OpenAck replacement = g.openOrRefresh(next,proof(2,T+3),T+3);
        assertNotNull(replacement);
        assertFalse(g.expireIfOwner(opened.permit,T+4));
        assertTrue(g.permits(replacement.permit,T+4));
    }

    @Test public void lostOwnerDuringFrozenPrepareRejectsOpenAndOwnerExceptionsFailClosed() {
        NativeSpatialInputGate g = new NativeSpatialInputGate();
        NativeSpatialInputGate.Freeze key = g.freeze(g.bridgeSession,1);
        g.ackWeb(key); g.ackExternal(key);
        java.util.concurrent.atomic.AtomicBoolean valid = new java.util.concurrent.atomic.AtomicBoolean(true);
        assertTrue(g.bindRenderValidity(key,valid::get));
        valid.set(false);
        assertFalse(g.drained(key));
        assertNull(g.openOrRefresh(key,proof(1,T),T));
        NativeSpatialInputGate.Freeze next = g.freeze(g.bridgeSession,2);
        g.ackWeb(next); g.ackExternal(next);
        assertFalse(g.bindRenderValidity(next,() -> { throw new IllegalStateException("lost"); }));
        assertNull(g.openOrRefresh(next,proof(2,T),T));
    }

    @Test public void authoritativeClockIgnoresReorderedCallerSamples() {
        java.util.concurrent.atomic.AtomicLong clock = new java.util.concurrent.atomic.AtomicLong(T);
        NativeSpatialInputGate g = new NativeSpatialInputGate(clock::get);
        NativeSpatialInputGate.Freeze key = g.freeze(g.bridgeSession,1);
        g.ackWeb(key); g.ackExternal(key);
        NativeSpatialInputGate.OpenAck ack = g.openOrRefresh(key,proof(1,T),T);
        assertNotNull(ack);
        clock.set(T+100L);
        assertTrue(g.permits(ack.permit,T+100L));
        assertTrue(g.permits(ack.permit,T)); // older caller timestamp
        clock.set(ack.deadlineNs);
        assertTrue(g.expireIfOwner(ack.permit,T));
    }
    @Test public void legacyAdmissionBeforeFreezeMustFinishBeforeWebAcknowledgement() {
        NativeSpatialInputGate g = new NativeSpatialInputGate();
        NativeSpatialInputGate.Permit legacy = g.legacyPermit();
        NativeSpatialInputGate.Dispatch outstanding = g.beginDispatch(legacy,T);
        assertNotNull(outstanding);
        assertFalse(g.dispatchIdle());
        NativeSpatialInputGate.Freeze key = g.freeze(g.bridgeSession,1);
        assertNull(g.beginDispatch(legacy,T));
        assertTrue(g.ackExternal(key));
        assertFalse(g.ackWeb(key));
        assertFalse(g.drained(key));
        assertNull(g.openOrRefresh(key,proof(1,T),T));
        // Previously admitted synchronous event may finish, but cannot be
        // mistaken for a drained callback before returning.
        assertTrue(g.finishDispatch(outstanding));
        assertTrue(g.dispatchIdle());
        assertTrue(g.ackWeb(key));
        assertTrue(g.drained(key));
    }

    @Test public void retiredTaggedDispatchBlocksNextFreezeUntilExactRelease() {
        NativeSpatialInputGate g = new NativeSpatialInputGate();
        NativeSpatialInputGate.Freeze first = g.freeze(g.bridgeSession,1);
        g.ackWeb(first); g.ackExternal(first);
        NativeSpatialInputGate.OpenAck a = g.openOrRefresh(first,proof(1,T),T);
        assertNotNull(a);
        NativeSpatialInputGate.Dispatch old = g.beginDispatch(a.permit,T+1);
        assertNotNull(old);
        assertSame(a.permit,g.retireExact(first));
        assertNull(g.beginDispatch(a.permit,T+2));
        NativeSpatialInputGate.Freeze next = g.freeze(g.bridgeSession,2);
        g.ackExternal(next);
        assertFalse(g.ackWeb(next));
        assertFalse(g.dispatchIdle());
        // A foreign and a duplicate completion cannot drain this gate.
        NativeSpatialInputGate other = new NativeSpatialInputGate();
        NativeSpatialInputGate.Dispatch foreign = other.beginDispatch(other.legacyPermit(),T);
        assertNotNull(foreign);
        assertFalse(g.finishDispatch(foreign));
        assertFalse(g.dispatchIdle());
        assertTrue(g.finishDispatch(old));
        assertFalse(g.finishDispatch(old));
        assertTrue(g.dispatchIdle());
        assertTrue(g.ackWeb(next));
        NativeSpatialInputGate.OpenAck b = g.openOrRefresh(next,proof(2,T+3),T+3);
        assertNotNull(b);
        NativeSpatialInputGate.Dispatch current = g.beginDispatch(b.permit,T+4);
        assertNotNull(current);
        assertFalse(g.finishDispatch(old));
        assertFalse(g.dispatchIdle());
        assertTrue(g.finishDispatch(current));
        assertTrue(g.dispatchIdle());
        assertTrue(other.finishDispatch(foreign));
    }

    @Test public void independentAdmissionsRequireEveryReservationToReturn() {
        NativeSpatialInputGate g = new NativeSpatialInputGate();
        NativeSpatialInputGate.Permit legacy = g.legacyPermit();
        NativeSpatialInputGate.Dispatch one = g.beginDispatch(legacy,T);
        NativeSpatialInputGate.Dispatch two = g.beginDispatch(legacy,T);
        assertNotNull(one); assertNotNull(two);
        NativeSpatialInputGate.Freeze key = g.freeze(g.bridgeSession,1);
        assertTrue(g.finishDispatch(two));
        assertFalse(g.ackWeb(key));
        assertFalse(g.finishDispatch(two));
        assertFalse(g.dispatchIdle());
        assertTrue(g.finishDispatch(one));
        assertTrue(g.ackWeb(key));
    }
}
