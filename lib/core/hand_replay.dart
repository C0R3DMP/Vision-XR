import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Offset, Rect;

import 'package:vector_math/vector_math_64.dart' show Vector3;

import 'camera_geometry.dart';
import 'hand_geometry.dart';
import 'input.dart';

/// One hand as the tracker reports it.
class RawHand {
  const RawHand({required this.label, required this.score, required this.image, this.imageZ = const [], this.world, this.model});

  /// MediaPipe's 'Left', 'Right' or 'Unknown'.
  final String label;
  final double score;

  /// 21 points normalised 0..1 in the upright analysis image.
  final List<Offset> image;

  /// MediaPipe's relative depth per image landmark (unused by the geometry).
  final List<double> imageZ;

  /// 21 points in metres, hand-centred, camera axes; null when absent.
  final List<Vector3>? world;

  /// What the trained hand models said of this hand; null when every model switch is off.
  final HandModelOut? model;

  static List<Offset> _pts2(List<double> v) => [for (var i = 0; i + 2 < v.length; i += 3) Offset(v[i], v[i + 1])];
  static List<double> _z(List<double> v) => [for (var i = 0; i + 2 < v.length; i += 3) v[i + 2]];
  static List<Vector3> _pts3(List<double> v) => [for (var i = 0; i + 2 < v.length; i += 3) Vector3(v[i], v[i + 1], v[i + 2])];

  factory RawHand.fromMap(Map<Object?, Object?> h) {
    final lm = (h['landmarks'] as List).map((v) => (v as num).toDouble()).toList();
    final w = (h['world'] as List?)?.map((v) => (v as num).toDouble()).toList();
    return RawHand(
      label: h['hand'] as String? ?? 'Unknown',
      score: (h['score'] as num?)?.toDouble() ?? 1.0,
      image: _pts2(lm),
      imageZ: _z(lm),
      world: w == null || w.length < 63 ? null : _pts3(w),
      model: HandModelOut.fromMap(h),
    );
  }

  Map<String, Object> toJson() => {
        'hand': label,
        'score': _r(score, 3),
        'landmarks': [
          for (var i = 0; i < image.length; i++) ...[_r(image[i].dx, 5), _r(image[i].dy, 5), _r(i < imageZ.length ? imageZ[i] : 0, 4)],
        ],
        if (world != null) 'world': [for (final p in world!) ...[_r(p.x, 5), _r(p.y, 5), _r(p.z, 5)]],
        ...?model?.toJson(),
      };
}

/// The hand models' part of one hand (HandModels.kt): where its points came
/// from, and the pinch classifier's probability, state and events.
class HandModelOut {
  const HandModelOut({
    this.src,
    this.pinchP,
    this.pinchDown = false,
    this.pinchPress = false,
    this.pinchRelease = false,
    this.pinchNear,
    this.pinchOn,
    this.pinchModel,
  });

  /// mediapipe, lm_mp2, lm_r2, det or fake.
  final String? src;
  final double? pinchP;
  final bool pinchDown;
  final bool pinchPress;
  final bool pinchRelease;

  /// The highest probability of a rise that fell back without a press.
  final double? pinchNear;
  final double? pinchOn;
  final String? pinchModel;

  static HandModelOut? fromMap(Map<Object?, Object?> h) {
    if (h['src'] == null && h['pinchP'] == null) return null;
    return HandModelOut(
      src: h['src'] as String?,
      pinchP: (h['pinchP'] as num?)?.toDouble(),
      pinchDown: h['pinchDown'] as bool? ?? false,
      pinchPress: h['pinchPress'] as bool? ?? false,
      pinchRelease: h['pinchRelease'] as bool? ?? false,
      pinchNear: (h['pinchNear'] as num?)?.toDouble(),
      pinchOn: (h['pinchOn'] as num?)?.toDouble(),
      pinchModel: h['pinchModel'] as String?,
    );
  }

  Map<String, Object> toJson() => {
        'src': ?src,
        if (pinchP != null) 'pinchP': (pinchP! * 1000).round() / 1000,
        if (pinchP != null) 'pinchDown': pinchDown,
        if (pinchPress) 'pinchPress': true,
        if (pinchRelease) 'pinchRelease': true,
        if (pinchNear != null) 'pinchNear': (pinchNear! * 1000).round() / 1000,
        'pinchOn': ?pinchOn,
        'pinchModel': ?pinchModel,
      };
}

