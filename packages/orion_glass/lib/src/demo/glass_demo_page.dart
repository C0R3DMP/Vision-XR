import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../brand/glass_icons.dart';
import '../home/control_bar.dart';
import '../home/home_view.dart';
import '../input/hover_target.dart';
import '../keyboard/glass_keyboard.dart';
import '../keyboard/keyboard_controller.dart';
import '../material/glass_surface.dart';
import '../theme/glass_theme.dart';
import '../widgets/glass_button.dart';
import '../widgets/glass_control_center.dart';
import '../widgets/glass_list.dart';
import '../widgets/glass_sheet.dart';
import '../widgets/glass_tab_bar.dart';
import '../widgets/glass_text_field.dart';
import '../widgets/glass_window.dart';

/// A procedural room, standing in for the passthrough in demos and tests:
/// a pale wall, a window on the left, a shelf, a floor and a plant (no
/// furniture behind the middle of the view, where the Home View floats), in the
/// muted tones of Apple's own reference rooms, so the blur and the material
/// have something to work on.
class DemoRoom extends StatelessWidget {
  const DemoRoom({super.key, this.brightness = 0});

  /// 0 evening room, 1 daylight room.
  final double brightness;

  @override
  Widget build(BuildContext context) => CustomPaint(painter: _RoomPainter(brightness), size: Size.infinite);
}

class _RoomPainter extends CustomPainter {
  _RoomPainter(this.b);
  final double b;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    // Wall gradient: warm grey, darker toward the floor.
    canvas.drawRect(
      rect,
      Paint()
        ..shader = ui.Gradient.linear(rect.topCenter, rect.bottomCenter, <Color>[
          Color.lerp(const Color(0xFF6E6862), const Color(0xFFD9D4CC), b)!,
          Color.lerp(const Color(0xFF3E3A36), const Color(0xFFB9B2A8), b)!,
        ]),
    );
    // A tall window of daylight on the left.
    final win = Rect.fromLTWH(size.width * 0.05, size.height * 0.08, size.width * 0.16, size.height * 0.56);
    canvas.drawRRect(
      RRect.fromRectAndRadius(win, const Radius.circular(4)),
      Paint()
        ..shader = ui.Gradient.linear(win.topLeft, win.bottomRight, <Color>[
          Color.lerp(const Color(0xFFB7C4CF), const Color(0xFFFFFFFF), b)!,
          Color.lerp(const Color(0xFF7D8C99), const Color(0xFFE6EEF5), b)!,
        ]),
    );
    final mullion = Paint()
      ..color = Color.lerp(const Color(0xFF5A5450), const Color(0xFFCFC9C1), b)!
      ..strokeWidth = 5;
    canvas.drawLine(Offset(win.center.dx, win.top), Offset(win.center.dx, win.bottom), mullion);
    canvas.drawLine(Offset(win.left, win.center.dy), Offset(win.right, win.center.dy), mullion);
    // A shelf unit on the right.
    final shelf = Rect.fromLTWH(size.width * 0.78, size.height * 0.1, size.width * 0.16, size.height * 0.5);
    canvas.drawRect(shelf, Paint()..color = Color.lerp(const Color(0xFF4A3F36), const Color(0xFFB08C6E), b)!);
    for (var i = 1; i < 4; i++) {
      final y = shelf.top + shelf.height * i / 4;
      canvas.drawRect(Rect.fromLTWH(shelf.left + 6, y, shelf.width - 12, 4), Paint()..color = Color.lerp(const Color(0xFF2E2622), const Color(0xFF8E6E52), b)!);
    }
    // Floor.
    final floorY = size.height * 0.7;
    canvas.drawRect(
      Rect.fromLTRB(0, floorY, size.width, size.height),
      Paint()
        ..shader = ui.Gradient.linear(Offset(0, floorY), Offset(0, size.height), <Color>[
          Color.lerp(const Color(0xFF4A3F36), const Color(0xFFC9B597), b)!,
          Color.lerp(const Color(0xFF2B2420), const Color(0xFFA08A6A), b)!,
        ]),
    );
    // A plant.
    final plant = Offset(size.width * 0.74, floorY - size.height * 0.04);
    for (var i = 0; i < 7; i++) {
      final a = -math.pi / 2 + (i - 3) * 0.32;
      final tip = plant + Offset(math.cos(a), math.sin(a)) * (size.height * 0.15);
      canvas.drawLine(plant, tip, Paint()
        ..color = Color.lerp(const Color(0xFF3B5A3E), const Color(0xFF5E9A62), b)!
        ..strokeWidth = 9
        ..strokeCap = StrokeCap.round);
    }
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromCenter(center: plant + Offset(0, size.height * 0.05), width: 46, height: 52), const Radius.circular(8)),
      Paint()..color = Color.lerp(const Color(0xFF7A6250), const Color(0xFFD1A67E), b)!,
    );
  }

  @override
  bool shouldRepaint(_RoomPainter old) => old.b != b;
}

