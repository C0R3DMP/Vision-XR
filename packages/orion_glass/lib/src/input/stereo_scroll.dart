import 'package:flutter/widgets.dart';

/// Scrolling in stereo. A window's widgets are built once per eye, and the
/// hands' pointer reaches only the left eye's copy, so a list scrolled by a
/// drag moved in the left eye and stayed put in the right one (seen on the
/// emulator: Environments showed different rows in the two eyes).
///
/// The shell wraps each window's content in a [StereoScrollScope] with the
/// window's id; the left eye's copy leads. [StereoScroll.controllerOf]
/// returns a controller for a scrollable: the leader's writes its offset to
/// a shared notifier and the follower's jumps to it. Without a scope (tests,
/// the demo page) the scrollable keeps a plain controller.
class StereoScrollScope extends InheritedWidget {
  const StereoScrollScope({super.key, required this.id, required this.leader, required super.child});

  /// The window's id: scrollables are matched across the eyes by it and
  /// their slot.
  final String id;

  /// True in the copy the pointer reaches (the left eye).
  final bool leader;

  static StereoScrollScope? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<StereoScrollScope>();

  @override
  bool updateShouldNotify(StereoScrollScope old) => old.id != id || old.leader != leader;
}

/// A scrollable that follows the leading eye: `StereoScroll(slot: 'list',
/// builder: (context, controller) => ListView(controller: controller, ...))`.
class StereoScroll extends StatefulWidget {
  const StereoScroll({super.key, required this.slot, required this.builder});

  /// Names the scrollable inside its window (two in one window need two).
  final String slot;
  final Widget Function(BuildContext context, ScrollController controller) builder;

  /// The shared offsets, by window id and slot. Public for tests.
  static final Map<String, ValueNotifier<double>> offsets = <String, ValueNotifier<double>>{};

  @override
  State<StereoScroll> createState() => _StereoScrollState();
}

class _StereoScrollState extends State<StereoScroll> {
  final ScrollController _controller = ScrollController();
  ValueNotifier<double>? _shared;
  String? _key;
  bool _leader = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = StereoScrollScope.maybeOf(context);
    _detach();
    if (scope == null) return;
    _leader = scope.leader;
    _key = '${scope.id}/${widget.slot}';
    _shared = StereoScroll.offsets.putIfAbsent(_key!, () => ValueNotifier<double>(0));
    if (_leader) {
      // A window opened again starts at the top: the offset of its last
      // life must not pull the follower away.
      _shared!.value = _controller.hasClients ? _controller.offset : 0;
      _controller.addListener(_lead);
    } else {
      _shared!.addListener(_follow);
      WidgetsBinding.instance.addPostFrameCallback((_) => _follow());
    }
  }

  void _lead() {
    if (_controller.hasClients) _shared?.value = _controller.offset;
  }

  void _follow() {
    final s = _shared;
    if (!mounted || s == null || !_controller.hasClients) return;
    final p = _controller.position;
    final target = s.value.clamp(p.minScrollExtent, p.maxScrollExtent);
    if ((p.pixels - target).abs() > 0.01) _controller.jumpTo(target);
  }

  void _detach() {
    _controller.removeListener(_lead);
    _shared?.removeListener(_follow);
    _shared = null;
  }

  @override
  void dispose() {
    // The leader's list is gone (its window closed): its offset goes too.
    if (_leader && _key != null && identical(StereoScroll.offsets[_key], _shared)) StereoScroll.offsets.remove(_key);
    _detach();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _controller);
}
