# R24: real render-surface ownership

The foreground lifecycle ticket was previously the only render-loop identity.
Android can replace a SurfaceView's EGL window during surfaceChanged without
changing that ticket or replacing the Flutter offscreen image source. A queued
projection receipt, failure callback, or frame from the previous window could
therefore still satisfy the old checks.

Main now reserves a unique request for each create/change/destroy event,
retiring the previous render session immediately. GL only attaches for the
exact still-current reservation, with an immutable session binding the
actual Handler, HwImageSource, EGLSurface and foreground ticket. Session IDs
never reset within the process. The draw validates that session before
building the draw, immediately before EGL swap, and after successful swap.
Projection, legacy viewport, and automatic-fallback callbacks recheck the
exact owner/session/request on the main thread. Retiring a GL owner invalidates
pending reservations before Flutter changes surfaces.

Surface destruction still fences the captured old GL queue, including where
leave already retired the owner; it never detaches a newer GL owner's
window. The existing 500 ms bound means this is not a guarantee of interrupting
a stuck driver call. The post-swap/posted-callback checks suppress retired
presentation claims. New sessions reset projection notification throttling
so a rejected stale receipt does not suppress a valid new one.

Six new host tests cover exact identity, rapid replacement, destruction before
queued creation, owner retirement, and allocation across instances. The real
strip GLES shader also runs against all four V2 fixtures and V1 with ordinary
neighbor pixels across six dpr values, both orientations, and GL_LINEAR
(60 exact synthetic EGLImage readbacks). These do not prove physical Android
buffer scheduling or headset optics.

Next: tagged **Natural** only through the prepare/actual-latch/swap receipt
protocol, first with complete input cancellation and mode/lifecycle rollback
guards. Repeated display frames may reproject the same owned Flutter latch
without issuing duplicate receipts. Full camera-frustum mode stays disabled.
