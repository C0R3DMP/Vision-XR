import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// A window drawn once into an image and that image placed in both eyes.
///
/// Each eye draws every window under its own perspective transform, and
/// the transform changes with every head pose. Impeller rasterises text at
/// the scale the transform gives it (rounded to 1/200), so a window whose
/// size on screen changes a little every frame has its glyphs rasterised
/// anew every frame, in both eyes, and its paths tessellated anew. Here the
/// left eye renders the window flat, at a pixel ratio matched to its size on
/// screen (in quarter octaves), only when its content changes; both eyes
/// then draw that image under their transform, a single textured quad.
///
/// The window's widgets stay in the tree (layout, hit testing, the
/// screenshot boundary); in the producing eye they are painted under an
/// empty clip so their own repaint boundaries keep working and their
/// changes are seen (a walk of the hidden layers after each frame).
class WindowSnapshot extends SingleChildRenderObjectWidget {
  const WindowSnapshot({super.key, required this.id, required this.producer, required this.pixelRatio, this.enabled = true, super.child});

  /// The window id: the two eyes share the image by it.
  final String id;

  /// The eye that renders the image (the left one); the other draws it.
  final bool producer;

  /// Image px per logical px.
  final double pixelRatio;
  final bool enabled;

  /// The pixel ratio for a window [onScreenScale] eye px per logical px on a
  /// screen of [dpr]: quarter octave steps, so walking toward a window
  /// re-renders it a few times, not every frame.
  static double ratioFor(double dpr, double onScreenScale, {double maxSidePx = 4096, double sideLogical = 1000}) {
    final s = (dpr * onScreenScale).clamp(0.5, dpr * 1.5);
    final q = math.pow(2, (math.log(s) / math.ln2 * 4).round() / 4).toDouble();
    return math.min(q, maxSidePx / math.max(1, sideLogical));
  }

  /// Images made since the start (for the stats).
  static int snapshots = 0;

  @override
  RenderWindowSnapshot createRenderObject(BuildContext context) =>
      RenderWindowSnapshot(id: id, producer: producer, pixelRatio: pixelRatio, enabled: enabled);

  @override
  void updateRenderObject(BuildContext context, RenderWindowSnapshot renderObject) {
    renderObject
      ..id = id
      ..producer = producer
      ..pixelRatio = pixelRatio
      ..enabled = enabled;
  }
}

class _Shared extends ChangeNotifier {
  ui.Image? image;
  Size size = Size.zero;
  int users = 0;

  void set(ui.Image img, Size s) {
    final old = image;
    image = img;
    size = s;
    notifyListeners();
    // A picture already recorded keeps its own reference.
    old?.dispose();
  }
}

class RenderWindowSnapshot extends RenderProxyBox {
  RenderWindowSnapshot({required this._id, required this._producer, required this._pixelRatio, required this._enabled});

  static final Map<String, _Shared> _shared = {};

  String _id;
  set id(String v) {
    if (v == _id) return;
    _release();
    _id = v;
    _acquire();
    _markSelf();
  }

  bool _producer;
  set producer(bool v) {
    if (v == _producer) return;
    _producer = v;
    _childDirty = true;
    markNeedsPaint();
  }

  double _pixelRatio;
  set pixelRatio(double v) {
    if (v == _pixelRatio) return;
    _pixelRatio = v;
    if (_producer && _enabled) _schedule();
  }

  bool _enabled;
  set enabled(bool v) {
    if (v == _enabled) return;
    _enabled = v;
    _childDirty = true;
    markNeedsPaint();
  }

  _Shared? _s;
  final LayerHandle<ClipRectLayer> _hide = LayerHandle<ClipRectLayer>();
  // A handle keeps the hidden layer alive while the clip layer re-parents it.
  final LayerHandle<OffsetLayer> _contentHandle = LayerHandle<OffsetLayer>();
  OffsetLayer? get _content => _contentHandle.layer;
  bool _childDirty = true;
  bool _selfMark = false;
  bool _scheduled = false;
  bool _rebaseline = false;
  int _sig = 0;
  double _madeRatio = 0;
  Size _madeSize = Size.zero;

  @override
  bool get isRepaintBoundary => true;

  void _acquire() {
    final s = _s = _shared.putIfAbsent(_id, _Shared.new);
    s.users++;
    s.addListener(_onShared);
  }

