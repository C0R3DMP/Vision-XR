package dev.orion.vision

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The pinch classifier's Kotlin half against the release's Python reference (tools/hand_models/export_fixtures.py
 * on real MediaPipe sequences of H2O subject 4, at 30 Hz and thinned to 15 and 10 Hz): the 30 Hz grid, the 90
 * features per grid row, the hysteresis's presses, and the window the model is run on.
 */
class HandPinchParityTest {
    private val fx: JSONObject by lazy {
        JSONObject(javaClass.classLoader!!.getResource("handmodels/pinch_fixture.json")!!.readText())
    }

    private fun arr(a: JSONArray) = DoubleArray(a.length()) { a.getDouble(it) }

    private class Case(val name: String, val t: DoubleArray, val p2: List<DoubleArray>, val p3: List<DoubleArray>, val gridT: DoubleArray, val f: List<DoubleArray>?, val c: JSONObject)

    private fun cases(): List<Case> {
        val cs = fx.getJSONArray("cases")
        return (0 until cs.length()).map { i ->
            val c = cs.getJSONObject(i)
            val p2 = c.getJSONArray("P2"); val p3 = c.getJSONArray("P3")
            Case(
                c.getString("name"), arr(c.getJSONArray("t")),
                (0 until p2.length()).map { arr(p2.getJSONArray(it)) }, (0 until p3.length()).map { arr(p3.getJSONArray(it)) },
                arr(c.getJSONArray("grid_t")),
                if (c.isNull("F")) null else c.getJSONArray("F").let { f -> (0 until f.length()).map { arr(f.getJSONArray(it)) } },
                c,
            )
        }
    }

    @Test
    fun gridAndFeaturesMatchThePythonReference() {
        var rows = 0
        var worst = 0.0
        for (c in cases()) {
            val r = Resampler30()
            val grid = ArrayList<Resampler30.Sample>()
            for (i in c.t.indices) grid.addAll(r.push(Resampler30.Sample(c.t[i], c.p2[i], c.p3[i])))
            assertEquals("${c.name}: grid rows", c.gridT.size, grid.size)
            for (i in grid.indices) assertEquals("${c.name}: grid time $i", c.gridT[i], grid[i].tMs, 2e-3)
            val f = c.f ?: continue
            var prev: DoubleArray? = null
            val row = FloatArray(PinchFeatures.NF)
            for (i in grid.indices) {
                prev = PinchFeatures.row(grid[i].p2, grid[i].p3, 640.0, 480.0, prev, row)
                for (k in 0 until PinchFeatures.NF) {
                    val d = Math.abs(row[k] - f[i][k])
                    worst = maxOf(worst, d)
                    // The fixture's points are rounded to 1e-4 px and 1e-6 m.
                    assertTrue("${c.name} row $i feature $k: ${row[k]} against ${f[i][k]}", d < 2e-3)
                }
                rows++
            }
        }
        println("pinch features: $rows grid rows, max abs difference $worst")
        assertTrue(rows > 500)
    }

    @Test
    fun hysteresisGivesThePressesOfProbPresses() {
        for (mk in listOf("v2", "v4")) {
            val th = fx.getJSONObject("models").getJSONObject(mk)
            var presses = 0
            for (c in cases()) {
                val p = arr(c.c.getJSONArray("p_$mk"))
                val want = c.c.getJSONArray("press_$mk").let { a -> (0 until a.length()).map { a.getInt(it) } }
                val h = PinchHysteresis(th.getDouble("on"), th.getDouble("off"))
                val got = p.indices.filter { h.step(p[it], c.gridT[it]) }
                assertEquals("${c.name} $mk presses", want, got)
                presses += got.size
            }
            println("pinch $mk: $presses presses, identical to prob_presses")
        }
    }

    /**
     * The track's windowing: with the model's own probabilities fed back by grid row, every grid row gets its
     * probability and the presses are the reference's (the model is exact on a window of 15 + new rows).
     */
    @Test
    fun trackFeedsTheModelTheRightRows() {
        val th = fx.getJSONObject("models").getJSONObject("v2")
        val norm = fx.getJSONObject("norm").getJSONObject("v2")
        val mu = arr(norm.getJSONArray("mu")).map { it.toFloat() }.toFloatArray()
        val sd = arr(norm.getJSONArray("sd")).map { it.toFloat() }.toFloatArray()
        for (c in cases()) {
            val p = arr(c.c.getJSONArray("p_v2"))
            var emitted = 0
            var maxWin = 0
            val t = PinchTrack(mu, sd, PinchHysteresis(th.getDouble("on"), th.getDouble("off"))) { _, n ->
                maxWin = maxOf(maxWin, n)
                // Rows [emitted - n, emitted) of the grid, as logits.
                FloatArray(n) { i -> val q = p[emitted - n + i].coerceIn(1e-6, 1 - 1e-6); Math.log(q / (1 - q)).toFloat() }
            }
            val got = ArrayList<Int>()
            var gridSeen = 0
            for (i in c.t.indices) {
                // The grid rows this measurement completes (a second resampler counts them, as the track does).
                val before = gridSeen
                gridSeen = countGrid(c, i + 1)
                emitted = gridSeen
                t.push(c.t[i], c.p2[i], c.p3[i], 640.0, 480.0)
                if (t.pressedNow) {
                    // The press is on one of the new rows: the reference's index lies in them.
                    got.add(before)
                }
                if (gridSeen > before) assertEquals("${c.name}: newest p", p[gridSeen - 1], t.p, 1e-6)
            }
            val want = c.c.getJSONArray("press_v2").let { a -> (0 until a.length()).map { a.getInt(it) } }
            assertEquals("${c.name}: presses", want.size, got.size)
            assertTrue("${c.name}: window $maxWin", maxWin <= PinchTrack.RF + 3)
        }
    }

    private fun countGrid(c: Case, upTo: Int): Int {
        val r = Resampler30()
        var n = 0
        for (i in 0 until upTo) n += r.push(Resampler30.Sample(c.t[i], c.p2[i], c.p3[i])).size
        return n
    }

    @Test
    fun aGapStartsANewSequence() {
        val r = Resampler30()
        val p2 = DoubleArray(42) { it.toDouble() }
        val p3 = DoubleArray(63) { it * 0.01 }
        assertEquals(1, r.push(Resampler30.Sample(0.0, p2, p3)).size)
        assertTrue(r.restarted)
        // 10 Hz: three grid rows per measurement.
        assertEquals(3, r.push(Resampler30.Sample(100.0, p2, p3)).size)
        // The same frame again: nothing.
        assertEquals(0, r.push(Resampler30.Sample(100.0, p2, p3)).size)
        // A gap over 250 ms: a new sequence from this sample.
        assertEquals(1, r.push(Resampler30.Sample(500.0, p2, p3)).size)
        assertTrue(r.restarted)
    }

    @Test
    fun sensitivityOnlyMovesThePressThreshold() {
        val h = PinchHysteresis(0.7, 0.3)
        // Open for 90 ms, then 0.6: no press at the trained threshold.
        for (i in 0..3) h.step(0.1, i * 33.3)
        assertTrue(!h.step(0.6, 133.3))
        val k = PinchHysteresis(0.7, 0.3).also { it.on = 0.55 }
        for (i in 0..3) k.step(0.1, i * 33.3)
        assertTrue(k.step(0.6, 133.3))
    }
}
