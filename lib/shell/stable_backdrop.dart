import 'package:flutter/widgets.dart';

/// One [BackdropKey] per named backdrop group, kept for the app's life.
///
/// `BackdropGroup()` makes a new key every time it is built, and the shell
/// builds its eyes on every head pose: every grouped glass surface then saw
/// a new key each frame and repainted (RenderBackdropFilter.backdropKey),
/// in both eyes, whether or not anything on it changed. A stable key per
/// group keeps a still window still.
class StableBackdrop {
  StableBackdrop._();

  static final Map<String, BackdropKey> _keys = {};

  static BackdropKey key(String name) => _keys.putIfAbsent(name, BackdropKey.new);

  /// A [BackdropGroup] with the key named [name].
  static Widget group(String name, {required Widget child}) => BackdropGroup(backdropKey: key(name), child: child);
}
