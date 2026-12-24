# R34 — controlled one-session trial recovery and honest coverage readout

R33 camera overflow correction remains active in the ordinary V1 renderer.
This revision corrects the existing Headset fit read-only estimate so that
the native camera path separates the physical/optical mask, actual camera
source gap, and recovered old finite-UI crop. Flutter fallback still reports
its former finite-layout coverage. Static estimates assume still-view rays;
they do not measure the wearer's lenses, thermal load or head-turn blackout.

The proof-bound tagged Natural path is still not started by production code.
One explicit internal trial entry can arm an exact legacy native bridge,
once per Activity, only when the calibrated full-shell scene is ready.
Native prepare/thaw/refresh reject calls unless this trial was armed and
not ending. No persisted preference, startup activation, test APK, UI
redesign, or default-mode change is introduced.

- Android Back owns an exit independently of Flutter spatial gestures:
  API 29–32 legacy override, SDK-guarded API 33+ Back callback while armed.
  Ordinary Back behavior remains unchanged when not armed.
- Native terminal trial closure retires admission first and creates one
  non-supersedable drain key. No new freeze, prepare or thaw may reopen it.
  Best-effort Web cancellation and external executor drain are bounded;
  camera, sensors and compositor are paused and the Activity finishes.
  The existing startup watchdog and actual native retirement also end trial.
- Dart exact trial arm ACK is required before any tagged prepare. Abort,
  timeout, lost acknowledgement, lifecycle/scene invalidation or dispose
  requests end for the exact bridge. No blind return to legacy on a
  partially prepared owner, and no automated retry.
- User relaunch must create a fresh native bridge and V1 Dart runtime.
  Effective merged manifest and actual Android 13+ Back handling, fresh
  owner reopening, actual camera/hand/mouse behavior and headset comfort
  still require device validation before exposing opt-in. Tagged external
  Shizuku input remains intentionally disabled.

Host and Flutter regression tests validate state, exact terminal admission,
wire ACK and read-only estimate. They do not constitute hardware Back or
optical field verification.
