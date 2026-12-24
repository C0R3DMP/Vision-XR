package dev.orion.vision

import org.junit.Assert.*
import org.junit.Test

class GyroRegistrationTest {
    private val t = 1_000_000_000L
    private val a = floatArrayOf(0f, 0f, 0f, 1f)
    private val b = floatArrayOf(0f, .043619387f, 0f, .9990482f)
    private val m = DoubleArray(9)

    @Test fun retirementRejectsLateCallbacksAndInvalidatesHeldTexture() {
        GyroHistory.clear()
        try {
            val old = Any()
            val next = Any()
            GyroHistory.beginRegistration(old)
            assertTrue(GyroHistory.addOwned(old, t, a))
            val pose = UiSourcePose()
            assertTrue(pose.capture(t, 1, 1.0))
            val oldEpoch = GyroHistory.epoch()
            GyroHistory.endRegistration(old)
            assertEquals(0, GyroHistory.size())
            assertNull(GyroHistory.currentPose(t, 0, m))
            assertFalse(pose.warp(m, 1, 1.0, DoubleArray(9)))
            GyroHistory.beginRegistration(next)
            assertTrue(GyroHistory.epoch() > oldEpoch)
            assertFalse(GyroHistory.addOwned(old, t + 1, a))
            assertTrue(GyroHistory.addOwned(next, t + 2, b))
            GyroHistory.endRegistration(old)
            assertEquals(1, GyroHistory.size())
            assertFalse(GyroHistory.addOwned(next, t + 2, a))
            assertFalse(GyroHistory.addOwned(next, t + 1, a))
            assertFalse(GyroHistory.addOwned(next, t + 3, floatArrayOf(Float.NaN, 0f, 0f, 1f)))
            assertEquals(t + 2, GyroHistory.currentPose(t + 2, 0, m)?.timestampNs)
        } finally { GyroHistory.clear() }
    }

    @Test fun currentPoseRejectsStaleAndFutureAndRecovers() {
        GyroHistory.clear()
        try {
            val owner = Any()
            GyroHistory.beginRegistration(owner)
            assertTrue(GyroHistory.addOwned(owner, t, a))
            assertNull(GyroHistory.currentPose(t - 1, 0, m))
            assertNotNull(GyroHistory.currentPose(t + 200_000_000L, 0, m))
            assertNull(GyroHistory.currentPose(t + 200_000_001L, 0, m))
            assertTrue(GyroHistory.addOwned(owner, t + 210_000_000L, b))
            assertEquals(t + 210_000_000L, GyroHistory.currentPose(t + 210_000_000L, 0, m)?.timestampNs)
        } finally { GyroHistory.clear() }
    }

    @Test fun predictionIsBoundedAndDoesNotBridgeLongGaps() {
        GyroHistory.clear()
        try {
            val owner = Any()
            GyroHistory.beginRegistration(owner)
            val newest = t + 5_000_000L
            assertTrue(GyroHistory.addOwned(owner, t, a))
            assertTrue(GyroHistory.addOwned(owner, newest, b))
            val expected = DoubleArray(9)
            assertTrue(GyroHistory.matrixAt(newest, expected, 100_000_000L))
            assertNotNull(GyroHistory.currentPose(newest + 45_000_000L, Long.MAX_VALUE, m))
            assertArrayEquals(expected, m, 1e-10)
            assertTrue(GyroHistory.matrixAt(newest, expected))
            assertNotNull(GyroHistory.currentPose(newest + 51_000_000L, 60_000_000L, m))
            assertArrayEquals(expected, m, 1e-10)
            val afterGap = newest + 60_000_000L
            assertTrue(GyroHistory.addOwned(owner, afterGap, a))
            assertTrue(GyroHistory.matrixAt(afterGap, expected))
            assertNotNull(GyroHistory.currentPose(afterGap, 60_000_000L, m))
            assertArrayEquals(expected, m, 1e-10)
        } finally { GyroHistory.clear() }
    }

    @Test fun overlayFeedbackRequiresFreshRepresentedPose() {
        GyroHistory.clear()
        try {
            val owner = Any()
            GyroHistory.beginRegistration(owner)
            assertTrue(GyroHistory.addOwned(owner, t, a))
            assertTrue(GyroHistory.addOwned(owner, t + 5_000_000L, b))
            val epoch = GyroHistory.epoch()
            assertEquals(epoch, GyroHistory.overlayPose(t, t + 6_000_000L, m))
            assertEquals(epoch, GyroHistory.overlayPose(t + 5_000_500L, t + 5_000_000L, m))
            assertNull(GyroHistory.overlayPose(t + 5_000_501L, t + 5_000_000L, m))
            assertNull(GyroHistory.overlayPose(t - 501L, t + 5_000_000L, m))
            assertNull(GyroHistory.overlayPose(t, t + 500_000_000L, m))
            GyroHistory.endRegistration(owner)
            assertNull(GyroHistory.overlayPose(t, t + 5_000_000L, m))
        } finally { GyroHistory.clear() }
    }

    @Test fun exactCameraCaptureRejectsFreshButUnrepresentedAndGapClampedPose() {
        GyroHistory.clear()
        try {
            val owner = Any()
            GyroHistory.beginRegistration(owner)
            val oldest = t + 10_000_000L
            val newest = oldest + 5_000_000L
            assertTrue(GyroHistory.addOwned(owner,oldest,a))
            assertTrue(GyroHistory.addOwned(owner,newest,b))
            assertTrue(GyroHistory.matrixAt(t,m)) // legacy clamp used to falsely look exact
            assertNull(GyroHistory.matrixAtCapture(t,m)) // fresh but before registration
            assertNull(GyroHistory.matrixAtCapture(oldest-1,m))
            assertNull(GyroHistory.matrixAtCapture(newest+1,m))
            assertEquals(GyroHistory.epoch(),GyroHistory.matrixAtCapture(oldest+1,m))
            assertTrue(GyroHistory.addOwned(owner,newest+60_000_000L,a))
            assertNull(GyroHistory.matrixAtCapture(newest+30_000_000L,m))
            assertEquals(GyroHistory.epoch(),GyroHistory.matrixAtCapture(newest+60_000_000L,m))
        } finally { GyroHistory.clear() }
    }
}
