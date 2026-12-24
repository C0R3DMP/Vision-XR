import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;

import '../core/hand_geometry.dart';
import '../core/hand_tracker.dart' show HandClock, LatencyWindow;
import '../core/hand_tunables.dart';
import '../core/input.dart';
import '../core/spatial_input_fence.dart';
import '../core/one_euro.dart';
import '../core/window_manager.dart';
import '../windows/window_manager_impl.dart';
import 'interaction.dart';
import 'ray_caster.dart';
import 'scene.dart';

/// Turns the hands into real Flutter pointer events in the left eye view, so
/// every widget there (the glass chrome, the keyboard, the home view) gets
/// taps, drags and hover exactly as from a finger and a mouse.
///
/// Each hand's ray (HandTracker) is met with the planes the left eye drew
/// last frame; the point it meets is projected into the left eye with that
/// frame's pose, and the event goes there, so Flutter's hit test, which runs
/// back through the same perspective transform, lands on that point of that
/// window. A pinch is a touch pointer (down, move, up); the open hand is a
/// mouse that hovers, one per hand; a fingertip pushed into a near window
/// is a touch too (poke). While pressed, the pointer holds still until the
/// ray has moved past a small slop, and a press on a window keeps meeting
/// that window's plane (or, for a window being moved, the sphere its grab
/// point lies on) wherever the hand goes. Two hands pinching on a window
/// scale it. Without a hand the gaze cursor hovers. The phone's screen
/// remaps right-half touches to the left eye in TouchRemap.
class PointerSynth {
  PointerSynth({
    required this.hub,
    required this.windows,
    required this.registry,
    required this.scene,
    this.interaction,
    this.inputFence,
    HandTunables? tunables,
    int? Function()? nowUs,
  })  : tunables = tunables ?? HandTunables(),
        nowUs = nowUs ?? HandClock.instance.nowNativeUs;

  final InputHub hub;
  final WindowManagerImpl windows;
  final RegionRegistry registry;
  SceneGeometry Function() scene;
  WindowInteraction? interaction;
  final HandTunables tunables;
  final SpatialInputFence? inputFence;
  bool _running = false;
  final Map<int, ({int device, Offset last, SpatialInputLease? lease})> _assistantContacts = {};
  int? Function() nowUs;

  static const int handTouchDevice = 9001;
  static const int handMouseDevice = 9002;
  static const int gazeMouseDevice = handMouseDevice;

  int _pointerId = 900000;
  final Map<int, _Ptr> _ptrs = {};
  int? _owner;
  _Scale? _scale;
  final Set<int> _mouseAdded = {};
  int _lastHandsMs = 0;
  Timer? _gazeTimer;

  /// Capture of the camera frame to the pointer event, microseconds.
  final LatencyWindow captureToPointer = LatencyWindow();
  final Map<int, int> _lastCapture = {};
  int events = 0;

  void start() {
    if (_running) return;
    _running = true;
    hub.hands.addListener(_onHands);
    hub.mouseActive.addListener(_onMouseOwnership);
    // The gaze cursor hovers when no hand has been seen for a moment.
    _gazeTimer = Timer.periodic(const Duration(milliseconds: 50), (_) => _gazeHover());
  }

  void stop() {
    _running = false;
    hub.hands.removeListener(_onHands);
    hub.mouseActive.removeListener(_onMouseOwnership);
    _gazeTimer?.cancel();
    _gazeTimer = null;
    // Runtime stops this listener before HandTracker publishes empty hands.
    // End every owned contact now, or Flutter retains its hit-test owner.
    _resetContacts();
  }

  /// The coordinator calls after admission has closed. No listener/timer
  /// destruction, because a fresh presentation may later re-enable input.
  bool drainSpatial(SpatialInputLease lease) {
    final fence = inputFence;
    if (fence == null || !fence.ownsClosed(lease)) return false;
    _resetContacts(tagged: true, lease: lease);
    return fence.ownsClosed(lease) && _ptrs.isEmpty && _assistantContacts.isEmpty;
  }

