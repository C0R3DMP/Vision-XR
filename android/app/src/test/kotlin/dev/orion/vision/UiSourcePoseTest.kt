package dev.orion.vision

import org.junit.Assert.*
import org.junit.Test

class UiSourcePoseTest {
    private val t = 1_000_000_000L
    private val a = floatArrayOf(.70710677f, 0f, 0f, .70710677f)
    private val b = floatArrayOf(.5f, .5f, .5f, .5f)
    private val identity = doubleArrayOf(1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0)

    @Test fun heldSourceSurvivesHistoryEviction() {
        GyroHistory.clear()
        try {
            GyroHistory.add(t, a)
            val held = UiSourcePose()
            assertTrue(held.capture(t, 1, 1.0))
            GyroHistory.add(t + 5_000_000L, b)
            val raw = DoubleArray(9)
            val now = DoubleArray(9)
            val before = DoubleArray(9)
            val after = DoubleArray(9)
            assertTrue(GyroHistory.matrixAt(t + 5_000_000L, raw))
            PoseMath.headFromSensor(raw, 1, 1.0, now)
            assertTrue(held.warp(now, 1, 1.0, before))
            assertTrue(PoseMath.angleDeg(before) > 45.0)
            repeat(256) { GyroHistory.add(t + (it + 2) * 5_000_000L, b) }
            assertNull(GyroHistory.matrixAtSource(t, raw))
            // Reproduce the old renderer's erroneous identity-like warp.
            assertTrue(GyroHistory.matrixAt(t, raw))
            val wrongHead = DoubleArray(9)
            val wrongWarp = DoubleArray(9)
            PoseMath.headFromSensor(raw, 1, 1.0, wrongHead)
            PoseMath.source(wrongHead, now, wrongWarp)
            assertEquals(0.0, PoseMath.angleDeg(wrongWarp), 1e-4)
            assertTrue(held.warp(now, 1, 1.0, after))
            assertArrayEquals(before, after, 1e-12)
        } finally { GyroHistory.clear() }
    }

    @Test fun invalidNewSourceAndBasisNeverRestoreOldPose() {
        GyroHistory.clear()
        try {
            val held = UiSourcePose()
            val out = DoubleArray(9) { 9.0 }
            assertFalse(held.capture(t, 1, 1.0))
            assertFalse(held.warp(identity, 1, 1.0, out))
            assertArrayEquals(DoubleArray(9), out, 0.0)
            GyroHistory.add(t, a)
            GyroHistory.add(t + 5_000_000L, b)
            assertTrue(held.capture(t, 1, 1.0))
            assertFalse(held.capture(t + 6_000_000L, 1, 1.0))
            assertFalse(held.warp(identity, 1, 1.0, out))
            assertFalse(held.capture(t - 501L, 1, 1.0))
            assertFalse(held.capture(0, 1, 1.0))
            assertTrue(held.capture(t - 500L, 1, 1.0)) // strip rounds to microseconds
            assertTrue(held.capture(t + 5_000_500L, 1, 1.0))
            assertFalse(held.capture(t + 5_000_501L, 1, 1.0))
            assertTrue(held.capture(t, 1, 1.0))
            assertFalse(held.warp(identity, 3, 1.0, out))
            assertFalse(held.warp(identity, 1, 1.0, out))
            assertTrue(held.capture(t, 1, 1.0))
            GyroHistory.clear()
            GyroHistory.add(t, b)
            assertFalse(held.warp(identity, 1, 1.0, out))
            assertArrayEquals(DoubleArray(9), out, 0.0)
        } finally { GyroHistory.clear() }
    }

    @Test fun clearingAtTeardownOrInvalidStripHidesWorldOnlyUntilNextValidTexture() {
        GyroHistory.clear()
        try {
            val pose = UiSourcePose()
            val out = DoubleArray(9)
            GyroHistory.add(t, a)
            assertTrue(pose.capture(t, 1, 1.0))
            pose.clear()
            assertFalse(pose.warp(identity, 1, 1.0, out))
            assertNull(PoseMath.sourcePx(out, 10.0, 10.0, 10.0, 10.0, 10.0))
            assertTrue(pose.capture(t, 1, 1.0))
            assertTrue(pose.warp(identity, 1, 1.0, out))
        } finally { GyroHistory.clear() }
    }

    @Test fun missingPoseFallbackIsBoundedAndRecoveryResetsTimer() {
        val watchdog = UiPoseWatchdog()
        assertFalse(watchdog.expired(100L, false))
        assertFalse(watchdog.expired(3099L, false))
        assertFalse(watchdog.expired(3099L, true))
        assertFalse(watchdog.expired(3100L, false))
        assertFalse(watchdog.expired(6099L, false))
        assertTrue(watchdog.expired(6100L, false))
        watchdog.reset()
        assertFalse(watchdog.expired(8000L, false))
    }
}
