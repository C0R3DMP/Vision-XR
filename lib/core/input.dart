import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';

/// Keys that can be sent into a window.
enum InputKey { back, home, enter, tab, escape, up, down, left, right, playPause, backspace, space }

/// One action inside a window. Coordinates are normalised 0..1 across the
/// window's content texture, origin top left, so a screenshot scaled to any
/// size maps back without arithmetic in the caller.
sealed class InputAction {
  const InputAction();

  const factory InputAction.tap(double x, double y) = TapAction;
  const factory InputAction.longPress(double x, double y, {int ms}) = LongPressAction;
  const factory InputAction.swipe(double x1, double y1, double x2, double y2, {int ms}) = SwipeAction;
  const factory InputAction.scroll(double x, double y, double dx, double dy) = ScrollAction;
  const factory InputAction.type(String text) = TypeAction;
  const factory InputAction.key(InputKey key) = KeyAction;
  const factory InputAction.navigate(String url) = NavigateAction;

  String describe();
}

class TapAction extends InputAction {
  const TapAction(this.x, this.y);
  final double x, y;
  @override
  String describe() => 'tap ${x.toStringAsFixed(3)}, ${y.toStringAsFixed(3)}';
}

class LongPressAction extends InputAction {
  const LongPressAction(this.x, this.y, {this.ms = 600});
  final double x, y;
  final int ms;
  @override
  String describe() => 'long press ${x.toStringAsFixed(3)}, ${y.toStringAsFixed(3)} for $ms ms';
}

class SwipeAction extends InputAction {
  const SwipeAction(this.x1, this.y1, this.x2, this.y2, {this.ms = 300});
  final double x1, y1, x2, y2;
  final int ms;
  @override
  String describe() => 'swipe ${x1.toStringAsFixed(2)},${y1.toStringAsFixed(2)} to ${x2.toStringAsFixed(2)},${y2.toStringAsFixed(2)}';
}

/// Scroll at a point by a fraction of the texture. Positive dy moves the
/// content up (the finger goes up), the usual reading direction.
class ScrollAction extends InputAction {
  const ScrollAction(this.x, this.y, this.dx, this.dy);
  final double x, y, dx, dy;
  @override
  String describe() => 'scroll by ${dx.toStringAsFixed(2)}, ${dy.toStringAsFixed(2)}';
}

class TypeAction extends InputAction {
  const TypeAction(this.text);
  final String text;
  @override
  String describe() => 'type ${text.length} characters';
}

class KeyAction extends InputAction {
  const KeyAction(this.key);
  final InputKey key;
  @override
  String describe() => 'key ${key.name}';
}

class NavigateAction extends InputAction {
  const NavigateAction(this.url);
  final String url;
  @override
  String describe() => 'navigate $url';
}

class InputResult {
  const InputResult({required this.ok, this.error, this.latencyMs = 0});
  final bool ok;
  final String? error;
  final int latencyMs;

  static const notReady = InputResult(ok: false, error: 'window not ready');
}

/// Head pose relative to where the wearer looked at start. Radians; yaw
/// positive to the right, pitch positive up, roll positive clockwise.
///
/// [x], [y], [z] are the head's position in the world in metres. They come from
/// ARCore's motion tracking ([positional] true); with rotation only they
/// stay where tracking last left them (zero if it never ran).
class HeadPose {
  const HeadPose({
    required this.yaw,
    required this.pitch,
    required this.roll,
    required this.timestampUs,
    this.x = 0,
    this.y = 0,
    this.z = 0,
    this.positional = false,
  });
  final double yaw, pitch, roll;
  final int timestampUs;
  final double x, y, z;

  /// The position is tracked (6DoF) on this pose.
  final bool positional;

  HeadPose copyWith({double? yaw, double? pitch, double? roll, int? timestampUs, double? x, double? y, double? z, bool? positional}) => HeadPose(
        yaw: yaw ?? this.yaw,
        pitch: pitch ?? this.pitch,
        roll: roll ?? this.roll,
        timestampUs: timestampUs ?? this.timestampUs,
        x: x ?? this.x,
        y: y ?? this.y,
        z: z ?? this.z,
        positional: positional ?? this.positional,
      );