  void _resetContacts({bool tagged = false, SpatialInputLease? lease}) {
    final fence = inputFence;
    bool stillOwns() => lease == null || fence?.ownsClosed(lease) == true;
    _endScale();
    for (final p in _ptrs.values.toList()) {
      if (!stillOwns()) return;
      if (p.down) _cancel(p);
    }
    for (final id in _assistantContacts.keys.toList()) {
      if (!stillOwns()) return;
      _cancelAssistant(id);
    }
    for (final device in _mouseAdded.toList()) {
      if (!stillOwns()) return;
      _dispatch(PointerRemovedEvent(timeStamp: _ts, kind: PointerDeviceKind.mouse,
          device: device, position: hub.pointerPosition.value ?? Offset.zero));
    }
    if (!stillOwns()) return;
    _mouseAdded.clear();
    _ptrs.clear();
    _owner = null;
    _mouseBoundary.clear();
    _mouseReentry = tagged;
    _lastHandsMs = 0;
    _lastCapture.clear();
    hub.handPointers.value = const [];
    hub.pinching.value = false;
    hub.pointerPosition.value = null;
    hub.hover.value = null;
  }

  // Rays -------------------------------------------------------------------

  /// The hand's ray in the world. A hand without one (built from image
  /// points only) is aimed through its image point as the left eye shows it.
  (Vector3, Vector3) _rayOf(HandState h, {bool press = false}) {
    final d = press ? (h.pressRayDir ?? h.rayDir) : h.rayDir;
    if (d != null) {
      final o = h.rayOrigin;
      return (o == null ? Vector3.zero() : v3(o), v3(d).normalized());
    }
    final px = scene().cameraPoint(true, h.pointer);
    return RayCaster.eyeRay(scene(), px, registry.drawnPose);
  }

  RayHit _follow(_Ptr p, Vector3 o, Vector3 d) {
    final cap = interaction?.captureFor(p.pointerId);
    final s = scene();
    return switch (cap) {
      PlaneCapture(:final plane) => RayCaster.onPlane(o, d, plane, registry, s),
      SphereCapture(:final radius) => RayCaster.onSphere(o, d, radius, registry, s),
      null => RayCaster.cast(o, d, registry, s),
    };
  }

  // The hands --------------------------------------------------------------

  // Remember the final samples from the mouse epoch. HandTracker can reuse
  // identical HandState objects across a missing frame; their identity and
  // capture time must survive resetting the contacts.
  final Map<int, HandState> _mouseBoundary = {};
  bool _mouseReentry = false;

  void _rememberMouseBoundary() {
    for (final h in hub.hands.value) {
      if (!h.present) continue;
      _mouseBoundary.remove(h.id);
      _mouseBoundary[h.id] = h;
    }
    while (_mouseBoundary.length > 8) {
      _mouseBoundary.remove(_mouseBoundary.keys.first);
    }
  }

  bool _freshAfterMouse(HandState h) {
    final old = _mouseBoundary[h.id];
    if (old == null) return true;
    if (!_newerSample(h, old)) return false;
    _mouseBoundary.remove(h.id);
    return true;
  }

  bool _newerSample(HandState current, HandState previous) =>
      !identical(current, previous) &&
      (current.captureUs > 0 && previous.captureUs > 0
        ? current.captureUs > previous.captureUs
        : current.timestampMs > previous.timestampMs);

  void _onMouseOwnership() {
    if (inputFence?.permits() == false) return;
    if (!hub.mouseActive.value) {
      _rememberMouseBoundary();
      return;
    }
    _mouseReentry = true;
    _mouseBoundary.clear();
    _rememberMouseBoundary();
    _endScale();
    for (final p in _ptrs.values) {
      if (p.down) _cancel(p);
    }
    for (final device in _mouseAdded) {
      _dispatch(PointerRemovedEvent(timeStamp: _ts, kind: PointerDeviceKind.mouse,
          device: device, position: hub.pointerPosition.value ?? Offset.zero));
    }
    _mouseAdded.clear();
    _ptrs.clear();
    hub.handPointers.value = const [];
    hub.pinching.value = false;
    hub.pointerPosition.value = null;
    hub.hover.value = null;
  }

  bool _admitted(SpatialInputLease? lease) =>
      inputFence == null || inputFence!.admits(lease);

