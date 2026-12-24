package dev.orion.vision

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The native compositor's rotation math (PoseMath) against the shell's own
 * projection: the cases are written by test/spatial/compositor_math_test.dart
 * from HeadTracker.poseFromSensor and SceneGeometry.projectWorld.
 */
class PoseMathTest {
    private fun arr(a: JSONArray) = DoubleArray(a.length()) { a.getDouble(it) }

    private val fixture: JSONObject by lazy {
        val text = javaClass.classLoader!!.getResourceAsStream("compositor_fixture.json")!!.bufferedReader().readText()
        JSONObject(text)
    }

    @Test
    fun quaternionToMatrixIsTheSensorManagers() {
        val cases = fixture.getJSONArray("cases")
        for (i in 0 until cases.length()) {
            val c = cases.getJSONObject(i)
            val q = arr(c.getJSONArray("quatT"))
            val want = arr(c.getJSONArray("mT"))
            val got = DoubleArray(9)
            PoseMath.quatToMatrix(q[0], q[1], q[2], q[3], got)
            for (k in 0 until 9) assertEquals("case $i entry $k", want[k], got[k], 1e-9)
        }
    }

    @Test
    fun sourcePxMatchesTheShellsProjection() {
        val cases = fixture.getJSONArray("cases")
        var n = 0
        for (i in 0 until cases.length()) {
            val c = cases.getJSONObject(i)
            val rot = c.getInt("displayRotation")
            val rollSign = c.getDouble("rollSign")
            val hT = DoubleArray(9)
            val hN = DoubleArray(9)
            PoseMath.headFromSensor(arr(c.getJSONArray("mT")), rot, rollSign, hT)
            PoseMath.headFromSensor(arr(c.getJSONArray("mNow")), rot, rollSign, hN)
            val s = DoubleArray(9)
            PoseMath.source(hT, hN, s)
            val axis = arr(c.getJSONArray("axis"))
            val focal = c.getDouble("focal")
            val pts = c.getJSONArray("points")
            for (k in 0 until pts.length()) {
                val p = arr(pts.getJSONArray(k))
                val got = PoseMath.sourcePx(s, axis[0], axis[1], focal, p[0], p[1])
                assertNotNull(got)
                assertEquals("case $i point $k x", p[2], got!![0], 0.01)
                assertEquals("case $i point $k y", p[3], got[1], 0.01)
                n++
            }
        }
        assertTrue(n >= 80)
    }

    @Test
    fun theSameRotationIsTheIdentity() {
        val c = fixture.getJSONArray("cases").getJSONObject(0)
        val h = DoubleArray(9)
        PoseMath.headFromSensor(arr(c.getJSONArray("mT")), 1, 1.0, h)
        val s = DoubleArray(9)
        PoseMath.source(h, h, s)
        for (k in 0 until 9) assertEquals(if (k % 4 == 0) 1.0 else 0.0, s[k], 1e-12)
        assertEquals(0.0, PoseMath.angleDeg(s), 1e-6)
    }
}
