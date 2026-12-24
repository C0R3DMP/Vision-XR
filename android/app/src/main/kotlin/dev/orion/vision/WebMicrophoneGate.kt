package dev.orion.vision

import java.net.URI
import java.util.Locale

/** Only exact, secure top-level origins can ask for web microphone access. */
internal object WebMicOrigin {
    fun of(address: String?): String? {
        val uri = try { URI(address ?: return null) } catch (_: Exception) { return null }
        if (uri.scheme?.lowercase(Locale.ROOT) != "https" || uri.rawUserInfo != null) return null
        val host = uri.host?.lowercase(Locale.ROOT) ?: return null
        val port = uri.port
        if (port != -1 && port !in 1..65535) return null
        return "https://$host" + if (port == -1 || port == 443) "" else ":$port"
    }

    fun eligible(request: String?, topLevel: String?, resources: Array<String>, audioResource: String): Boolean =
        resources.size == 1 && resources[0] == audioResource &&
            of(request)?.let { it == of(topLevel) } == true
}

/**
 * Main-thread-only, single pending permission. A retired Android dialog keeps
 * its lease until the callback returns, so its result cannot grant a new page.
 * Android permission UI can pause the Activity; only a still-owned successful
 * request may complete on resume. Stop/thermal/navigation always cancel.
 */
internal class WebMicrophoneGate<T : Any> {
    private enum class Stage { CONSENT, ANDROID, READY }
    private class Pending<T>(
        val owner: T,
        val valid: () -> Boolean,
        val reply: (Boolean) -> Unit,
        var stage: Stage = Stage.CONSENT,
    )
    private var pending: Pending<T>? = null
    private var androidOwner: Pending<T>? = null
    private var foreground = false
    val androidDialogOutstanding: Boolean get() = androidOwner != null

    fun begin(owner: T, valid: () -> Boolean, reply: (Boolean) -> Unit): Boolean {
        if (!foreground || pending != null || androidOwner != null || !valid()) {
            reply(false)
            return false
        }
        pending = Pending(owner, valid, reply)
        return true
    }

    fun consent(owner: T, allow: Boolean, hasAndroidPermission: Boolean, launch: () -> Boolean) {
        val p = pending ?: return
        if (p.owner !== owner || p.stage != Stage.CONSENT) return
        if (!allow || !foreground || !p.valid()) {
            finish(p, false)
            return
        }
        if (hasAndroidPermission) {
            p.stage = Stage.READY
            completeReady()
            return
        }
        p.stage = Stage.ANDROID
        androidOwner = p
        if (!launch()) {
            if (androidOwner === p) androidOwner = null
            finish(p, false)
        }
    }

    fun androidResult(granted: Boolean) {
        val p = androidOwner ?: return
        androidOwner = null
        if (pending !== p || p.stage != Stage.ANDROID) return
        if (!granted || !p.valid()) {
            finish(p, false)
            return
        }
        p.stage = Stage.READY
        completeReady()
    }

    fun resume() {
        foreground = true
        completeReady()
    }

    fun pause() {
        foreground = false
        pending?.takeIf { it.stage == Stage.CONSENT }?.let { finish(it, false) }
    }

    fun stop() {
        foreground = false
        pending?.let { finish(it, false) }
    }

    fun cancel(owner: T, notify: Boolean = true) {
        val p = pending ?: return
        if (p.owner !== owner) return
        if (notify) finish(p, false) else pending = null
    }

    private fun completeReady() {
        val p = pending ?: return
        if (foreground && p.stage == Stage.READY) finish(p, p.valid())
    }

    private fun finish(p: Pending<T>, grant: Boolean) {
        if (pending !== p) return
        pending = null
        p.reply(grant)
    }
}