  void _onHands() {
    final lease = inputFence?.snapshot();
    if (!_admitted(lease)) return;
    if (hub.mouseActive.value) {
      _rememberMouseBoundary();
      return;
    }
    // Block retained samples and duplicate capture times at release. Other
    // hands may acquire independently; one closed hand must not block them.
    final hands = [for (final h in hub.hands.value)
      if (h.present && (inputFence?.acceptsCapture(h.captureUs) ?? true) && _freshAfterMouse(h)) h];
    final now = DateTime.now().millisecondsSinceEpoch;
    final seen = {for (final h in hands) h.id};
    final pointers = <HandPointer>[];
    if (hands.isNotEmpty) _lastHandsMs = now;
    // Cancel gone hands before stepping this frame's hands. Otherwise a new
    // pinch can see a stale owner and try to scale a vanished hand rather
    // than start its own touch.
    for (final id in _ptrs.keys.toList()) {
      if (!_admitted(lease)) return;
      if (seen.contains(id)) continue;
      final p = _ptrs.remove(id)!;
      if (p.down) _cancel(p);
      if (_scale != null && (_scale!.first == id || _scale!.second == id)) _endScale();
      if (_owner == id) _owner = null;
      if (_mouseAdded.remove(p.mouseDevice)) {
        _dispatch(PointerRemovedEvent(timeStamp: _ts, kind: PointerDeviceKind.mouse, device: p.mouseDevice, position: p.lastPx));
      }
    }
    // The hand holding the press goes first, so its events lead.
    hands.sort((a, b) => (a.id == _owner ? 0 : 1).compareTo(b.id == _owner ? 0 : 1));
    for (final h in hands) {
      if (!_admitted(lease)) return;
      final p = _ptrs.putIfAbsent(h.id, () => _Ptr(h.id, _freeMouseDevice())
        ..mouseWarmup = _mouseReentry
        ..mouseNeedsPinchOpen = _mouseReentry);
      // HandTracker deliberately reuses the exact last HandState during a
      // short dropout. Keep its visible pointer and held contact, but do
      // not turn an old sample into another move, poke-arm frame or pinch.
      final afterMouse = p.mouseWarmup || p.mouseNeedsPinchOpen;
      if (!identical(p.last, h) &&
          (!afterMouse || p.last == null || _newerSample(h, p.last!))) {
        p.last = h;
        final (o, d) = _rayOf(h);
        _step(h, p, o, d);
      } else if (!p.poking) {
        // A retained sample denotes a gap, not continuous approach.
        p.pokeArmed = 0;
        p.pokePlane = null;
      }
      pointers.add(HandPointer(
        handId: h.id,
        eyePx: p.lastPx,
        hitWorld: p.lastHit != null ? wp(p.lastHit!.point) : (p.headLocked != null && p.lastPoint != null ? wp(p.lastPoint!) : null),
        windowId: p.lastHit?.plane.id,
        pressing: p.down || p.inScale,
        poking: p.poking,
      ));
    }
    if (!_admitted(lease)) return;
    if (_scale != null) _updateScale();
    hub.handPointers.value = pointers;
    if (pointers.isEmpty) {
      hub.pinching.value = false;
      return;
    }
    final primary = _ptrs[_owner] ?? _ptrs[pointers.first.handId]!;
    hub.hover.value = _windowHit(primary.lastPx, primary.lastHit);
    hub.pinching.value = _ptrs.values.any((p) => p.down || p.inScale);
    hub.pointerPosition.value = primary.lastPx;
  }

  void _step(HandState h, _Ptr p, Vector3 o, Vector3 d) {
    // A fresh, confident non-pinching frame unlocks hover and starts poke
    // warmup. Pinch unlocks separately only after its actual armed/open
    // frame. Poke-only hands never need a valid pinch ratio.
    if (p.mouseWarmup || (p.mouseNeedsPinchOpen && h.pinching)) {
      if (p.down) _cancel(p);
      p.pokeArmed = 0;
      p.pokePlane = null;
      if (h.quality && !h.pinching) {
        p.mouseWarmup = false;
        if (h.armed) p.mouseNeedsPinchOpen = false;
      }
      _hover(h, p, o, d);
      return;
    }
    if (p.mouseNeedsPinchOpen && h.quality && !h.pinching && h.armed) {
      p.mouseNeedsPinchOpen = false;
    }
    final pendingScale = p.pendingScalePointer;
    if (pendingScale != null) {
      if (!h.pinching) {
        p.pendingScalePointer = null;
        _hover(h, p, o, d);
        return;
      }
      // Only the exact contact that this second pinch joined may scale.
      // A release or replacement press by that hand must not turn the
      // previously blocked pinch into a fresh single-hand click.
      if (_ptrs[_owner]?.pointerId != pendingScale) {
        p.pendingScalePointer = null;
        p.waitOpen = true;
      }
    }
    if (p.waitOpen) {
      if (!h.pinching) p.waitOpen = false;
      _hover(h, p, o, d);
      return;
    }
    if (p.inScale) {
      if (!h.pinching) _endScale();
      return;
    }
    if (p.poking) {
      _pokeStep(h, p);
      return;
    }
    if (h.pinching && !p.down) {
      if (_owner == null) {
        final (po, pd) = _rayOf(h, press: true);
        _press(h, p, po, pd);
      } else if (_owner != h.id && _scale == null) {
        _startScale(h, p);
      } else {
        _hover(h, p, o, d);
      }
    } else if (h.pinching && p.down) {
      _drag(h, p, o, d);
    } else if (!h.pinching && p.down) {
      _release(h, p, o, d);
    } else {
      if (!_pokeStep(h, p)) _hover(h, p, o, d);
    }
  }