/// One tracker result: the hands of one camera frame and its times. Times
/// are elapsedRealtime microseconds (the head sensor's clock); 0 when the
/// source did not give them.
class HandFrame {
  const HandFrame({
    required this.hands,
    required this.tMs,
    required this.width,
    required this.height,
    this.captureUs = 0,
    this.arrivedUs = 0,
    this.submitUs = 0,
    this.resultUs = 0,
    this.sentUs = 0,
    this.rateHz = 0,
    this.inferenceMs = 0,
    this.intrinsics,
    this.head,
    this.seen = const Rect.fromLTRB(0, 0, 1, 1),
    this.padded = false,
  });

  /// The model's input had black added around the picture (close hands).
  final bool padded;

  /// Where the camera picture the model looked at lies in the frame's
  /// normalised coordinates: the whole frame, unless the hands' image sees
  /// more than the passthrough (ARCore's 4:3 image under a 16:9 texture),
  /// or the model's input was padded. A point inside it was seen.
  final Rect seen;

  final List<RawHand> hands;

  /// The camera timestamp MediaPipe was given, ms.
  final int tMs;
  final int width, height;
  final int captureUs, arrivedUs, submitUs, resultUs, sentUs;
  final double rateHz, inferenceMs;
  final CameraIntrinsics? intrinsics;

  /// In a replay: the head pose at the capture time, as recorded.
  final HeadPose? head;

  /// The capture time, or the MediaPipe time when the source gave none.
  int get timeUs => captureUs != 0 ? captureUs : tMs * 1000;

  static int _us(Object? ns) => ns == null ? 0 : ((ns as num).toDouble() / 1000).round();

  factory HandFrame.fromChannel(Map<String, dynamic> e) => HandFrame(
        hands: [for (final h in (e['hands'] as List? ?? const [])) RawHand.fromMap(h as Map<Object?, Object?>)],
        tMs: (e['t'] as num?)?.toInt() ?? 0,
        width: (e['width'] as num?)?.toInt() ?? 0,
        height: (e['height'] as num?)?.toInt() ?? 0,
        captureUs: _us(e['captureNs']),
        arrivedUs: _us(e['arrivedNs']),
        submitUs: _us(e['submitNs']),
        resultUs: _us(e['resultNs']),
        sentUs: _us(e['sentNs']),
        rateHz: (e['rateHz'] as num?)?.toDouble() ?? 0,
        inferenceMs: (e['inferenceMs'] as num?)?.toDouble() ?? 0,
        intrinsics: CameraIntrinsics.fromMap(e['intrinsics'] as Map<Object?, Object?>?),
      );

  /// From the channel, mapped onto the passthrough the wearer sees: the
  /// model's input may be padded and scaled (`input`), and with ARCore the
  /// hands' CPU image and the passthrough texture are two pictures of one
  /// sensor (`intrinsics` and its `view`); see camera_geometry.dart.
  factory HandFrame.fromChannelInView(Map<String, dynamic> e) {
    final f = HandFrame.fromChannel(e);
    final input = HandInputGeometry.fromMap(e['input'] as Map<Object?, Object?>?);
    final k = e['intrinsics'] as Map<Object?, Object?>?;
    final view = CameraIntrinsics.fromMap(k?['view'] as Map<Object?, Object?>?);
    if (input == null && view == null) return f;
    return frameToView(f, input, view == null ? null : CameraIntrinsics.fromMap(k), view);
  }