/// A flat backdrop for the element close-ups: the HIG button cards' own
/// colour (#A39B8F), so colours can be compared pixel for pixel.
class DemoFlat extends StatelessWidget {
  const DemoFlat({super.key, this.color = const Color(0xFFA39B8F)});
  final Color color;

  @override
  Widget build(BuildContext context) => ColoredBox(color: color);
}

/// Which demo scene to show.
enum DemoScene { room, home, elements, controlCenter, settings }

/// The demo page: the control bar, the Home View, a window with its
/// ornaments and bar, a text field with the floating keyboard and a sheet,
/// all over the demo room. [DemoScene.elements] lays the tab bar, the
/// toolbar and the button states out on a flat backdrop for the
/// side-by-side pictures.
///
/// Every control reacts to the mouse (and to a [GazeController] if one is
/// provided). Set [brightness] to see the daylight room.
class GlassDemoPage extends StatefulWidget {
  const GlassDemoPage({
    super.key,
    this.brightness = 0,
    this.showWindow = true,
    this.showKeyboard = false,
    this.showSheet = false,
    this.secondWindow = false,
    this.keyboardLanguage = 'en',
    this.clock,
    this.gaze,
    this.scene = DemoScene.room,
    this.typed = '',
  });

  final double brightness;
  final bool showWindow;
  final bool showKeyboard;
  final bool showSheet;

  /// An unfocused second window behind the first, to check overlap.
  final bool secondWindow;
  final String keyboardLanguage;
  final DateTime? clock;
  final GazeController? gaze;
  final DemoScene scene;

  /// Text shown in the keyboard's preview strip for screenshots.
  final String typed;

  @override
  State<GlassDemoPage> createState() => _GlassDemoPageState();
}