  void _release() {
    final s = _s;
    if (s == null) return;
    s.removeListener(_onShared);
    if (--s.users <= 0) {
      _shared.remove(_id);
      s.image?.dispose();
      s.image = null;
    }
    _s = null;
  }

  void _onShared() {
    if (!_producer) _markSelf();
  }

  /// A repaint for a new image only: the content has not changed.
  void _markSelf() {
    _selfMark = true;
    markNeedsPaint();
    _selfMark = false;
  }

  @override
  void markNeedsPaint() {
    // A child's change reaches us here (we are its repaint boundary).
    if (!_selfMark) _childDirty = true;
    super.markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _acquire();
  }

  @override
  void detach() {
    _release();
    super.detach();
  }

  @override
  void dispose() {
    _hide.layer = null;
    _contentHandle.layer = null;
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final s = _s;
    if (!_enabled || s == null || size.isEmpty) {
      _hide.layer = null;
      super.paint(context, offset);
      return;
    }
    if (_producer) {
      final repaintedContent = _childDirty;
      _childDirty = false;
      // The window's widgets, painted where nothing of them shows.
      _hide.layer = context.pushClipRect(true, offset, Rect.zero, (ctx, o) {
        ctx.pushLayer(_contentHandle.layer ??= OffsetLayer(), super.paint, o);
      }, oldLayer: _hide.layer);
      if (repaintedContent) {
        _sig = -1;
      } else {
        // Repainted for a new image only: the hidden pictures are new
        // objects with the same content.
        _rebaseline = true;
      }
      _schedule();
    }
    final img = s.image;
    if (img == null) {
      // Not rendered yet (or the producing eye does not draw it): the
      // widgets as they are.
      if (!_producer) super.paint(context, offset);
      return;
    }
    final dst = offset & size;
    context.canvas.drawImageRect(
      img,
      Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
      dst,
      Paint()..filterQuality = FilterQuality.low,
    );
  }

  /// A look at the hidden layers after the next frame, and after every frame
  /// from then on while this eye produces (a nested repaint boundary
  /// repaints without calling [paint] here). It does not ask for frames.
  void _schedule({bool force = true}) {
    if (_scheduled) return;
    _scheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      _check();
      if (attached && _producer && _enabled) _schedule(force: false);
    });
    if (force) SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// After the frame: render the image when the hidden layers changed (a
  /// descendant repaint boundary repainted, a scroll moved a layer), the
  /// size or the pixel ratio changed, or there is none yet.
  void _check() {
    final s = _s;
    final content = _content;
    if (!attached || !_producer || !_enabled || s == null || content == null || !content.attached) return;
    final sig = _signature(content);
    final ratio = _pixelRatio;
    if (_rebaseline) {
      _rebaseline = false;
      if (_sig != -1) _sig = sig;
    }
    if (s.image != null && sig == _sig && ratio == _madeRatio && size == _madeSize) return;
    _sig = sig;
    _madeRatio = ratio;
    _madeSize = size;
    try {
      final img = content.toImageSync(Offset.zero & size, pixelRatio: ratio);
      WindowSnapshot.snapshots++;
      s.set(img, size);
      _markSelf();
    } catch (_) {
      // Leave the widgets drawn as they are.
      _enabled = false;
      _childDirty = true;
      markNeedsPaint();
    }
  }

  /// Identity of the hidden layer tree: each layer, its picture, offset,
  /// transform, clip and alpha, in order.
  static int _signature(Layer root) {
    var h = 17;
    void walk(Layer l) {
      h = Object.hash(h, identityHashCode(l));
      if (l is PictureLayer) h = Object.hash(h, identityHashCode(l.picture));
      if (l is OffsetLayer) h = Object.hash(h, l.offset);
      if (l is TransformLayer) h = Object.hash(h, l.transform == null ? 0 : Object.hashAll(l.transform!.storage));
      if (l is ClipRectLayer) h = Object.hash(h, l.clipRect);
      if (l is ClipRRectLayer) h = Object.hash(h, l.clipRRect);
      if (l is ClipPathLayer) h = Object.hash(h, identityHashCode(l.clipPath));
      if (l is OpacityLayer) h = Object.hash(h, l.alpha);
      if (l is TextureLayer) h = Object.hash(h, l.textureId, l.rect);
      if (l is ContainerLayer) {
        for (var c = l.firstChild; c != null; c = c.nextSibling) {
          walk(c);
        }
      }
    }

    walk(root);
    return h;
  }
}
