package dev.orion.vision

/** Main-thread scheduled touch lease: old callbacks cannot finish a new gesture. */
internal class WebGestureLease {
    private var generation = 0L
    var active = false
        private set
    fun begin(): Long {
        active = true
        return ++generation
    }
    fun owns(token: Long): Boolean = active && token == generation
    fun finish(token: Long): Boolean {
        if (!owns(token)) return false
        active = false
        return true
    }
    fun cancel(): Boolean {
        val wasActive = active
        active = false
        generation++
        return wasActive
    }
}

/** Focus arrives on the JavaScript interface thread; screenshot work is on
 * main. A secure focus at any point after request invalidates the capture,
 * even if it blurs before PixelCopy returns. Navigation and disposal do too.
 * This protects normal focus races, not a malicious page lying to the bridge. */
internal class WebCaptureFence {
    private var epoch = 0L
    private var live = true
    private var secure = false
    private var block = true
    @Synchronized fun isSecure(): Boolean = secure
    @Synchronized fun focus(value: Boolean) {
        secure = value
        if (value) epoch++
    }
    @Synchronized fun block(value: Boolean) {
        if (block != value) epoch++
        block = value
    }
    @Synchronized fun navigate() {
        secure = false
        epoch++
    }
    @Synchronized fun dispose() {
        live = false
        epoch++
    }
    @Synchronized fun ticket(): Long? =
        if (live && (!secure || !block)) epoch else null
    @Synchronized fun valid(ticket: Long): Boolean =
        live && ticket == epoch && (!secure || !block)
    @Synchronized fun deliver(ticket: Long, action: () -> Unit): Boolean {
        if (!valid(ticket)) return false
        action()
        return true
    }
}