class _GlassDemoPageState extends State<GlassDemoPage> {
  late bool _window = widget.showWindow;
  late bool _sheet = widget.showSheet;
  bool _windowOpen = true;
  late double _brightness = widget.brightness;
  Offset _windowPos = Offset.zero;
  Size _windowSize = const Size(640, 400);
  OrionState _state = OrionState.idle;
  int _tab = 0;
  final GlassKeyboardController _keyboard = GlassKeyboardController();
  final TextEditingController _text = TextEditingController();
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    if (widget.showKeyboard) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _keyboard.language = widget.keyboardLanguage;
        _keyboard.visual.typed = widget.typed;
        _focus.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _keyboard.dispose();
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = GlassThemeData.adaptive(_brightness);
    Widget page = GlassApp(
      theme: theme,
      child: GlassKeyboardScope(
        controller: _keyboard,
        child: GlassBackdropScope(
          liveBlur: true,
          child: BackdropGroup(
            child: LayoutBuilder(
              builder: (context, constraints) => switch (widget.scene) {
                DemoScene.elements => _elements(context, theme, constraints.biggest),
                DemoScene.home => _home(context, theme, constraints.biggest),
                DemoScene.controlCenter => _controlCenter(context, theme, constraints.biggest),
                DemoScene.room => _room(context, theme, constraints.biggest),
                DemoScene.settings => _settings(context, theme, constraints.biggest),
              },
            ),
          ),
        ),
      ),
    );
    if (widget.gaze != null) {
      page = GazeScope(controller: widget.gaze!, child: page);
    }
    return page;
  }

  /// The Home View alone, as the shell shows it at start.
  Widget _home(BuildContext context, GlassThemeData theme, Size size) => Stack(
        children: <Widget>[
          Positioned.fill(child: DemoRoom(brightness: _brightness)),
          Positioned.fill(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(60, 90, 60, 40),
              child: HomeView(
                selectedTab: _tab,
                onTab: (i) => setState(() => _tab = i),
                tabBarExpanded: false,
                onOpen: (_) {},
              ),
            ),
          ),
          _controlBar(),
        ],
      );

  int _section = 0;

  /// A Settings-style window at the reference's size (1017 x 755 pt): the
  /// sidebar with its search field and coloured rows, the title and the
  /// grouped cards, laid out as hig_focus_settings_poster.png measures.
  Widget _settings(BuildContext context, GlassThemeData theme, Size size) {
    const win = Size(1017, 755);
    const sections = <(String, GlassIcons, Color)>[
      ('General', GlassIcons.gear, Color(0xFF8E8E93)),
      ('Apps', GlassIcons.apps, Color(0xFF1E88FF)),
      ('People', GlassIcons.people, Color(0xFF34C759)),
      ('Environments', GlassIcons.environments, Color(0xFF6E5CE6)),
      ('Notifications', GlassIcons.bell, Color(0xFFFF453A)),
      ('Sounds', GlassIcons.speaker, Color(0xFFFF375F)),
      ('Focus', GlassIcons.moon, Color(0xFF5E5CE6)),
      ('Screen Time', GlassIcons.hourglass, Color(0xFF5E5CE6)),
      ('Calls', GlassIcons.video, Color(0xFF30D158)),
      ('Profile', GlassIcons.person, Color(0xFF5E5CE6)),
    ];
    Widget side(int i) => GlassSidebarRow(
          label: sections[i].$1,
          icon: sections[i].$2,
          iconColor: sections[i].$3,
          selected: _section == i,
          onTap: () => setState(() => _section = i),
          hoverKey: 'settings/$i',
        );
    return Stack(
      children: <Widget>[
        Positioned.fill(child: DemoRoom(brightness: _brightness)),
        Positioned(
          left: (size.width - win.width) / 2,
          top: 40,
          child: GlassWindow(
            size: win,
            hoverKeyPrefix: 'settings',
            resizable: false,
            onClose: () {},
            child: GlassSplitView(
              sidebar: GlassSidebar(
                children: <Widget>[
                  for (var i = 0; i < 4; i++) side(i),
                  GlassSidebar.gap,
                  for (var i = 4; i < 8; i++) side(i),
                  GlassSidebar.gap,
                  for (var i = 8; i < 10; i++) side(i),
                ],
              ),
              content: GlassListPane(
                title: sections[_section].$1,
                children: const <Widget>[
                  GlassListCard(rows: <Widget>[GlassListRow(label: 'About'), GlassListRow(label: 'Software Update')]),
                  GlassListCard(rows: <Widget>[GlassListRow(label: 'Sharing'), GlassListRow(label: 'Handover')]),
                  GlassListCard(rows: <Widget>[GlassListRow(label: 'Device Storage'), GlassListRow(label: 'Background App Refresh')]),
                  GlassListCard(rows: <Widget>[GlassListRow(label: 'Date & Time'), GlassListRow(label: 'Keyboard'), GlassListRow(label: 'Fonts')]),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// The Control Center panel over the room, the close dot beneath it.
  Widget _controlCenter(BuildContext context, GlassThemeData theme, Size size) {
    final p = theme.palette;
    return Stack(
      children: <Widget>[
        Positioned.fill(child: DemoRoom(brightness: _brightness)),
        Positioned.fill(
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                GlassControlCenter(
                  hoverKeyPrefix: 'cc',
                  toggles: <GlassToggle>[
                    GlassToggle(icon: GlassIcons.wifi, on: true, onChanged: (_) {}),
                    GlassToggle(icon: GlassIcons.mic, on: true, onChanged: (_) {}),
                    GlassToggle(icon: GlassIcons.eye, on: true, onChanged: (_) {}),
                    GlassToggle(icon: GlassIcons.send, onChanged: (_) {}),
                  ],
                  rows: <GlassControlRow>[
                    GlassControlRow(icon: GlassIcons.keyboard, label: 'Virtual Display', onTap: () {}),
                    GlassControlRow(icon: GlassIcons.grid, label: 'Mirror My View', onTap: () {}),
                    GlassControlRow(icon: GlassIcons.people, label: 'Guest User', onTap: () {}),
                    GlassControlRow(icon: GlassIcons.share, label: 'Window Sharing', onTap: () {}),
                    GlassControlRow(icon: GlassIcons.eyeOff, label: 'Focus', onTap: () {}),
                  ],
                  selectedRow: 1,
                  footer: GlassIcon(GlassIcons.keyboard, size: 22, color: p.onSelected),
                ),
                const SizedBox(height: 24),
                GlassIconButton(icon: GlassIcons.close, iconSize: 18, onPressed: () {}),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _controlBar() => Positioned(
        top: 14,
        left: 0,
        right: 0,
        child: Center(
          child: ControlBar(
            batteryLevel: 82,
            orionState: _state,
            now: widget.clock,
            expanded: true,
            onOrionTap: () => setState(() {
              _state = OrionState.values[(_state.index + 1) % OrionState.values.length];
            }),
          ),
        ),
      );

  Widget _room(BuildContext context, GlassThemeData theme, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final kbShown = widget.showKeyboard || _keyboard.visible;
    final winRect = Rect.fromCenter(
      center: center + _windowPos + Offset(0, kbShown ? -300 : -30),
      width: _windowSize.width,
      height: _windowSize.height,
    );
    final kbWidth = math.min(760.0, size.width - 40);
    return Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        Positioned.fill(child: DemoRoom(brightness: _brightness)),
        if (!_window)
          Positioned.fill(
            child: Center(
              child: HomeView(
                tabBarExpanded: false,
                onOpen: (app) => setState(() {
                  _window = true;
                  _windowOpen = true;
                }),
              ),
            ),
          ),
        _controlBar(),
        // Demo-only toggles, out of the way at the bottom right.
        Positioned(
          bottom: 16,
          right: 16,
          child: Row(
            children: <Widget>[
              GlassButton(
                label: _brightness < 0.5 ? 'Daylight' : 'Evening',
                onPressed: () => setState(() => _brightness = _brightness < 0.5 ? 1 : 0),
              ),
              const SizedBox(width: 12),
              GlassIconButton(icon: GlassIcons.apps, onPressed: () => setState(() => _window = !_window)),
            ],
          ),
        ),
        if (widget.secondWindow)
          Positioned(
            left: winRect.right - 160,
            top: winRect.top - 80,
            child: GlassWindow(
              size: const Size(460, 320),
              title: 'Instagram',
              focused: false,
              hoverKeyPrefix: 'second',
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                child: Text(
                  'A window behind another keeps its glass; visionOS does not dim it.',
                  style: theme.typography.body.copyWith(color: theme.palette.textSecondary),
                ),
              ),
            ),
          ),
        if (_window)
          Positioned(
            left: winRect.left,
            top: winRect.top,
            child: GlassWindow(
              size: _windowSize,
              title: 'Notes',
              hoverKeyPrefix: 'notes',
              open: _windowOpen,
              dimmed: _sheet ? 1 : 0,
              onClose: () => setState(() => _windowOpen = false),
              onClosed: () => setState(() => _window = false),
              onFocus: () {},
              gestures: GlassWindowGestures(
                onMove: (d) => setState(() => _windowPos += d),
                onResize: (d) => setState(() {
                  _windowSize = Size(
                    (_windowSize.width + d.dx).clamp(360, size.width - 40),
                    (_windowSize.height + d.dy).clamp(240, size.height - 200),
                  );
                }),
              ),
              ornaments: <GlassOrnament>[
                GlassOrnament(
                  edge: OrnamentEdge.bottom,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      GlassIconButton(icon: GlassIcons.chevronLeft, style: GlassButtonStyle.plain, onPressed: () {}),
                      const SizedBox(width: 16),
                      GlassIconButton(icon: GlassIcons.chevronRight, style: GlassButtonStyle.plain, onPressed: () {}),
                      const SizedBox(width: 16),
                      Container(width: 1, height: 28, color: theme.palette.text.withValues(alpha: 0.25)),
                      const SizedBox(width: 16),
                      GlassIconButton(icon: GlassIcons.compose, style: GlassButtonStyle.plain, onPressed: () {}),
                      const SizedBox(width: 16),
                      GlassIconButton(icon: GlassIcons.share, style: GlassButtonStyle.plain, onPressed: () {}),
                      const SizedBox(width: 16),
                      GlassIconButton(icon: GlassIcons.keyboard, style: GlassButtonStyle.plain, onPressed: () => _focus.requestFocus()),
                    ],
                  ),
                ),
                GlassOrnament(
                  edge: OrnamentEdge.leading,
                  glass: false,
                  padding: EdgeInsets.zero,
                  child: GlassTabBar(
                    tabs: const <GlassTab>[
                      GlassTab(icon: GlassIcons.home, label: 'Home'),
                      GlassTab(icon: GlassIcons.search, label: 'Search'),
                      GlassTab(icon: GlassIcons.star, label: 'Favourites'),
                    ],
                    selected: _tab,
                    expanded: false,
                    onSelected: (i) => setState(() => _tab = i),
                    hoverKeyPrefix: 'notes/tabs',
                  ),
                ),
              ],
              child: Padding(
                padding: const EdgeInsets.fromLTRB(28, 0, 28, 36),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text('Seek the Undiscovered', style: theme.typography.title3),
                    const SizedBox(height: 6),
                    Text(
                      'Glass windows float in the room. Look at a control to light it up, pinch to press, grab the bar beneath to move.',
                      style: theme.typography.body.copyWith(color: theme.palette.textSecondary),
                    ),
                    const SizedBox(height: 18),
                    GlassTextField(
                      controller: _text,
                      focusNode: _focus,
                      placeholder: 'Search',
                      leadingIcon: GlassIcons.mic,
                      language: widget.keyboardLanguage,
                    ),
                    const Spacer(),
                    Row(
                      children: <Widget>[
                        GlassButton(label: 'Open sheet', icon: GlassIcons.plus, onPressed: () => setState(() => _sheet = true)),
                        const SizedBox(width: 16),
                        GlassButton(label: 'Save', style: GlassButtonStyle.prominent, onPressed: () {}),
                        const SizedBox(width: 16),
                        const GlassButton(label: 'Plain', style: GlassButtonStyle.plain, onPressed: null),
                        const Spacer(),
                        const GlassIconButton(icon: GlassIcons.mic, onPressed: null),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        // Keyboard below the window.
        Positioned(
          left: (size.width - kbWidth) / 2,
          top: winRect.bottom + GlassWindow.barExtent + GlassOrnament.bottomOverlap + 24,
          child: GlassKeyboard(
            width: kbWidth,
            alwaysVisible: widget.showKeyboard && !_keyboard.visible,
            initialLanguage: widget.keyboardLanguage,
          ),
        ),
        if (_sheet)
          Positioned(
            left: winRect.center.dx - 150,
            top: winRect.center.dy - 300 / 0.705 / 2 + 10,
            child: GlassSheet(
              // The reference sheet is taller than wide (349 x 495 on an
              // 887 wide window); the demo window is small, so the sheet
              // keeps that proportion at a readable width.
              width: 300,
              minHeight: 300 / 0.705,
              title: 'Orion',
              onDismiss: () => setState(() => _sheet = false),
              actions: <Widget>[
                GlassButton(label: 'Continue', style: GlassButtonStyle.prominent, onPressed: () => setState(() => _sheet = false)),
              ],
              child: Column(
                children: <Widget>[
                  const SizedBox(height: 24),
                  const OrionMark(size: 72),
                  const SizedBox(height: 24),
                  Text(
                    'Orion is ready. Say "Hey Orion" or pinch and hold to talk.',
                    textAlign: TextAlign.center,
                    style: theme.typography.body.copyWith(color: theme.palette.textSecondary),
                  ),
                  const SizedBox(height: 40),
                ],
              ),
            ),
          ),
        if (widget.gaze != null) const Positioned.fill(child: GazeCursor()),
      ],
    );
  }

  /// Element close-ups on a flat backdrop: the tab bar collapsed and
  /// expanded, the toolbar ornament, and the four button states.
  Widget _elements(BuildContext context, GlassThemeData theme, Size size) {
    final p = theme.palette;
    return Stack(
      children: <Widget>[
        const Positioned.fill(child: DemoFlat()),
        // Tab bar, collapsed (HIG tab bar card: 160 x 294 pt).
        const Positioned(
          left: 60,
          top: 40,
          child: GlassTabBar(
            tabs: <GlassTab>[
              GlassTab(icon: GlassIcons.star5, label: 'Label'),
              GlassTab(icon: GlassIcons.star5, label: 'Label'),
              GlassTab(icon: GlassIcons.star5, label: 'Label'),
              GlassTab(icon: GlassIcons.star5, label: 'Label'),
            ],
            expanded: false,
          ),
        ),
        // Tab bar, expanded.
        const Positioned(
          left: 240,
          top: 40,
          child: GlassTabBar(
            tabs: <GlassTab>[
              GlassTab(icon: GlassIcons.star5, label: 'Label'),
              GlassTab(icon: GlassIcons.star5, label: 'Label'),
              GlassTab(icon: GlassIcons.star5, label: 'Label'),
              GlassTab(icon: GlassIcons.star5, label: 'Label'),
            ],
            expanded: true,
          ),
        ),
        // Toolbar ornament (Notes).
        Positioned(
          left: 500,
          top: 60,
          child: GlassSurface(
            shape: const GlassShape.capsule(),
            elevation: 0.35,
            padding: const EdgeInsets.all(12),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                // The Notes toolbar of hig_toolbar_notes.png: undo and redo
                // unavailable, a divider, then text format (secondary),
                // checklist, table, attachment and markup.
                GlassIconButton(icon: GlassIcons.undo, style: GlassButtonStyle.plain, onPressed: null, color: p.textTertiary),
                const SizedBox(width: 16),
                GlassIconButton(icon: GlassIcons.redo, style: GlassButtonStyle.plain, onPressed: null, color: p.textTertiary),
                const SizedBox(width: 16),
                Container(width: 1, height: 28, color: p.text.withValues(alpha: 0.25)),
                const SizedBox(width: 16),
                GlassIconButton(icon: GlassIcons.textFormat, style: GlassButtonStyle.plain, onPressed: () {}, color: p.textSecondary),
                const SizedBox(width: 16),
                GlassIconButton(icon: GlassIcons.checklist, style: GlassButtonStyle.plain, onPressed: () {}),
                const SizedBox(width: 16),
                GlassIconButton(icon: GlassIcons.table, style: GlassButtonStyle.plain, onPressed: () {}),
                const SizedBox(width: 16),
                GlassIconButton(icon: GlassIcons.paperclip, style: GlassButtonStyle.plain, onPressed: () {}),
                const SizedBox(width: 16),
                GlassIconButton(icon: GlassIcons.markup, style: GlassButtonStyle.plain, onPressed: () {}),
              ],
            ),
          ),
        ),
        // Button states: idle, hover (forced), selected, unavailable.
        Positioned(
          left: 500,
          top: 180,
          child: Row(
            children: <Widget>[
              for (final s in <(String, Widget)>[
                ('Idle', GlassIconButton(icon: GlassIcons.dashedSquare, size: 64, iconSize: 27, onPressed: () {})),
                (
                  'Hover',
                  GlassSurface(
                    shape: const GlassShape.capsule(),
                    material: GlassMaterial.thin,
                    raise: 1,
                    repaintBoundary: false,
                    backdrop: GlassBackdropMode.tintOnly,
                    child: SizedBox(width: 64, height: 64, child: Center(child: GlassIcon(GlassIcons.dashedSquare, size: 27, color: p.text))),
                  ),
                ),
                ('Selected', GlassIconButton(icon: GlassIcons.dashedSquare, size: 64, iconSize: 27, active: true, onPressed: () {})),
                ('Unavailable', const GlassIconButton(icon: GlassIcons.dashedSquare, size: 64, iconSize: 27, onPressed: null)),
              ]) ...<Widget>[
                Column(
                  children: <Widget>[
                    s.$2,
                    const SizedBox(height: 32),
                    Text(s.$1, style: theme.typography.footnote.copyWith(color: p.textSecondary)),
                  ],
                ),
                const SizedBox(width: 40),
              ],
            ],
          ),
        ),
        // Capsule buttons and a text field.
        Positioned(
          left: 500,
          top: 310,
          child: Row(
            children: <Widget>[
              GlassButton(label: 'Play', icon: GlassIcons.chevronRight, onPressed: () {}),
              const SizedBox(width: 16),
              GlassButton(label: 'Done', style: GlassButtonStyle.prominent, onPressed: () {}),
              const SizedBox(width: 16),
              const GlassButton(label: 'Later', onPressed: null),
              const SizedBox(width: 24),
              const SizedBox(width: 286, child: GlassTextField(placeholder: 'Search', leadingIcon: GlassIcons.mic)),
            ],
          ),
        ),
        // A sidebar: search field and rows, the selected one highlighted.
        Positioned(
          left: 60,
          top: 420,
          child: GlassSurface(
            shape: GlassShape.continuous(theme.radii.window),
            material: GlassMaterial.regular,
            padding: const EdgeInsets.all(12),
            child: SizedBox(
              width: 330,
              child: Column(
                children: <Widget>[
                  const GlassTextField(placeholder: 'Search', leadingIcon: GlassIcons.mic),
                  const SizedBox(height: 8),
                  for (final (i, label) in <String>['General', 'Apps', 'People', 'Environments'].indexed)
                    GlassSurface(
                      shape: GlassShape(theme.radii.card),
                      material: i == 0 ? GlassMaterial.thin : GlassMaterial.none,
                      repaintBoundary: false,
                      backdrop: GlassBackdropMode.tintOnly,
                      specular: i == 0,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: SizedBox(
                        height: 60,
                        child: Row(
                          children: <Widget>[
                            Container(
                              width: 32,
                              height: 32,
                              decoration: BoxDecoration(shape: BoxShape.circle, color: p.text.withValues(alpha: 0.85)),
                              child: Center(child: GlassIcon(GlassIcons.values[(i * 5 + 9) % GlassIcons.values.length], size: 18, color: p.onSelected)),
                            ),
                            const SizedBox(width: 16),
                            Text(label, style: theme.typography.body),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Runs the demo as a standalone app (no Material, no Cupertino).
class GlassDemoApp extends StatelessWidget {
  const GlassDemoApp({super.key});

  @override
  Widget build(BuildContext context) => WidgetsApp(
        color: const Color(0xFF09090B),
        debugShowCheckedModeBanner: false,
        builder: (context, _) => const GlassDemoPage(),
      );
}
