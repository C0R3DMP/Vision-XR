// The user service that Shizuku runs with the shell UID (M3b). It owns the
// virtual displays that native apps are launched onto, and runs shell
// commands (am start --display, input -d, cmd package).
package dev.orion.vision;

import android.view.Surface;

interface IOrionShell {
    /** Creates a public, own-content-only virtual display rendering into [surface]; returns its display id, or -1. */
    int createDisplay(in Surface surface, int width, int height, int dpi, String name) = 1;

    /** Replaces the surface of a display after the app recreated its texture. */
    void setDisplaySurface(int displayId, in Surface surface) = 2;

    void releaseDisplay(int displayId) = 3;

    /** Runs a shell command and returns combined output prefixed with error on failure. */
    String exec(String command) = 4;

    /** Stops the service process; the transaction id is the one Shizuku calls. With one id given, every method needs one. */
    void destroy() = 16777114;
}
