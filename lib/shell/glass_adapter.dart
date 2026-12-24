import 'package:flutter/widgets.dart';
import 'package:orion_glass/orion_glass.dart';

import '../app/di.dart';
import '../browser/browser_ornament.dart';
import '../browser/browser_page.dart';
import '../core/apps.dart';
import '../core/input.dart';
import '../core/window_manager.dart';
import '../windows/web_window_options.dart';
import 'app_specs.dart';
import 'home_grid.dart';
import 'presentation.dart';
import 'shell_windows.dart';

/// Wires the glass design system into the shell: every window gets the
/// GlassWindow chrome, the home view is the glass HomeView, the floating
/// GlassKeyboard types into web fields and shell fields through the contract.
class GlassAdapter {
  GlassAdapter(this.rt) : keyboard = GlassKeyboardController();

  final OrionRuntime rt;
  final GlassKeyboardController keyboard;

  void install() {
    rt.windows.chromeBuilder = chrome;
    rt.hub.keyboardHost = _KeyboardHost(keyboard, rt.hub);
    rt.windows.events.listen(liftBigScreenDim);
  }

  /// The room dimmed from the big screen's ornament comes back when that
  /// window closes (a dim set in Environments stays).
  static bool _dimmedByBigScreen = false;

  static void liftBigScreenDim(WindowEvent e) {
    if (e is WindowClosed && e.id == kYouTubeWideId && _dimmedByBigScreen) {
      _dimmedByBigScreen = false;
      EnvironmentsPanel.roomDim.value = 0;
    }
  }

  Widget chrome(BuildContext context, WindowState state, Widget content) => chromeFor(rt.windows, context, state, content);

  /// The chrome for any window manager (the shell's and the tests').
  static Widget chromeFor(WindowManager wm, BuildContext context, WindowState state, Widget content) {
    // The Home View floats its icons in the room with no pane and no bar,
    // as on visionOS.
    final home = state.id == 'home';
    // Web pages and native apps carry their own title bars; the navigation
    // title row is for the shell's own widget windows.
    // Split-view windows (Settings) draw their title over the content pane.
    final title = state.spec.kind == WindowKind.widget && state.id != 'settings' ? state.spec.title : null;
    final bigScreen = WebWindowOptions.of(state.spec)?.bigScreen ?? false;
    return GlassWindow(
      size: state.spec.nominalSize,
      title: home ? null : title,
      style: home ? GlassWindowStyle.plain : GlassWindowStyle.glass,
      showBar: !home,
      focused: state.focused,
      hoverKeyPrefix: state.id,
      onClose: home ? null : () => wm.close(state.id),
      onFocus: () => wm.focus(state.id),
      resizable: !home,
      // The bar's dots and the grab handles 1.35 times the e9b9e51 size on
      // every window: a system window is that much larger in metres already.
      barScale: ShellScale.barScaleFor(state.spec.kind == WindowKind.widget),
      regionBuilder: (region, child) => WindowRegion(kind: _kindFor(region), tag: region == GlassWindowRegion.pin ? 'pin' : null, child: child),
      // The pin beside the close dot: one tap moves the window to the next
      // anchor mode (World, Follow, Screen). The kit's tap is its only
      // owner; the pin's region is a plain control to the interaction.
      anchorMode: glassModeOf(state.anchorMode),
      onAnchorModeTap: home ? null : () => cycleAnchorMode(wm, state.id),
      ornaments: state.id == kBrowserId
          ? [browserOrnament(wm, state.id)]
          : bigScreen
              ? [bigScreenOrnament(wm, state.id)]
              : const <GlassOrnament>[],
      child: content,
    );
  }

