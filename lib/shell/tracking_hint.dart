import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../core/head_tracker.dart';
import 'brand.dart';
import 'scene.dart';

/// The head-locked hint while ARCore looks for the room: "Move the phone
/// slowly to start tracking", 10 degrees above straight ahead in each eye.
/// Nothing while it tracks or when ARCore is off.
class TrackingHint extends StatelessWidget {
  const TrackingHint({super.key, required this.isLeft, required this.scene, required this.state, this.failure});

  final bool isLeft;
  final SceneGeometry scene;
  final ValueListenable<SpatialState> state;
  final String? Function()? failure;

  static String textFor(String? failure) => switch (failure) {
        'insufficient_light' => 'More light, please: tracking needs to see the room',
        'excessive_motion' => 'Hold still a moment: tracking is starting',
        'insufficient_features' => 'Look at something with detail to start tracking',
        _ => 'Move the phone slowly to start tracking',
      };

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<SpatialState>(
        valueListenable: state,
        builder: (context, s, _) {
          if (s != SpatialState.searching) return const SizedBox.shrink();
          const widthPt = 520.0;
          final k = scene.stereo ? scene.uiPxPerPt : 1.0;
          final at = scene.stereo ? scene.headLocked(isLeft, 0, 10) : Offset(scene.eyeSize.width / 2, scene.eyeSize.height * 0.3);
          return Positioned(
            left: at.dx - widthPt / 2 * k,
            top: at.dy,
            child: IgnorePointer(
              child: Transform.scale(
                scale: k,
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: widthPt,
                  child: Center(
                    child: DecoratedBox(
                      decoration: BoxDecoration(color: const Color(0xB3000000), borderRadius: BorderRadius.circular(18)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
                        child: Text(
                          textFor(failure?.call()),
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontFamily: Orion.display, fontSize: 17, color: Orion.textWhite),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );
}