  void _hover(HandState h, _Ptr p, Vector3 o, Vector3 d) {
    final r = RayCaster.cast(o, d, registry, scene());
    p.lastPx = r.eyePx;
    p.lastHit = r.hit;
    p.headLocked = r.headLocked;
    p.lastPoint = r.point;
    final hit = r.headLocked != null ? null : _windowHit(r.eyePx, r.hit);
    _mouse(p.mouseDevice, r.eyePx, hit, PointerSource.hand);
    _record(h, 'hover', r);
    // The hover target, noted when it changes (in memory).
    final target = _target(r, hit);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    // At most one change per hand every 300 ms (a ray on a region edge
    // would flicker); the target is noted once it has held.
    if (target != p.hoverTarget && nowMs - p.hoverLoggedMs >= 300) {
      p.hoverTarget = target;
      p.hoverLoggedMs = nowMs;
    }
  }

  /// The target's name: `hud/<control>` for a head-locked
  /// control, `<window>/<region>[:tag]`, or `nothing`.
  String _target(RayHit r, WindowHit? hit) {
    if (r.headLocked != null) return 'hud/${_hudName(r)}';
    if (hit == null) return 'nothing';
    return '${hit.windowId}/${hit.region.name}${hit.regionTag == null ? '' : ':${hit.regionTag}'}';
  }

  /// A head-locked target's name: the button under the ray when one is
  /// (`toolbar/home`), else the bar (`toolbar`, `controlbar`).
  String _hudName(RayHit r) {
    final c = registry.headLockedControlAt(r.eyePx);
    return c != null && c.startsWith('${r.headLocked}/') ? c : r.headLocked!;
  }

  void _press(HandState h, _Ptr p, Vector3 o, Vector3 d, {RayHit? at}) {
    final r = at ?? RayCaster.cast(o, d, registry, scene());
    _pointerId++;
    p.pointerId = _pointerId;
    p.down = true;
    p.frozen = true;
    p.pressPx = r.eyePx;
    // The pressed point in the room: a release inside the slop goes back to
    // it through the pose drawn at that moment, so a head that drifted
    // during the pinch does not carry the release off a small key.
    p.pressWorld = r.hit == null ? null : r.point.clone();
    p.pressDir = d;
    // The ray at the press frame (fingers closed) against the rewound one:
    // the slop is measured from the closed fingers, and a drag is offset by
    // the difference, so the closing never moves the pointer.
    final now = h.rayDir == null ? d : v3(h.rayDir!);
    p.pressFrameDir = now;
    final (ya, pa) = anglesOf(d);
    final (yb, pb) = anglesOf(now);
    p.offsetYaw = ya - yb;
    p.offsetPitch = pa - pb;
    p.lastPx = r.eyePx;
    p.lastHit = r.hit;
    p.rangeAtPress = _reach(h);
    p.reachFilter = OneEuro(minCutoff: tunables.pushMinCutoffHz, beta: 2.0);
    p.pokeArmed = 0;
    _owner = h.id;
    _dispatch(PointerDownEvent(
      timeStamp: _stamp(h),
      pointer: p.pointerId,
      kind: PointerDeviceKind.touch,
      device: handTouchDevice,
      position: r.eyePx,
    ));
    p.headLocked = r.headLocked;
    p.lastPoint = r.point;
    final hit = r.headLocked != null ? null : _windowHit(r.eyePx, r.hit);
    hub.emitPointer(PointerDown(source: PointerSource.hand, eyeSpace: r.eyePx, hit: hit));
    _record(h, 'down', r);
    p.downAtMs = DateTime.now().millisecondsSinceEpoch;
    p.moves = 0;
    p.travelPx = 0;
    p.pressTarget = _target(r, hit);
    hub.lastPress.value = DateTime.now().millisecondsSinceEpoch;
  }

  /// The current ray with the press's rewind offset.
  Vector3 _offsetDir(_Ptr p, Vector3 d) {
    if (p.offsetYaw == 0 && p.offsetPitch == 0) return d;
    final (y, pi) = anglesOf(d);
    return directionOfAngles(y + p.offsetYaw, pi + p.offsetPitch);
  }

