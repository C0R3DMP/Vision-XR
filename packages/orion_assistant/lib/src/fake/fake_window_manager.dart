import 'dart:typed_data';

import '../ports/window_port.dart';

/// A window manager for tests and the desktop latency harness. Windows are
/// records; screenshots are whatever bytes the test provides (a real JPEG of
/// a reel for the harness, a tiny JPEG for unit tests).
class FakeWindowManager implements AssistantWindowPort {
  FakeWindowManager({List<AssistantApp>? apps, this.shotProvider, this.screenshotDelay = Duration.zero})
      : apps = apps ?? defaultApps;

  static const List<AssistantApp> defaultApps = <AssistantApp>[
    AssistantApp(id: 'instagram', title: 'Instagram', url: 'https://www.instagram.com/reels/', aliases: <String>['insta', 'reels', 'ig']),
    AssistantApp(id: 'youtube', title: 'YouTube', url: 'https://m.youtube.com/shorts', aliases: <String>['shorts', 'you tube']),
    AssistantApp(id: 'x', title: 'X', url: 'https://x.com/home', aliases: <String>['twitter']),
    AssistantApp(id: 'docs', title: 'Google Docs', url: 'https://docs.google.com/document/u/0/', aliases: <String>['google docs', 'document']),
    AssistantApp(id: 'notes', title: 'Notes'),
  ];

  @override
  final List<AssistantApp> apps;

  /// Returns the screenshot for a window id, null for none.
  final Uint8List? Function(String id)? shotProvider;
  final Duration screenshotDelay;

  final List<AssistantWindow> _windows = <AssistantWindow>[];
  final List<String> calls = <String>[];

  @override
  List<AssistantWindow> get windows => List<AssistantWindow>.unmodifiable(_windows);

  @override
  AssistantWindow? get focused => _windows.where((w) => w.focused).lastOrNull;

  void _setFocus(String id) {
    for (var i = 0; i < _windows.length; i++) {
      final w = _windows[i];
      _windows[i] = AssistantWindow(
        id: w.id,
        title: w.title,
        kind: w.kind,
        url: w.url,
        pageTitle: w.pageTitle,
        focused: w.id == id,
        ready: w.ready,
        secureField: w.secureField,
      );
    }
    final i = _windows.indexWhere((w) => w.id == id);
    if (i >= 0) _windows.add(_windows.removeAt(i));
  }

  /// Puts a window up without going through the assistant.
  AssistantWindow seed(String id, String title, {String? url, bool focus = true, bool secureField = false}) {
    _windows.removeWhere((w) => w.id == id);
    _windows.add(AssistantWindow(id: id, title: title, url: url, secureField: secureField));
    if (focus) _setFocus(id);
    return focused!;
  }

  @override
  Future<Uint8List?> screenshot(String id, {int maxSide = 768}) async {
    calls.add('screenshot $id');
    if (screenshotDelay > Duration.zero) await Future<void>.delayed(screenshotDelay);
    return shotProvider?.call(id);
  }

  @override
  Future<Uint8List?> cameraFrame({int maxSide = 768}) async {
    calls.add('camera');
    return shotProvider?.call('camera');
  }

  @override
  Future<AssistantWindow> open({String? appId, String? url, String? title, String? layout, String? query}) async {
    var id = appId ?? Uri.tryParse(url ?? '')?.host.replaceAll('www.', '').split('.').first ?? 'web';
    // YouTube's two shapes are two windows, as in the shell.
    if (id == 'youtube' && layout == 'vertical_shorts') id = 'shorts';
    calls.add('open $id${layout == null || layout == 'standard' ? '' : ' $layout'}${query == null ? '' : ' "$query"'}');
    if (query != null) lastQuery[id] = query;
    final existing = _windows.where((w) => w.id == id).firstOrNull;
    if (existing != null) {
      _setFocus(id);
      return focused!;
    }
    _windows.add(AssistantWindow(id: id, title: title ?? id, url: url));
    _setFocus(id);
    return focused!;
  }

  /// The search each window was last opened with.
  final Map<String, String> lastQuery = <String, String>{};

  @override
  Future<void> close(String id) async {
    calls.add('close $id');
    _windows.removeWhere((w) => w.id == id);
    if (_windows.isNotEmpty && focused == null) _setFocus(_windows.last.id);
  }

  @override
  Future<void> focus(String id) async {
    calls.add('focus $id');
    _setFocus(id);
  }

  @override
  Future<void> move(String id, WindowPlace place, {double amount = 1}) async {
    calls.add('move $id ${place.name} $amount');
  }

  @override
  Future<void> resize(String id, double scale) async {
    calls.add('resize $id $scale');
  }

  @override
  Future<AssistantInputResult> inject(String id, AssistantInput input) async {
    final desc = switch (input) {
      TapInput(:final x, :final y) => 'tap $id ${x.toStringAsFixed(2)} ${y.toStringAsFixed(2)}',
      DragInput() => 'drag $id',
      ScrollInput(:final dx, :final dy) => 'scroll $id $dx $dy',
      TypeInput(:final text) => 'type $id "$text"',
      KeyInput(:final key) => 'key $id $key',
      NavigateInput(:final url) => 'navigate $id $url',
    };
    calls.add(desc);
    if (!_windows.any((w) => w.id == id)) {
      return AssistantInputResult(ok: false, error: 'no window $id');
    }
    return const AssistantInputResult(ok: true, latencyMs: 1);
  }
}
