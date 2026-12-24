import 'package:flutter/services.dart';

/// The trained hand models in Kotlin: their switches, their figures, and the pinch classifier for the
/// synthetic hand of `hands:fake`.
class HandModelsChannel {
  static const _m = MethodChannel('orion/hands/models');

  /// Sends HandTunables.handModelsConfig(); returns the figures.
  static Future<Map<String, dynamic>> configure(Map<String, Object> config) async {
    final r = await _m.invokeMethod<Map<Object?, Object?>>('configure', config);
    return _map(r);
  }

  /// The models' figures: ms per stage (p50, p95), presses, acquisitions by
  /// path, the NPU, fallbacks with their reasons.
  static Future<Map<String, dynamic>> stats() async => _map(await _m.invokeMethod<Map<Object?, Object?>>('stats'));

  /// The pinch classifier on synthetic hands: per hand, its fields as
  /// HandModels puts them in a real result (null when it is off).
  static Future<List<Map<String, dynamic>?>?> annotate({required int tUs, required int width, required int height, required List<Map<String, Object?>> hands}) async {
    final r = await _m.invokeMethod<List<Object?>>('annotate', {'tUs': tUs, 'width': width, 'height': height, 'hands': hands});
    return r?.map((e) => e == null ? null : _map(e as Map<Object?, Object?>)).toList();
  }

  static Map<String, dynamic> _map(Map<Object?, Object?>? r) => r?.map((k, v) => MapEntry(k.toString(), v)) ?? {};
}