  /// The hand's reach: the pinch point's distance from the head (the ray's
  /// origin), so walking does not read as a push.
  static double? _reach(HandState h) {
    final pp = h.pinchPointWorld, o = h.rayOrigin;
    if (pp == null) return null;
    return o == null ? v3(pp).length : (v3(pp) - v3(o)).length;
  }

  void _drag(HandState h, _Ptr p, Vector3 o, Vector3 rawDir) {
    // Push and pull a held window with the hand's reach: its distance from
    // the head, not its camera depth, so a sideways sweep at a constant
    // reach does not pull. A reach change past the dead band also ends the
    // press's freeze: the hand moving straight toward the body changes no
    // direction, yet the window must come nearer.
    final ia = interaction;
    final reach = _reach(h);
    var pushing = false;
    if (ia != null && ia.heldPointer == p.pointerId && reach != null && p.rangeAtPress != null && tunables.pushEnabled && tunables.pushGain > 0) {
      final smooth = p.reachFilter?.filter(reach, h.captureUs) ?? reach;
      final delta = smooth - p.rangeAtPress!;
      final band = tunables.pushDeadbandM;
      final push = delta.abs() <= band ? 0.0 : tunables.pushGain * (delta - band * delta.sign);
      ia.pushPull(push, minM: tunables.pushMinM, maxM: tunables.pushMaxM, gain: tunables.pushGain);
      pushing = push != 0;
    }
    if (p.frozen) {
      final moved = angleBetween(rawDir, p.pressFrameDir ?? p.pressDir!) * 180 / math.pi;
      if (moved <= tunables.pressSlopDeg && !pushing) return;
      p.frozen = false;
    }
    final d = _offsetDir(p, rawDir);
    final r = _follow(p, o, d);
    final delta = r.eyePx - p.lastPx;
    p.moves++;
    p.travelPx += delta.distance;
    p.headLocked = r.headLocked;
    p.lastPoint = r.point;
    p.lastPx = r.eyePx;
    p.lastHit = r.hit;
    _dispatch(PointerMoveEvent(
      timeStamp: _stamp(h),
      pointer: p.pointerId,
      kind: PointerDeviceKind.touch,
      device: handTouchDevice,
      position: r.eyePx,
      delta: delta,
    ));
    hub.emitPointer(PointerMove(source: PointerSource.hand, eyeSpace: r.eyePx, hit: _windowHit(r.eyePx, r.hit)));
    _record(h, 'move', r);
  }

  void _release(HandState h, _Ptr p, Vector3 o, Vector3 d) {
    // A press that never left the slop releases where it pressed: the
    // opening fingers must not carry a tap off its target. A poke releases
    // where the fingertip last was.
    final RayHit r;
    if (p.poking) {
      r = RayHit(p.lastHit, p.lastHit?.point ?? Vector3.zero(), p.lastPx);
    } else if (p.frozen) {
      final w = p.pressWorld;
      r = RayHit(p.lastHit, w ?? Vector3.zero(), w == null ? p.pressPx : RayCaster.toEye(scene(), registry, w), headLocked: w == null ? p.headLocked : null);
    } else {
      r = _follow(p, o, _offsetDir(p, d));
    }
    _dispatch(PointerUpEvent(
      timeStamp: _stamp(h),
      pointer: p.pointerId,
      kind: PointerDeviceKind.touch,
      device: handTouchDevice,
      position: r.eyePx,
    ));
    final hit = _windowHit(r.eyePx, r.hit);
    hub.emitPointer(PointerUp(source: PointerSource.hand, eyeSpace: r.eyePx, hit: hit));
    _record(h, 'up', r);
    p.down = false;
    p.poking = false;
    p.lastPx = r.eyePx;
    if (_owner == h.id) _owner = null;
  }

  void _cancel(_Ptr p) {
    _dispatch(PointerCancelEvent(timeStamp: _ts, pointer: p.pointerId, kind: PointerDeviceKind.touch, device: handTouchDevice, position: p.lastPx));
    hub.emitPointer(PointerUp(source: PointerSource.hand, eyeSpace: p.lastPx, hit: null));
    p.down = false;
    p.poking = false;
    if (_owner == p.id) _owner = null;
  }

  // Poke -------------------------------------------------------------------