  factory HandFrame.fromJson(Map<String, dynamic> j) {
    final h = j['head'] as Map<String, dynamic>?;
    return HandFrame(
      hands: [for (final x in (j['hands'] as List? ?? const [])) RawHand.fromMap(x as Map<Object?, Object?>)],
      tMs: (j['t'] as num?)?.toInt() ?? 0,
      width: (j['width'] as num?)?.toInt() ?? 0,
      height: (j['height'] as num?)?.toInt() ?? 0,
      captureUs: (j['captureUs'] as num?)?.toInt() ?? 0,
      arrivedUs: (j['arrivedUs'] as num?)?.toInt() ?? 0,
      submitUs: (j['submitUs'] as num?)?.toInt() ?? 0,
      resultUs: (j['resultUs'] as num?)?.toInt() ?? 0,
      sentUs: (j['sentUs'] as num?)?.toInt() ?? 0,
      rateHz: (j['rateHz'] as num?)?.toDouble() ?? 0,
      inferenceMs: (j['inferenceMs'] as num?)?.toDouble() ?? 0,
      intrinsics: CameraIntrinsics.fromMap(j['intrinsics'] as Map<Object?, Object?>?),
      head: h == null
          ? null
          : HeadPose(
              yaw: (h['yaw'] as num).toDouble(),
              pitch: (h['pitch'] as num).toDouble(),
              roll: (h['roll'] as num?)?.toDouble() ?? 0,
              timestampUs: (h['tUs'] as num?)?.toInt() ?? 0,
            ),
    );
  }

  Map<String, Object?> toJson({HeadPose? head, int? recvUs}) => {
        'type': 'frame',
        't': tMs,
        'width': width,
        'height': height,
        'captureUs': captureUs,
        if (arrivedUs != 0) 'arrivedUs': arrivedUs,
        if (submitUs != 0) 'submitUs': submitUs,
        if (resultUs != 0) 'resultUs': resultUs,
        if (sentUs != 0) 'sentUs': sentUs,
        'recvUs': ?recvUs,
        'rateHz': _r(rateHz, 1),
        'inferenceMs': _r(inferenceMs, 2),
        'intrinsics': ?intrinsics?.toJson(),
        if ((head ?? this.head) != null)
          'head': {
            'yaw': _r((head ?? this.head)!.yaw, 5),
            'pitch': _r((head ?? this.head)!.pitch, 5),
            'roll': _r((head ?? this.head)!.roll, 5),
            'tUs': (head ?? this.head)!.timestampUs,
          },
        'hands': [for (final h in hands) h.toJson()],
      };
}

double _r(double v, int digits) {
  final m = [1, 10, 100, 1000, 10000, 100000, 1000000][digits];
  return (v * m).roundToDouble() / m;
}

/// A recorded hand session: the header line, then one JSON object per line.
///
/// Format `orion-hands-replay`, version 1:
/// - `{"type":"header","format":"orion-hands-replay","version":1,...}` with
///   the device, the drawing field of view, the camera mount and a note;
/// - `{"type":"frame",...}` per tracker result: capture and pipeline times
///   (elapsedRealtime microseconds), the head pose at capture, the hands
///   (image landmarks, world landmarks, label, score), the intrinsics;
/// - `{"type":"pointer",...}` per dispatched pointer update: the frame's
///   capture time, the dispatch time, the left eye px, the window hit and
///   the phase, for the capture-to-pointer latency;
/// - `{"type":"mark","label":...}` written by the test script's steps.
class HandReplay {
  HandReplay(this.header, this.frames, this.pointers, this.marks, [this.scenes = const []]);

  final Map<String, dynamic> header;
  final List<HandFrame> frames;
  final List<Map<String, dynamic>> pointers;
  final List<Map<String, dynamic>> marks;

  /// `scene` records: the drawn planes and windows when they changed.
  final List<Map<String, dynamic>> scenes;

  static HandReplay parse(String text) {
    Map<String, dynamic> header = {};
    final frames = <HandFrame>[];
    final pointers = <Map<String, dynamic>>[];
    final marks = <Map<String, dynamic>>[];
    final scenes = <Map<String, dynamic>>[];
    for (final line in const LineSplitter().convert(text)) {
      if (line.trim().isEmpty) continue;
      final j = jsonDecode(line) as Map<String, dynamic>;
      switch (j['type']) {
        case 'header':
          header = j;
        case 'frame':
          frames.add(HandFrame.fromJson(j));
        case 'pointer':
          pointers.add(j);
        case 'mark':
          marks.add(j);
        case 'scene':
          scenes.add(j);
      }
    }
    return HandReplay(header, frames, pointers, marks, scenes);
  }

  static Future<HandReplay> load(String path) async => parse(await File(path).readAsString());
}
