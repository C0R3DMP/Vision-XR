package dev.orion.vision

import android.view.InputDevice
import android.view.MotionEvent
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class WebMouseWheelEventTest {
    @Test fun eventUsesMouseScrollNotTouchAndMatchesTexturePosition() {
        val e = WebMouseWheel.event(201, 101, 0.25, 0.75, -20.0, 40.0,
            2.0, 40.0, 80.0, 100L)!!
        try {
            assertEquals(MotionEvent.ACTION_SCROLL, e.actionMasked)
            assertEquals(InputDevice.SOURCE_MOUSE, e.source)
            assertEquals(MotionEvent.TOOL_TYPE_MOUSE, e.getToolType(0))
            assertEquals(50f, e.x, 0f)
            assertEquals(75f, e.y, 0f)
            assertEquals(1f, e.getAxisValue(MotionEvent.AXIS_HSCROLL), 0f)
            assertEquals(-1f, e.getAxisValue(MotionEvent.AXIS_VSCROLL), 0f)
            assertEquals(0, e.buttonState)
        } finally {
            e.recycle()
        }
    }
}