  /// The index tip against the near planes: hover in front, press at the
  /// surface, release when it comes back out. Returns true when the poke
  /// handled the hand this frame.
  bool _pokeStep(HandState h, _Ptr p) {
    if (!tunables.pokeEnabled || !h.quality || h.indexTipWorld == null) {
      if (p.poking && p.down) _cancel(p);
      p.pokeArmed = 0;
      p.pokePlane = null;
      return false;
    }
    final tip = v3(h.indexTipWorld!);
    PlaneHit? best;
    double bestS = double.infinity;
    for (final plane in registry.planes.values) {
      if (plane.centre.length > tunables.pokeMaxDistanceM) continue;
      final s = plane.signedDistance(tip);
      final rel = tip - plane.centre;
      final hit = PlaneHit(plane, s, rel.dot(plane.right), rel.dot(plane.up), plane.pointAt(rel.dot(plane.right), rel.dot(plane.up)));
      if (!hit.inBox) continue;
      if (s > tunables.pokeHoverM || s < -0.08) continue;
      if (s < bestS) {
        bestS = s;
        best = hit;
      }
    }
    if (p.poking && p.down) {
      // A poke owns its original plane. A new foreground plane or a
      // removed window must never receive its move or finish its tap.
      final captured = registry.planes[p.pokePlane];
      if (captured == null || (best != null && best.plane.id != p.pokePlane)) {
        _cancel(p);
        p.pokeArmed = 0;
        p.pokePlane = null;
        return true;
      }
      // best can be null on a normal withdrawal past the hover range;
      // that is a release only if the fingertip actually withdrew from
      // its own plane (not because it left the box or went too deep).
      if (best == null && captured.signedDistance(tip) <= tunables.pokeReleaseM) {
        _cancel(p);
        p.pokeArmed = 0;
        p.pokePlane = null;
        return true;
      }
      if (best == null || bestS > tunables.pokeReleaseM) {
        final px = best == null ? p.lastPx : RayCaster.toEye(scene(), registry, best.point);
        _release(h, p, Vector3.zero(), Vector3(0, 0, 1));
        p.lastPx = px;
        return true;
      }
      final px = RayCaster.toEye(scene(), registry, best.point);
      final delta = px - p.lastPx;
      p.lastPx = px;
      p.lastHit = best;
      _dispatch(PointerMoveEvent(timeStamp: _stamp(h), pointer: p.pointerId, kind: PointerDeviceKind.touch, device: handTouchDevice, position: px, delta: delta));
      return true;
    }
    if (best == null || h.pinching) {
      p.pokeArmed = 0;
      p.pokePlane = null;
      return false;
    }
    if (p.pokePlane != best.plane.id) {
      p.pokeArmed = 0;
      p.pokePlane = best.plane.id;
    }
    final r = RayHit(best, best.point, RayCaster.toEye(scene(), registry, best.point));
    // A poke must be seen coming: the fingertip in front of the surface for
    // a few frames first, so a hand that ends up at a plane (a released
    // window, a depth error) does not press by itself.
    if (bestS > tunables.pokePressM + 0.015) p.pokeArmed++;
    if (bestS <= tunables.pokePressM && _owner == null && p.pokeArmed >= 3) {
      _press(h, p, Vector3.zero(), best.point.normalized(), at: r);
      p.offsetYaw = 0;
      p.offsetPitch = 0;
      p.poking = true;
      p.frozen = false;
      return true;
    }
    if (bestS <= tunables.pokePressM) p.pokeArmed = 0;
    p.lastPx = r.eyePx;
    p.lastHit = r.hit;
    _mouse(p.mouseDevice, r.eyePx, _windowHit(r.eyePx, r.hit), PointerSource.hand);
    return true;
  }

  // Two hands --------------------------------------------------------------

  void _startScale(HandState second, _Ptr p2) {
    final p1 = _ptrs[_owner];
    final first = p1?.last;
    if (p1 == null || first == null) return;
    final id = interaction?.heldWindow ?? p1.lastHit?.plane.id;
    final w = id == null ? null : windows.byId(id);
    if (w == null) {
      // A second pinch during a HUD/empty-space press cannot scale. It
      // must open before starting a new touch when the first hand releases.
      p2.waitOpen = true;
      p2.pendingScalePointer = null;
      return;
    }
    final (_, d1) = _rayOf(first);
    final (_, d2) = _rayOf(second);
    final a0 = angleBetween(d1, d2);
    if (a0 < 0.02) {
      p2.pendingScalePointer = p1.pointerId;
      return;
    }
    p2.pendingScalePointer = null;
    // The first hand's press becomes the scale: its touch is cancelled so the
    // content gets no tap and a moved window stays where it is.
    _cancel(p1);
    _owner = p1.id;
    p1.inScale = true;
    p2.inScale = true;
    _scale = _Scale(p1.id, p2.id, w.id, w.widthM, a0);
  }

