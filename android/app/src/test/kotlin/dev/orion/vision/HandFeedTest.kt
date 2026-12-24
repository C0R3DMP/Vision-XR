package dev.orion.vision

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The native hand mask's two CPU parts against their references:
 * HandFeed.toView against Dart's HandFrame.fromChannelInView (cases written by
 * test/hands/hand_feed_fixture_test.dart) and HandColour.model against
 * tools/hand_mask/maskmodel.py `colour_model` (cases written by
 * tools/hand_mask/write_colour_fixture.py).
 */
class HandFeedTest {
    private fun arr(a: JSONArray) = DoubleArray(a.length()) { a.getDouble(it) }

    private fun json(name: String): JSONObject =
        JSONObject(javaClass.classLoader!!.getResourceAsStream(name)!!.bufferedReader().readText())

    private fun map(o: JSONObject): Map<String, Any?> {
        val m = HashMap<String, Any?>()
        for (k in o.keys()) {
            val v = o.get(k)
            m[k] = if (v is JSONObject) map(v) else v
        }
        return m
    }

    @Test
    fun landmarksToThePassthroughAsDart() {
        val cases = json("hand_view_fixture.json").getJSONArray("cases")
        assertTrue(cases.length() >= 20)
        for (i in 0 until cases.length()) {
            val c = cases.getJSONObject(i)
            val input = c.getJSONObject("input")
            val geo = doubleArrayOf(input.getDouble("modelW"), input.getDouble("modelH"), input.getDouble("padL"), input.getDouble("padT"), input.getDouble("scale"))
            val got = HandFeed.toView(arr(c.getJSONArray("landmarks")), geo, map(c.getJSONObject("intrinsics")))
            val want = arr(c.getJSONArray("want"))
            assertEquals(want.size, got.size)
            for (k in want.indices) assertEquals("case $i value $k", want[k], got[k].toDouble(), 2e-6)
        }
    }

    @Test
    fun colourModelAsTheHarness() {
        val cases = json("hand_colour_fixture.json").getJSONArray("cases")
        assertTrue(cases.length() >= 10)
        for (i in 0 until cases.length()) {
            val c = cases.getJSONObject(i)
            val got = HandColour.model(arr(c.getJSONArray("skin")), arr(c.getJSONArray("room")), 0.04, 0.97, c.getDouble("thr"))
            val want = arr(c.getJSONArray("want"))
            for (k in want.indices) {
                val tol = maxOf(1e-6, Math.abs(want[k]) * 1e-6)
                assertEquals("case $i value $k", want[k], got[k], tol)
            }
        }
    }

    @Test
    fun samplePointsAsTheHarness() {
        val cases = json("hand_colour_fixture.json").getJSONArray("points")
        for (i in 0 until cases.length()) {
            val c = cases.getJSONObject(i)
            val q = arr(c.getJSONArray("q"))
            val out = FloatArray(HandColour.PER_HAND * 2)
            HandColour.samples(FloatArray(q.size) { q[it].toFloat() }, c.getDouble("width").toFloat(), out, 0)
            val want = arr(c.getJSONArray("want"))
            for (k in want.indices) assertEquals("points $i value $k", want[k], out[k].toDouble(), 2e-5)
        }
    }
}
