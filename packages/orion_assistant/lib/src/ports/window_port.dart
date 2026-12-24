import 'dart:typed_data';

/// What the assistant knows about one window. Mirrors the contract's
/// `WindowState` without importing the app.
class AssistantWindow {
  const AssistantWindow({
    required this.id,
    required this.title,
    this.kind = 'web',
    this.url,
    this.pageTitle,
    this.focused = false,
    this.ready = true,
    this.secureField = false,
  });

  final String id;
  final String title;
  final String kind;
  final String? url;
  final String? pageTitle;
  final bool focused;
  final bool ready;

  /// A password field is focused: no screenshot, no typing by the assistant.
  final bool secureField;

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'title': pageTitle ?? title,
        'kind': kind,
        if (url != null) 'url': url,
        'focused': focused,
        if (!ready) 'ready': false,
        if (secureField) 'secure_field': true,
      };
}

/// An app the assistant can open by name. Mirrors the contract's AppCatalog.
class AssistantApp {
  const AssistantApp({required this.id, required this.title, this.url, this.aliases = const <String>[]});
  final String id;
  final String title;
  final String? url;

  /// Other names the wearer may say (insta, reels, twitter).
  final List<String> aliases;
}

/// Window placement words the model uses. The host maps them to anchors.
/// The last three change how the window holds its place rather than where
/// it is: [pin] keeps it in the wearer's view wherever they turn ("pin this
/// window to my view"), [leave] leaves it at its place in the room ("leave
/// it here", the default), [follow] lets it travel with them as they walk.
enum WindowPlace { left, right, up, down, closer, farther, center, front, pin, leave, follow }

/// Input the assistant injects into a window. Coordinates are fractions
/// 0..1 of the window content (0,0 top left), the contract's convention.
sealed class AssistantInput {
  const AssistantInput();
}

class TapInput extends AssistantInput {
  const TapInput(this.x, this.y, {this.longPress = false});
  final double x;
  final double y;
  final bool longPress;
}

class DragInput extends AssistantInput {
  const DragInput(this.x1, this.y1, this.x2, this.y2, {this.ms = 300});
  final double x1, y1, x2, y2;
  final int ms;
}

class ScrollInput extends AssistantInput {
  const ScrollInput(this.x, this.y, this.dx, this.dy);
  final double x, y;

  /// Fractions of the texture; positive dy scrolls the content up.
  final double dx, dy;
}

class TypeInput extends AssistantInput {
  const TypeInput(this.text);
  final String text;
}

class KeyInput extends AssistantInput {
  const KeyInput(this.key);

  /// back, home, enter, tab, escape, up, down, left, right, playPause
  final String key;
}

class NavigateInput extends AssistantInput {
  const NavigateInput(this.url);
  final String url;
}

/// Result of one injected action.
class AssistantInputResult {
  const AssistantInputResult({required this.ok, this.error, this.latencyMs = 0});
  final bool ok;
  final String? error;
  final int latencyMs;
}

/// The assistant's view of the window manager. The app implements this on
/// top of the contract's `WindowManager` and `AppCatalog`.
abstract class AssistantWindowPort {
  List<AssistantWindow> get windows;
  AssistantWindow? get focused;
  List<AssistantApp> get apps;

  /// JPEG of the window content, longest side at most [maxSide] px, or null
  /// when there is no texture yet or a secure field is focused.
  Future<Uint8List?> screenshot(String id, {int maxSide = 768});

  /// JPEG of the passthrough camera.
  Future<Uint8List?> cameraFrame({int maxSide = 768});

  /// Opens an app by catalog id, or a URL. Returns the window. [layout] is
  /// one of wide_video (the big 16:9 screen), vertical_shorts (the vertical
  /// feed) and standard; [query] a search to open with (YouTube's results).
  /// An open window that gets a [query] navigates to it.
  Future<AssistantWindow> open({String? appId, String? url, String? title, String? layout, String? query});
  Future<void> close(String id);
  Future<void> focus(String id);
  Future<void> move(String id, WindowPlace place, {double amount = 1});
  Future<void> resize(String id, double scale);
  Future<AssistantInputResult> inject(String id, AssistantInput input);
}