  void _updateScale() {
    final s = _scale!;
    final a = _ptrs[s.first]?.last, b = _ptrs[s.second]?.last;
    if (a == null || b == null || !a.pinching || !b.pinching) {
      _endScale();
      return;
    }
    final (_, d1) = _rayOf(a);
    final (_, d2) = _rayOf(b);
    final f = angleBetween(d1, d2) / s.angle0;
    windows.resize(s.windowId, widthM: s.width0 * f.clamp(0.3, 3.0));
  }

  void _endScale() {
    final s = _scale;
    if (s == null) return;
    _scale = null;
    for (final id in [s.first, s.second]) {
      final p = _ptrs[id];
      if (p == null) continue;
      p.inScale = false;
      p.down = false;
      // A hand still pinched must open before it can press again.
      if (p.last?.pinching ?? false) p.waitOpen = true;
    }
    _owner = null;
  }

  // Gaze -------------------------------------------------------------------

  void _gazeHover() {
    if (inputFence?.permits() == false || hub.mouseActive.value) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastHandsMs < 400) return;
    final s = scene();
    final pos = s.gazeCursor(true);
    hub.pointerPosition.value = pos;
    final hit = windows.hitTest(pos, registry);
    hub.hover.value = hit;
    _mouse(gazeMouseDevice, pos, hit, PointerSource.touch);
  }

  // Dispatch ---------------------------------------------------------------

  Duration get _ts => SchedulerBinding.instance.currentSystemFrameTimeStamp;

  /// Touch events carry the camera frame's capture time, so a fling gets the
  /// hand's real velocity.
  Duration _stamp(HandState h) => h.captureUs > 0 ? Duration(microseconds: h.captureUs) : _ts;

  void _dispatch(PointerEvent e) {
    if (inputFence?.permits() == false && e is! PointerCancelEvent &&
        e is! PointerRemovedEvent) {
      return;
    }
    events++;
    try {
      GestureBinding.instance.handlePointerEvent(e);
    } catch (err) {
      // A widget's own error must not stop the hand.
      // ignore: avoid_print
    }
  }

  int _freeMouseDevice() {
    final used = {for (final p in _ptrs.values) p.mouseDevice};
    var d = handMouseDevice;
    while (used.contains(d)) {
      d++;
    }
    return d;
  }

  void _mouse(int device, Offset pos, WindowHit? hit, PointerSource source) {
    if (!_mouseAdded.contains(device)) {
      _dispatch(PointerAddedEvent(timeStamp: _ts, kind: PointerDeviceKind.mouse, device: device, position: pos));
      _mouseAdded.add(device);
    }
    _dispatch(PointerHoverEvent(timeStamp: _ts, kind: PointerDeviceKind.mouse, device: device, position: pos));
    hub.emitPointer(PointerHover(source: source, eyeSpace: pos, hit: hit));
  }

  /// What the pointer is over, for the assistant and the HUD: the window the
  /// ray met, its smallest region under the px, the point in its content.
  WindowHit? _windowHit(Offset px, PlaneHit? hit) {
    if (hit == null || windows.byId(hit.plane.id) == null) return windows.hitTest(px, registry);
    WindowRegionKind kind = WindowRegionKind.content;
    String? tag;
    double best = double.infinity;
    for (final r in registry.of(hit.plane.id)) {
      if (!r.rect.contains(px)) continue;
      final area = r.rect.width * r.rect.height;
      if (area < best) {
        best = area;
        kind = r.kind;
        tag = r.tag;
      }
    }
    final c = hit.contentPoint;
    return WindowHit(
      windowId: hit.plane.id,
      region: kind,
      contentPoint: Offset(c.dx.clamp(0.0, 1.0), c.dy.clamp(0.0, 1.0)),
      regionTag: tag,
    );
  }

  void _record(HandState h, String phase, RayHit r) {
    final now = nowUs();
    final lat = now != null && h.captureUs > 0 ? now - h.captureUs : null;
    // A hand held over a dropout repeats its old frame: not a new sample.
    final fresh = (_lastCapture[h.id] ?? -1) != h.captureUs;
    _lastCapture[h.id] = h.captureUs;
    if (fresh && lat != null && lat > 0 && lat < 2000000) captureToPointer.add(lat);
  }

  // The assistant ----------------------------------------------------------

  void _cancelAssistant(int id) {
    final contact = _assistantContacts.remove(id);
    if (contact == null) return;
    _dispatch(PointerCancelEvent(timeStamp: _ts, pointer: id,
      kind: PointerDeviceKind.touch, device: contact.device, position: contact.last));
  }

  bool _ownsAssistant(int id, SpatialInputLease? lease) =>
      _assistantContacts.containsKey(id) && _admitted(lease);

  /// A drag from the assistant: every delayed movement/up owns the lease
  /// from before DOWN. Retired gestures never synthesize a new click.
  Future<void> dragFromTo(Offset from, Offset to, int ms) async {
    final lease = inputFence?.snapshot();
    if (!_admitted(lease)) return;
    final hit = windows.hitTest(from, registry);
    final id = ++_pointerId;
    const device = handTouchDevice + 11;
    _assistantContacts[id] = (device: device, last: from, lease: lease);
    _dispatch(PointerDownEvent(timeStamp: _ts, pointer: id, kind: PointerDeviceKind.touch, device: device, position: from));
    if (!_ownsAssistant(id, lease)) { _cancelAssistant(id); return; }
    hub.emitPointer(PointerDown(source: PointerSource.assistant, eyeSpace: from, hit: hit));
    final steps = (ms / 16).clamp(2, 60).round();
    var last = from;
    for (var i = 1; i <= steps; i++) {
      await Future<void>.delayed(Duration(milliseconds: ms ~/ steps));
      if (!_ownsAssistant(id, lease)) { _cancelAssistant(id); return; }
      final f = i / steps;
      final e = 1 - (1 - f) * (1 - f);
      final p = Offset(from.dx + (to.dx - from.dx) * e, from.dy + (to.dy - from.dy) * e);
      _assistantContacts[id] = (device: device, last: p, lease: lease);
      _dispatch(PointerMoveEvent(timeStamp: _ts, pointer: id, kind: PointerDeviceKind.touch, device: device, position: p, delta: p - last));
      last = p;
    }
    if (!_ownsAssistant(id, lease)) { _cancelAssistant(id); return; }
    _assistantContacts.remove(id);
    _dispatch(PointerUpEvent(timeStamp: _ts, pointer: id, kind: PointerDeviceKind.touch, device: device, position: to));
    if (_admitted(lease)) {
      hub.emitPointer(PointerUp(source: PointerSource.assistant, eyeSpace: to, hit: windows.hitTest(to, registry)));
    }
  }

  /// A tap from the assistant or a test, at left eye px.
  void tapAt(Offset pos) {
    final lease = inputFence?.snapshot();
    if (!_admitted(lease)) return;
    final hit = windows.hitTest(pos, registry);
    final id = ++_pointerId;
    const device = handTouchDevice + 10;
    _assistantContacts[id] = (device: device, last: pos, lease: lease);
    _dispatch(PointerDownEvent(timeStamp: _ts, pointer: id, kind: PointerDeviceKind.touch, device: device, position: pos));
    if (!_ownsAssistant(id, lease)) { _cancelAssistant(id); return; }
    hub.emitPointer(PointerDown(source: PointerSource.assistant, eyeSpace: pos, hit: hit));
    Future<void>.delayed(const Duration(milliseconds: 60), () {
      if (!_ownsAssistant(id, lease)) { _cancelAssistant(id); return; }
      _assistantContacts.remove(id);
      _dispatch(PointerUpEvent(timeStamp: _ts, pointer: id, kind: PointerDeviceKind.touch, device: device, position: pos));
      if (_admitted(lease)) {
        hub.emitPointer(PointerUp(source: PointerSource.assistant, eyeSpace: pos, hit: hit));
      }
    });
  }
}

