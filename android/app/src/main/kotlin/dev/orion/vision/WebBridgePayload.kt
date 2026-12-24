package dev.orion.vision

import org.json.JSONObject

/** Limit the page-facing bridge to its focus protocol; native supplies identity. */
internal object WebBridgePayload {
    fun decode(json: String): Map<String, Any?>? = try {
        val o = JSONObject(json)
        val event = o.optString("event")
        if (event != "focus" && event != "blur") null
        else {
            val map = HashMap<String, Any?>()
            map["event"] = event
            if (event == "focus") {
                val secure = o.optBoolean("secure", false)
                map["secure"] = secure
                for (k in listOf("kind", "placeholder", "language")) {
                    (o.opt(k) as? String)?.let { map[k] = it }
                }
                if (!secure) (o.opt("value") as? String)?.let { map["value"] = it }
                val b = o.optJSONArray("bounds")
                if (b != null && b.length() == 4) {
                    val vals = (0 until 4).map { b.optDouble(it, Double.NaN) }
                    if (vals.all { it.isFinite() }) map["bounds"] = vals
                }
            }
            map
        }
    } catch (_: Exception) {
        null
    }
}