  static const zero = HeadPose(yaw: 0, pitch: 0, roll: 0, timestampUs: 0);
}

enum Handedness { left, right, unknown }

/// A point or a direction in the world frame (x right, y up, z forward
/// from the start pose, metres; the head is at the origin).
typedef WorldPoint = ({double x, double y, double z});

/// One tracked hand. Points are normalised 0..1 in the camera image.
///
/// The fields after [timestampMs] are the hand in 3D; they are null when the tracker has no
/// geometry for the frame (a hand built by a test from image points only).
class HandState {
  const HandState({
    required this.hand,
    required this.landmarks,
    required this.pinch,
    required this.pinching,
    required this.timestampMs,
    this.id = 0,
    this.score = 1,
    this.quality = true,
    this.captureUs = 0,
    this.rayOrigin,
    this.rayDir,
    this.pressRayDir,
    this.indexTipWorld,
    this.pinchPointWorld,
    this.depthM,
    this.pinchDistanceM,
    this.pinchRatio,
    this.releaseAtRatio,
    this.latencyUs,
    this.armed = false,
  });

  final Handedness hand;
  final List<Offset> landmarks;

  /// 0 open to 1 closed, from the thumb tip to index tip distance over the
  /// hand size.
  final double pinch;
  final bool pinching;
  final int timestampMs;

  /// The track: stable while the hand stays in view, whatever its label.
  final int id;

  /// MediaPipe's handedness score.
  final double score;

  /// The confidence gate passed on this frame (score, landmarks in the image).
  final bool quality;

  /// The camera frame's capture time, elapsedRealtime microseconds.
  final int captureUs;

  /// The pointer ray in the world: from [rayOrigin] along [rayDir] (unit),
  /// filtered and predicted. In the default sight mode it starts at the head
  /// and passes through the pinch point as the wearer sees it.
  final WorldPoint? rayOrigin;
  final WorldPoint? rayDir;

  /// While pinching: the ray from just before the fingers began to close
  /// (the rewind), which the press is aimed with.
  final WorldPoint? pressRayDir;

  /// The index tip and the pinch point in the world, metres.
  final WorldPoint? indexTipWorld;
  final WorldPoint? pinchPointWorld;

  /// The hand's distance from the camera along its axis, metres.
  final double? depthM;

  /// Thumb tip to index tip, metres.
  final double? pinchDistanceM;

  /// The tip distance over the hand's size (wrist to middle knuckle), the
  /// value the pinch runs on, and while pressed the
  /// ratio the fingers must open to for a release.
  final double? pinchRatio;
  final double? releaseAtRatio;

  /// Capture to this state, microseconds, when the clocks are synced.
  final int? latencyUs;

  /// The fingers were seen apart long enough that a pinch can press.
  final bool armed;

  bool get present => landmarks.length >= 21;
  Offset get wrist => landmarks[0];
  Offset get thumbTip => landmarks[4];
  Offset get indexMcp => landmarks[5];
  Offset get indexTip => landmarks[8];
  Offset get middleTip => landmarks[12];

  /// Where the pointer is: between the two pinching tips, which stays put
  /// while the fingers close.
  Offset get pointer => Offset((thumbTip.dx + indexTip.dx) / 2, (thumbTip.dy + indexTip.dy) / 2);
}

/// Where one hand's ray meets the scene, for the hit cursor and the HUD.
class HandPointer {
  const HandPointer({
    required this.handId,
    required this.eyePx,
    this.hitWorld,
    this.windowId,
    this.pressing = false,
    this.poking = false,
  });

  final int handId;

  /// The pointer in the left eye view, logical px.
  final Offset eyePx;

  /// Where the ray meets a window plane, null when it meets none.
  final WorldPoint? hitWorld;
  final String? windowId;
  final bool pressing;
  final bool poking;
}

class GazeState {
  const GazeState({required this.pose, required this.screenCursor});
  final HeadPose pose;

  /// The cursor in the left eye view, logical px (the optical axis).
  final Offset screenCursor;
}

enum PointerSource { hand, touch, assistant }

enum WindowRegionKind { bar, close, grab, resize, content, field, control }

/// What a pointer is over.
class WindowHit {
  const WindowHit({required this.windowId, required this.region, required this.contentPoint, this.regionTag});
  final String windowId;
  final WindowRegionKind region;