/// One hand's pointer.
class _Ptr {
  _Ptr(this.id, this.mouseDevice);
  final int id;
  final int mouseDevice;
  HandState? last;
  int pointerId = 0;
  bool down = false;
  bool frozen = false;
  bool poking = false;
  bool inScale = false;
  bool waitOpen = false;
  int? pendingScalePointer;
  bool mouseWarmup = false;
  bool mouseNeedsPinchOpen = false;
  Offset pressPx = Offset.zero;
  Vector3? pressWorld;
  int pokeArmed = 0;
  String? pokePlane;
  Vector3? pressDir;
  Vector3? pressFrameDir;
  double offsetYaw = 0, offsetPitch = 0;
  Offset lastPx = Offset.zero;
  PlaneHit? lastHit;
  double? rangeAtPress;
  OneEuro? reachFilter;

  // The head-locked control the ray met last, and the point it met.
  String? headLocked;
  Vector3? lastPoint;

  // For the gesture log.
  String? hoverTarget;
  int hoverLoggedMs = 0;
  String pressTarget = 'nothing';
  int downAtMs = 0;
  int moves = 0;
  double travelPx = 0;
}

class _Scale {
  _Scale(this.first, this.second, this.windowId, this.width0, this.angle0);
  final int first, second;
  final String windowId;
  final double width0, angle0;
}