  /// The big screen's toolbar ornament under the window, as visionOS video
  /// windows carry theirs: back (out of a video to the results), YouTube's
  /// home, and the room dimmed for watching (Juno's "dim surroundings").
  /// The player's own controls stay in the page.
  static GlassOrnament bigScreenOrnament(WindowManager wm, String id) => GlassOrnament(
        child: ValueListenableBuilder<double>(
          valueListenable: EnvironmentsPanel.roomDim,
          builder: (context, dim, _) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              GlassIconButton(
                key: const ValueKey('bigscreen-back'),
                icon: GlassIcons.chevronLeft,
                style: GlassButtonStyle.plain,
                hoverKey: '$id/back',
                onPressed: () => wm.inject(id, const InputAction.key(InputKey.back)),
              ),
              const SizedBox(width: 16),
              GlassIconButton(
                key: const ValueKey('bigscreen-home'),
                icon: GlassIcons.home,
                style: GlassButtonStyle.plain,
                hoverKey: '$id/home',
                onPressed: () => wm.navigate(id, youtubeUrl()),
              ),
              const SizedBox(width: 16),
              GlassIconButton(
                key: const ValueKey('bigscreen-dim'),
                icon: GlassIcons.moon,
                style: GlassButtonStyle.plain,
                hoverKey: '$id/dim',
                active: dim > 0,
                onPressed: () {
                  _dimmedByBigScreen = dim <= 0;
                  EnvironmentsPanel.roomDim.value = dim > 0 ? 0 : 0.6;
                },
              ),
            ],
          ),
        ),
      );

  static GlassAnchorMode glassModeOf(AnchorMode m) => switch (m) {
        AnchorMode.world => GlassAnchorMode.world,
        AnchorMode.follow => GlassAnchorMode.follow,
        AnchorMode.screen => GlassAnchorMode.screen,
      };

  /// World, Follow, Screen, World: the pin's one action.
  static void cycleAnchorMode(WindowManager wm, String id) {
    final next = switch (wm.anchorModeOf(id)) {
      AnchorMode.world => AnchorMode.follow,
      AnchorMode.follow => AnchorMode.screen,
      AnchorMode.screen => AnchorMode.world,
    };
    wm.setAnchorMode(id, next);
  }

  static WindowRegionKind _kindFor(GlassWindowRegion r) => switch (r) {
        GlassWindowRegion.content => WindowRegionKind.content,
        GlassWindowRegion.bar => WindowRegionKind.bar,
        GlassWindowRegion.close => WindowRegionKind.close,
        GlassWindowRegion.grab => WindowRegionKind.grab,
        GlassWindowRegion.resize => WindowRegionKind.resize,
        GlassWindowRegion.pin => WindowRegionKind.control,
      };

  /// The home view content: round glass icons that open windows.
  Widget home(BuildContext context) => Center(
        child: HomeView(
          apps: OrionApp.values.where((app) => app != OrionApp.orion).toList(growable: false),
          parallax: Offset((rt.hub.head.value.yaw / 0.6).clamp(-1.0, 1.0), (-rt.hub.head.value.pitch / 0.6).clamp(-1.0, 1.0)),
          onOpen: (app) {
            final wm = rt.windows;
            switch (app) {
              case OrionApp.instagram:
                HomeGrid.openApp(context, AppCatalog.instagram);
              case OrionApp.youtube:
                HomeGrid.openApp(context, AppCatalog.youtube);
              case OrionApp.x:
                HomeGrid.openApp(context, AppCatalog.x);
              case OrionApp.docs:
                HomeGrid.openApp(context, AppCatalog.docs);
              case OrionApp.notes:
                HomeGrid.openApp(context, AppCatalog.notes);
              case OrionApp.browser:
                HomeGrid.openApp(context, AppCatalog.browser);
              case OrionApp.music:
                HomeGrid.openApp(context, AppCatalog.music);
              case OrionApp.orion:
                return;
              case OrionApp.settings:
                wm.open(ShellWindows.settings(rt));
              case OrionApp.photos:
                wm.open(ShellWindows.photos(rt));
              case OrionApp.files:
                wm.open(ShellWindows.files(rt));
              case OrionApp.keyboard:
                wm.open(ShellWindows.keyboard());
              case OrionApp.environments:
                wm.open(ShellWindows.environments(rt.settings));
            }
          },
        ),
      );
}

class _KeyboardHost implements KeyboardHost {
  _KeyboardHost(this.controller, this.hub);
  final GlassKeyboardController controller;
  final InputHub hub;

  @override
  void showKeyboard(TextTarget t) => controller.show(
        CallbackKeyTarget(
          id: t.windowId,
          secure: t.secure,
          language: t.language,
          onKeyEvent: (e) {
            final input = hub.keyboard;
            // The key's class only, never the character: a key or a password
            // typed here must not reach the log.
            if (e.isText) {
              input.typeText(e.text!);
              return;
            }
            switch (e.control!) {
              case GlassControlKey.backspace:
                input.key(InputKey.backspace);
              case GlassControlKey.enter:
                input.key(InputKey.enter);
              case GlassControlKey.space:
                input.typeText(' ');
              case GlassControlKey.tab:
                input.key(InputKey.tab);
              case GlassControlKey.left:
                input.key(InputKey.left);
              case GlassControlKey.right:
                input.key(InputKey.right);
              case GlassControlKey.dismiss:
                input.dismiss();
            }
          },
        ),
      );

  @override
  void hideKeyboard() => controller.hide();
}
