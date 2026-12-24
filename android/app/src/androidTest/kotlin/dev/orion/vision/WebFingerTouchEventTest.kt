package dev.orion.vision

import android.view.InputDevice
import android.view.MotionEvent
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class WebFingerTouchEventTest {
    private fun assertEvent(down: Long, at: Long, action: Int, x: Float, y: Float, pressure: Float) {
        val event = WebFingerTouch.event(down, at, action, x, y)
        try {
            assertEquals(action, event.actionMasked)
            assertEquals(InputDevice.SOURCE_TOUCHSCREEN, event.source)
            assertEquals(MotionEvent.TOOL_TYPE_FINGER, event.getToolType(0))
            assertEquals(1, event.pointerCount)
            assertEquals(0, event.getPointerId(0))
            assertEquals(0, event.deviceId)
            assertEquals(0, event.buttonState)
            assertEquals(down, event.downTime)
            assertEquals(at, event.eventTime)
            assertEquals(x, event.x, 0f)
            assertEquals(y, event.y, 0f)
            assertEquals(pressure, event.getPressure(0), 0f)
        } finally {
            event.recycle()
        }
    }

    @Test fun tapPreservesFingerIdentityAndDownTimeThroughRelease() {
        assertEvent(100L, 100L, MotionEvent.ACTION_DOWN, 25f, 50f, 1f)
        assertEvent(100L, 160L, MotionEvent.ACTION_UP, 25f, 50f, 0f)
    }

    @Test fun dragAndCancelPreserveFingerIdentityAndNeverTurnCancelIntoUp() {
        assertEvent(200L, 200L, MotionEvent.ACTION_DOWN, 5f, 10f, 1f)
        assertEvent(200L, 250L, MotionEvent.ACTION_MOVE, 15f, 20f, 1f)
        assertEvent(200L, 270L, MotionEvent.ACTION_CANCEL, 15f, 20f, 0f)
        // The new press owns its own time, after the preceding cancellation.
        assertEvent(300L, 300L, MotionEvent.ACTION_DOWN, 30f, 40f, 1f)
        assertEvent(300L, 360L, MotionEvent.ACTION_MOVE, 45f, 55f, 1f)
        assertEvent(300L, 390L, MotionEvent.ACTION_UP, 45f, 55f, 0f)
    }
}
