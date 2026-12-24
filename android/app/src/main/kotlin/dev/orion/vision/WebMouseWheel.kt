package dev.orion.vision

import android.view.InputDevice
import android.view.MotionEvent

/** Pure conversion plus one synchronous generic motion event. No touch state. */
internal object WebMouseWheel {
    fun axes(dx: Double, dy: Double, density: Double, horizontalFactor: Double,
             verticalFactor: Double): Pair<Float, Float>? {
        if (!dx.isFinite() || !dy.isFinite() || !density.isFinite() || density <= 0.0 ||
            !horizontalFactor.isFinite() || horizontalFactor <= 0.0 ||
            !verticalFactor.isFinite() || verticalFactor <= 0.0) return null
        // Flutter Android converts native wheel axes to logical scroll pixels
        // with a negative sign, so undo that conversion in both dimensions.
        val horizontal = (-dx * density / horizontalFactor).toFloat()
        val vertical = (-dy * density / verticalFactor).toFloat()
        if (!horizontal.isFinite() || !vertical.isFinite() ||
            (horizontal == 0f && vertical == 0f)) return null
        return horizontal to vertical
    }

    fun event(width: Int, height: Int, nx: Double, ny: Double, dx: Double, dy: Double,
              density: Double, horizontalFactor: Double, verticalFactor: Double,
              now: Long): MotionEvent? {
        if (width <= 0 || height <= 0 || !nx.isFinite() || !ny.isFinite()) return null
        val (horizontal, vertical) = axes(dx, dy, density, horizontalFactor, verticalFactor) ?: return null
        val prop = MotionEvent.PointerProperties().apply {
            id = 0
            toolType = MotionEvent.TOOL_TYPE_MOUSE
        }
        val coords = MotionEvent.PointerCoords().apply {
            x = (nx.coerceIn(0.0, 1.0) * (width - 1)).toFloat()
            y = (ny.coerceIn(0.0, 1.0) * (height - 1)).toFloat()
            pressure = 0f
            setAxisValue(MotionEvent.AXIS_HSCROLL, horizontal)
            setAxisValue(MotionEvent.AXIS_VSCROLL, vertical)
        }
        return MotionEvent.obtain(now, now, MotionEvent.ACTION_SCROLL, 1,
            arrayOf(prop), arrayOf(coords), 0, 0, 1f, 1f, 0, 0, InputDevice.SOURCE_MOUSE, 0)
    }
}
