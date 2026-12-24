package dev.orion.vision

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class WebMouseWheelTest {
    @Test fun preservesNativeWheelUnitsAndSigns() {
        val (x, y) = WebMouseWheel.axes(-20.0, 40.0, 2.0, 40.0, 80.0)!!
        assertEquals(1f, x, 0f)
        assertEquals(-1f, y, 0f)
    }

    @Test fun rejectsNonfiniteZeroAndInvalidFactors() {
        assertNull(WebMouseWheel.axes(0.0, 0.0, 2.0, 40.0, 80.0))
        assertNull(WebMouseWheel.axes(Double.NaN, 1.0, 2.0, 40.0, 80.0))
        assertNull(WebMouseWheel.axes(1.0, 1.0, 2.0, 0.0, 80.0))
    }
}
