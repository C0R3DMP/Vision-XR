package dev.orion.vision

import android.content.Context
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.os.Process
import android.view.Surface
import java.io.BufferedReader
import java.io.InputStreamReader

/**
 * Runs inside Shizuku's user service process with the shell UID (M3b).
 * Android lets an app launch activities only onto displays it owns, so the
 * virtual display is created here, owned by the shell, as a public
 * display; the app's texture surface is its sink, and `am start --display`
 * and `input -d` from the same UID put a native app on it and drive it.
 * Nothing here runs without Shizuku; the app never holds the privilege.
 */
class OrionShellService : IOrionShell.Stub {
    private val context: Context?
    private val displays = HashMap<Int, VirtualDisplay>()

    // Older Shizuku hosts supply no Context. Keep the binder usable, but
    // decline display creation instead of looking up hidden framework APIs.
    constructor() : super() {
        context = null
    }

    constructor(ctx: Context) : super() {
        context = try {
            // Request resources only. Never load another package's code or
            // override the process identity. Accept only the actual shell UID.
            ctx.createPackageContext("com.android.shell", 0)
                .takeIf { it.applicationInfo.uid == Process.myUid() }
        } catch (_: Exception) {
            null
        }
    }

    override fun createDisplay(surface: Surface, width: Int, height: Int, dpi: Int, name: String): Int {
        val ctx = context ?: return -1
        return try {
            val dm = ctx.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
            // This display never mirrors the phone. Focus, input and app
            // placement remain subject to Android's secondary display policy.
            val flags = DisplayManager.VIRTUAL_DISPLAY_FLAG_PUBLIC or
                DisplayManager.VIRTUAL_DISPLAY_FLAG_OWN_CONTENT_ONLY
            val vd = dm.createVirtualDisplay(name, width, height, dpi, surface, flags) ?: return -1
            val id = try {
                vd.display?.displayId ?: -1
            } catch (_: RuntimeException) {
                -1
            }
            if (id <= 0) {
                vd.release()
                return -1
            }
            displays[id] = vd
            id
        } catch (t: Throwable) {
            -1
        }
    }

    override fun setDisplaySurface(displayId: Int, surface: Surface) {
        displays[displayId]?.surface = surface
    }

    override fun releaseDisplay(displayId: Int) {
        displays.remove(displayId)?.release()
    }

    override fun exec(command: String): String {
        return try {
            val p = ProcessBuilder("sh", "-c", command).redirectErrorStream(true).start()
            val out = BufferedReader(InputStreamReader(p.inputStream)).readText()
            if (p.waitFor() == 0) out else "error: $out"
        } catch (t: Throwable) {
            "error: ${t.message}"
        }
    }

    override fun destroy() {
        for (d in displays.values) d.release()
        displays.clear()
        System.exit(0)
    }
}