  /// Normalised 0..1 inside the content texture, when the hit is in the
  /// content, else the point inside the whole window.
  final Offset contentPoint;

  /// An optional name a chrome control gives itself (for example 'home').
  final String? regionTag;
}

/// The unified pointer: hands, phone touch or the assistant.
sealed class PointerSignal {
  const PointerSignal({required this.source, required this.eyeSpace, required this.hit});
  final PointerSource source;

  /// Logical px in the left eye view.
  final Offset eyeSpace;
  final WindowHit? hit;
}

class PointerDown extends PointerSignal {
  const PointerDown({required super.source, required super.eyeSpace, required super.hit});
}

class PointerMove extends PointerSignal {
  const PointerMove({required super.source, required super.eyeSpace, required super.hit});
}

class PointerUp extends PointerSignal {
  const PointerUp({required super.source, required super.eyeSpace, required super.hit});
}

class PointerHover extends PointerSignal {
  const PointerHover({required super.source, required super.eyeSpace, required super.hit});
}

// Text fields and the glass keyboard (contract section 3b).

enum TextTargetKind { text, email, password, number, search, url, textarea, contentEditable, flutterField }

class TextTarget {
  const TextTarget({
    required this.windowId,
    required this.kind,
    required this.secure,
    this.placeholder,
    this.value,
    this.bounds,
    this.language = 'en',
  });

  /// The window that holds the field; 'shell' for the app's own fields.
  final String windowId;
  final TextTargetKind kind;

  /// Password fields: never logged, never screenshotted for the assistant.
  final bool secure;
  final String? placeholder;

  /// Current text, null when secure.
  final String? value;

  /// Normalised 0..1 in the window content, when known.
  final Rect? bounds;

  /// 'en' or 'ar'.
  final String language;

  @override
  String toString() => 'TextTarget($windowId, ${kind.name}${secure ? ', secure' : ''})';
}

/// Implemented by orion_glass and registered once by the app.
abstract class KeyboardHost {
  void showKeyboard(TextTarget target);
  void hideKeyboard();
}

/// What the keyboard sends back. The shell routes it to the focused field.
abstract class KeyboardInput {
  Future<void> typeText(String text);
  Future<void> key(InputKey key);
  Future<void> dismiss();
}

/// Everything the wearer does, in one place. The shell fills it; the glass
/// widgets and the assistant read it.
class InputHub {
  final ValueNotifier<HeadPose> head = ValueNotifier(HeadPose.zero);
  final ValueNotifier<List<HandState>> hands = ValueNotifier(const []);
  final ValueNotifier<GazeState> gaze = ValueNotifier(const GazeState(pose: HeadPose.zero, screenCursor: Offset.zero));
  final ValueNotifier<TextTarget?> focusedText = ValueNotifier(null);

  /// The pointer position in the left eye view, or null without a hand or a
  /// touch. The gaze cursor is used when no hand is seen.
  final ValueNotifier<Offset?> pointerPosition = ValueNotifier(null);
  final ValueNotifier<WindowHit?> hover = ValueNotifier(null);
  final ValueNotifier<bool> pinching = ValueNotifier(false);
  // Physical mouse owns input until release/disconnect or inactivity.
  final ValueNotifier<bool> mouseActive = ValueNotifier(false);

  /// When the last hand press went down (ms since epoch), for the press flash.
  final ValueNotifier<int> lastPress = ValueNotifier(0);

  /// Each hand's pointer: where its ray meets the scene this frame.
  final ValueNotifier<List<HandPointer>> handPointers = ValueNotifier(const []);

  final StreamController<PointerSignal> _pointer = StreamController.broadcast();

  Stream<PointerSignal> get pointer => _pointer.stream;

  KeyboardHost? keyboardHost;
  late KeyboardInput keyboard;

  /// The Shizuku route is on and bound: apps with a package open natively.
  bool nativeApps = false;

  /// The window under the gaze cursor right now.
  WindowHit? Function() gazeHitResolver = () => null;
  WindowHit? gazeHit() => gazeHitResolver();

  void emitPointer(PointerSignal s) => _pointer.add(s);

  void dispose() {
    _pointer.close();
  }
}
