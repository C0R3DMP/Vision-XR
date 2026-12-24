import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'native window content sends tap/swipe once; cancels and stale releases do not inject',
    () async {
      final m =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const ch = MethodChannel('orion/shizuku');
      final actions = <Map>[];
      m.setMockMethodCallHandler(ch, (c) async {
        if (c.method == 'createWindow') return {'textureId': 42};
        if (c.method == 'input') {
          actions.add(c.arguments as Map);
          return 'ok';
        }
        return null;
      });
      final wm = WindowManagerImpl(
        input: InputHub(),
        currentGaze: () => (0.0, 0.0),
      );
      const spec = WindowSpec(
        id: 'native_app',
        title: 'Native',
        kind: WindowKind.native,
      );
      await wm.open(spec);
      await wm.contentTouch(spec.id, 'down', const Offset(.4, .5));
      expect(actions, isEmpty);
      await wm.contentTouch(spec.id, 'up', const Offset(.4, .5));
      expect(actions.single['kind'], 'tap');
      await wm.contentTouch(spec.id, 'down', const Offset(.2, .3));
      await wm.contentTouch(spec.id, 'move', const Offset(.7, .8));
      await wm.contentTouch(spec.id, 'up', const Offset(.7, .8), moved: true);
      expect(actions.last['kind'], 'swipe');
      expect(actions.last['x1'], .2);
      expect(actions.last['x2'], .7);
      await wm.contentTouch(spec.id, 'down', const Offset(.3, .3));
      await wm.contentTouch(spec.id, 'cancel', const Offset(.3, .3));
      await wm.contentTouch(spec.id, 'up', const Offset(.3, .3));
      expect(actions.length, 2);
      await wm.contentTouch(spec.id, 'down', const Offset(.3, .3));
      await wm.close(spec.id);
      await wm.open(spec);
      await wm.contentTouch(spec.id, 'up', const Offset(.3, .3));
      expect(actions.length, 2);
      await wm.close(spec.id);
      wm.dispose();
      m.setMockMethodCallHandler(ch, null);
    },
  );
}
